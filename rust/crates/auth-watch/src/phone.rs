use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::{Enrollment, Envelope, Error, Kind, Receipt, Result, Snapshot, WatchStatus};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Phase {
    Setup,
    Approval,
    Pending,
    Synced,
    Retiring,
    Disabled,
    Failed,
    Replacement,
    Ambiguous,
}

/// What the phone keeps between runs. It is stored as opaque bytes by the
/// platform; only the newest envelope is sent to the watch.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Record {
    enrollment: Enrollment,
    epoch: String,
    #[serde(with = "crate::base64_bytes")]
    envelope: Vec<u8>,
    #[serde(with = "crate::base64_bytes")]
    desired_digest: Vec<u8>,
    receipt: Option<Receipt>,
}

impl Record {
    fn envelope(&self) -> Result<Envelope> {
        Envelope::decode(self.envelope.clone())
    }

    fn delivered(&self) -> Result<bool> {
        Ok(self.receipt.as_ref() == Some(&Receipt::applied(&self.envelope()?)))
    }

    fn sealed(
        enrollment: Enrollment,
        epoch: &str,
        snapshot: &Snapshot,
        revision: u64,
        kind: Kind,
        receipt: Option<Receipt>,
    ) -> Result<Self> {
        Ok(Self {
            envelope: Envelope::seal(snapshot, &enrollment, revision, kind)?
                .data()
                .to_vec(),
            enrollment,
            epoch: epoch.to_owned(),
            desired_digest: digest(snapshot)?,
            receipt,
        })
    }

    fn kind(&self) -> Option<Kind> {
        self.envelope().ok().map(|envelope| envelope.kind())
    }

    fn latest_revision(&self) -> Result<u64> {
        let envelope = self.envelope()?.revision();
        Ok(envelope.max(self.receipt.as_ref().map_or(0, |receipt| receipt.revision)))
    }

    fn emptied(&self, epoch: &str) -> Result<Self> {
        Self::sealed(
            self.enrollment.clone(),
            epoch,
            &Snapshot::default(),
            next(self.latest_revision()?)?,
            self.envelope()?.kind(),
            self.receipt.clone(),
        )
    }

    fn encode(&self) -> Result<Vec<u8>> {
        serde_json::to_vec(self).map_err(|_| Error::InvalidData)
    }
}

fn digest(snapshot: &Snapshot) -> Result<Vec<u8>> {
    Ok(Sha256::digest(snapshot.encode()?).to_vec())
}

fn next(revision: u64) -> Result<u64> {
    revision.checked_add(1).ok_or(Error::InvalidData)
}

/// A watch status the phone has seen, and whether that watch is connected
/// now. A phone can know several watches; an iPhone sees only its paired one.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SeenStatus {
    pub connected: bool,
    pub data: Vec<u8>,
}

/// The phone's view after a refresh. `record` is what the platform must store
/// and `envelope` is what it must offer the watches; `None` means delete it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PhoneState {
    pub phase: Phase,
    pub enrollment_id: Option<String>,
    pub request_id: Option<String>,
    pub envelope: Option<Vec<u8>>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PhoneUpdate {
    pub record: Option<Vec<u8>>,
    pub state: PhoneState,
}

struct Seen {
    connected: bool,
    status: WatchStatus,
}

/// Reads the stored record, applies the watches' receipts, and decides the
/// phase. A vault epoch change clears what the watch holds.
pub fn refresh(record: Option<&[u8]>, epoch: &str, statuses: &[SeenStatus]) -> Result<PhoneUpdate> {
    let (record, seen) = prepare(record, epoch, statuses)?;
    update(record, &seen)
}

/// Starts syncing to the watch asking to be approved.
pub fn approve(
    record: Option<&[u8]>,
    epoch: &str,
    statuses: &[SeenStatus],
    enrollment_id: &str,
) -> Result<PhoneUpdate> {
    let (record, seen) = prepare(record, epoch, statuses)?;
    let current = update(record, &seen)?;
    if current.state.phase != Phase::Approval
        || current.state.request_id.as_deref() != Some(enrollment_id)
    {
        return Err(Error::WrongEnrollment);
    }
    let watch = requested(read(current.record.as_deref(), epoch)?.as_ref(), &seen)
        .ok_or(Error::WrongEnrollment)?;
    let enrollment = watch.enrollment.clone().ok_or(Error::WrongEnrollment)?;
    let record = start(enrollment, watch.receipt.as_ref(), epoch, Kind::Snapshot)?;
    update(Some(record), &seen)
}

/// Encrypts the current codes for the approved watch.
pub fn publish(
    record: Option<&[u8]>,
    epoch: &str,
    statuses: &[SeenStatus],
    snapshot: &[u8],
    enrollment_id: &str,
    vault_epoch: &str,
) -> Result<PhoneUpdate> {
    if epoch != vault_epoch {
        return Err(Error::StaleVault);
    }
    let (record, seen) = prepare(record, epoch, statuses)?;
    let current = update(record.clone(), &seen)?;
    let previous = record
        .filter(|record| {
            record.enrollment.id() == enrollment_id
                && current.state.request_id.as_deref() == Some(enrollment_id)
        })
        .ok_or(Error::WrongEnrollment)?;
    let record = replace(
        &previous,
        &Snapshot::decode(snapshot)?,
        epoch,
        Kind::Snapshot,
    )?;
    update(Some(record), &seen)
}

/// Tells the watch to delete its codes and key.
pub fn disable(
    record: Option<&[u8]>,
    epoch: &str,
    statuses: &[SeenStatus],
    enrollment_id: &str,
) -> Result<PhoneUpdate> {
    let (record, seen) = prepare(record, epoch, statuses)?;
    let previous = record
        .filter(|record| record.enrollment.id() == enrollment_id)
        .ok_or(Error::WrongEnrollment)?;
    let record = if previous.envelope()?.kind() == Kind::Retire {
        previous
    } else {
        replace(&previous, &Snapshot::default(), epoch, Kind::Retire)?
    };
    update(Some(record), &seen)
}

fn prepare(
    record: Option<&[u8]>,
    epoch: &str,
    statuses: &[SeenStatus],
) -> Result<(Option<Record>, Vec<Seen>)> {
    let seen: Vec<Seen> = statuses
        .iter()
        .filter_map(|seen| {
            WatchStatus::decode(&seen.data).ok().map(|status| Seen {
                connected: seen.connected,
                status,
            })
        })
        .collect();
    let mut record = read(record, epoch)?;
    for receipt in seen.iter().filter_map(|seen| seen.status.receipt.clone()) {
        if let Some(current) = &record {
            record = Some(acknowledge(current, receipt, epoch)?);
        }
    }
    if record.is_none()
        && let Some(watch) = requested(None, &seen)
        && let (Some(enrollment), Some(receipt)) = (&watch.enrollment, &watch.receipt)
    {
        record = Some(start(
            enrollment.clone(),
            Some(receipt),
            epoch,
            Kind::Retire,
        )?);
    }
    Ok((record, seen))
}

/// The watch the phone is dealing with: the synced one if it is connected,
/// else the only connected watch asking to pair.
fn requested<'a>(record: Option<&Record>, seen: &'a [Seen]) -> Option<&'a WatchStatus> {
    let retired = record.is_some_and(|record| record.kind() == Some(Kind::Retire));
    let approved = record
        .filter(|_| !retired)
        .map(|record| record.enrollment.id());
    let retiring = record
        .filter(|_| retired)
        .map(|record| record.enrollment.id());
    let id = |status: &WatchStatus| status.enrollment.as_ref().map(Enrollment::id);
    let candidates = candidates(seen, retiring.as_deref());
    seen.iter()
        .find(|seen| seen.connected && approved.is_some() && id(&seen.status) == approved)
        .map(|seen| &seen.status)
        .or_else(|| (candidates.len() == 1).then(|| candidates[0]))
        .or_else(|| {
            seen.iter()
                .find(|seen| {
                    candidates.is_empty() && approved.is_some() && id(&seen.status) == approved
                })
                .map(|seen| &seen.status)
        })
}

fn candidates<'a>(seen: &'a [Seen], retiring: Option<&str>) -> Vec<&'a WatchStatus> {
    let mut ids = Vec::new();
    seen.iter()
        .filter(|seen| seen.connected)
        .filter_map(|seen| {
            let id = seen.status.enrollment.as_ref()?.id();
            (Some(id.as_str()) != retiring && !ids.contains(&id)).then(|| {
                ids.push(id);
                &seen.status
            })
        })
        .collect()
}

fn read(record: Option<&[u8]>, epoch: &str) -> Result<Option<Record>> {
    let Some(record) = record.and_then(|data| serde_json::from_slice::<Record>(data).ok()) else {
        return Ok(None);
    };
    if record.envelope().is_err() {
        return Ok(None);
    }
    if record.epoch != epoch && record.envelope()?.kind() == Kind::Snapshot {
        return record.emptied(epoch).map(Some);
    }
    Ok(Some(record))
}

fn start(
    enrollment: Enrollment,
    receipt: Option<&Receipt>,
    epoch: &str,
    kind: Kind,
) -> Result<Record> {
    let previous = receipt
        .filter(|receipt| receipt.enrollment == enrollment.id())
        .map_or(0, |receipt| receipt.revision);
    Record::sealed(
        enrollment,
        epoch,
        &Snapshot::default(),
        next(previous)?,
        kind,
        None,
    )
}

fn replace(previous: &Record, snapshot: &Snapshot, epoch: &str, kind: Kind) -> Result<Record> {
    if previous.envelope()?.kind() == Kind::Retire {
        return Err(Error::WrongEnrollment);
    }
    let envelope = previous.envelope()?;
    let receipt_revision = previous.receipt.as_ref().map(|receipt| receipt.revision);
    let receipt_ahead = receipt_revision.is_some_and(|revision| revision > envelope.revision());
    let receipt_conflict =
        receipt_revision == Some(envelope.revision()) && !previous.delivered()?;
    if kind == Kind::Snapshot
        && digest(snapshot)? == previous.desired_digest
        && !receipt_ahead
        && !receipt_conflict
    {
        return Ok(previous.clone());
    }
    Record::sealed(
        previous.enrollment.clone(),
        epoch,
        snapshot,
        next(previous.latest_revision()?)?,
        kind,
        previous.receipt.clone(),
    )
}

fn acknowledge(record: &Record, receipt: Receipt, epoch: &str) -> Result<Record> {
    let current = record.receipt.as_ref();
    if receipt.enrollment != record.enrollment.id()
        || current == Some(&receipt)
        || current.is_some_and(|current| receipt.revision < current.revision)
    {
        return Ok(record.clone());
    }
    let mut record = Record {
        receipt: Some(receipt.clone()),
        ..record.clone()
    };
    if !record.delivered()?
        && receipt.revision >= record.envelope()?.revision()
        && record.desired_digest == digest(&Snapshot::default())?
    {
        record = record.emptied(epoch)?;
    }
    Ok(record)
}

fn update(record: Option<Record>, seen: &[Seen]) -> Result<PhoneUpdate> {
    let kind = record.as_ref().and_then(Record::kind);
    let delivered = record
        .as_ref()
        .map(Record::delivered)
        .transpose()?
        .unwrap_or(false);
    let watch = requested(record.as_ref(), seen);
    let watch_id = watch.and_then(|watch| watch.enrollment.as_ref().map(Enrollment::id));
    let record_id = record.as_ref().map(|record| record.enrollment.id());
    let retiring = record_id.as_deref().filter(|_| kind == Some(Kind::Retire));
    let record_seen = |id: &str| {
        seen.iter().any(|seen| {
            seen.status
                .enrollment
                .as_ref()
                .map(Enrollment::id)
                .as_deref()
                == Some(id)
        })
    };
    let erased = seen.iter().any(|seen| {
        seen.connected && seen.status.enrollment.is_none() && seen.status.receipt.is_none()
    });
    let storage_failed = match watch {
        Some(watch) => watch.storage_error,
        None => seen
            .iter()
            .any(|seen| seen.connected && seen.status.storage_error),
    };
    let phase = if storage_failed {
        Phase::Failed
    } else if watch.is_none() && candidates(seen, retiring).len() > 1 {
        Phase::Ambiguous
    } else if let Some(watch_id) = &watch_id
        && Some(watch_id) != record_id.as_ref()
    {
        match (&record_id, kind) {
            (Some(id), Some(Kind::Snapshot)) if record_seen(id) => Phase::Replacement,
            _ => Phase::Approval,
        }
    } else if kind == Some(Kind::Retire) {
        if delivered || erased {
            Phase::Disabled
        } else {
            Phase::Retiring
        }
    } else if record.is_some() {
        if delivered && watch_id == record_id {
            Phase::Synced
        } else {
            Phase::Pending
        }
    } else {
        Phase::Setup
    };
    let envelope = record
        .as_ref()
        .filter(|_| !(kind == Some(Kind::Retire) && delivered))
        .map(|record| record.envelope.clone());
    Ok(PhoneUpdate {
        state: PhoneState {
            phase,
            enrollment_id: record_id,
            request_id: watch_id,
            envelope,
        },
        record: record.as_ref().map(Record::encode).transpose()?,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::code::tests::entry;
    use crate::{generate_key, read as watch_read, should_store};

    struct Watch {
        key: Vec<u8>,
        stored: Option<Vec<u8>>,
    }

    impl Watch {
        fn new() -> Self {
            Self {
                key: generate_key().0,
                stored: None,
            }
        }

        fn status(&self) -> Vec<SeenStatus> {
            vec![SeenStatus {
                connected: true,
                data: watch_read(Some(&self.key), self.stored.as_deref())
                    .unwrap()
                    .status(false)
                    .unwrap(),
            }]
        }

        fn receive(&mut self, update: &PhoneUpdate) {
            let envelope = update.state.envelope.clone().unwrap();
            if should_store(Some(&self.key), self.stored.as_deref(), &envelope).unwrap() {
                self.stored = Some(envelope);
            }
        }

        fn codes(&self) -> Vec<String> {
            watch_read(Some(&self.key), self.stored.as_deref())
                .unwrap()
                .snapshot
                .entries
                .into_iter()
                .map(|entry| entry.id)
                .collect()
        }
    }

    fn snapshot(ids: &[&str]) -> Vec<u8> {
        serde_json::to_vec(&Snapshot {
            entries: ids.iter().map(|id| entry(id)).collect(),
        })
        .unwrap()
    }

    #[test]
    fn pairs_syncs_and_retires() {
        let mut watch = Watch::new();
        let mut phone = refresh(None, "e1", &watch.status()).unwrap();
        assert_eq!(phone.state.phase, Phase::Approval);

        let id = phone.state.request_id.clone().unwrap();
        phone = approve(phone.record.as_deref(), "e1", &watch.status(), &id).unwrap();
        phone = publish(
            phone.record.as_deref(),
            "e1",
            &watch.status(),
            &snapshot(&["1", "2"]),
            &id,
            "e1",
        )
        .unwrap();
        assert_eq!(phone.state.phase, Phase::Pending);

        watch.receive(&phone);
        assert_eq!(watch.codes(), ["1", "2"]);
        phone = refresh(phone.record.as_deref(), "e1", &watch.status()).unwrap();
        assert_eq!(phone.state.phase, Phase::Synced);

        let unchanged = publish(
            phone.record.as_deref(),
            "e1",
            &watch.status(),
            &snapshot(&["1", "2"]),
            &id,
            "e1",
        )
        .unwrap();
        assert_eq!(unchanged.record, phone.record);

        phone = disable(phone.record.as_deref(), "e1", &watch.status(), &id).unwrap();
        watch.receive(&phone);
        assert!(watch.codes().is_empty());
        phone = refresh(phone.record.as_deref(), "e1", &watch.status()).unwrap();
        assert_eq!(phone.state.phase, Phase::Disabled);
    }

    #[test]
    fn vault_change_clears_the_watch() {
        let mut watch = Watch::new();
        let mut phone = refresh(None, "e1", &watch.status()).unwrap();
        let id = phone.state.request_id.clone().unwrap();
        phone = approve(phone.record.as_deref(), "e1", &watch.status(), &id).unwrap();
        phone = publish(
            phone.record.as_deref(),
            "e1",
            &watch.status(),
            &snapshot(&["1"]),
            &id,
            "e1",
        )
        .unwrap();
        watch.receive(&phone);

        assert_eq!(
            publish(
                phone.record.as_deref(),
                "e2",
                &watch.status(),
                &snapshot(&["1"]),
                &id,
                "e1"
            ),
            Err(Error::StaleVault)
        );
        phone = refresh(phone.record.as_deref(), "e2", &watch.status()).unwrap();
        watch.receive(&phone);
        assert!(watch.codes().is_empty());
    }

    #[test]
    fn two_new_watches_are_ambiguous() {
        let first = Watch::new();
        let second = Watch::new();
        let statuses = [first.status(), second.status()].concat();
        let phone = refresh(None, "e1", &statuses).unwrap();
        assert_eq!(phone.state.phase, Phase::Ambiguous);
        assert_eq!(phone.state.request_id, None);
    }

    #[test]
    fn a_second_watch_waits_while_the_first_is_known() {
        let mut first = Watch::new();
        let mut phone = refresh(None, "e1", &first.status()).unwrap();
        let id = phone.state.request_id.clone().unwrap();
        phone = approve(phone.record.as_deref(), "e1", &first.status(), &id).unwrap();
        first.receive(&phone);

        let second = Watch::new();
        let mut known = first.status();
        known[0].connected = false;
        let statuses = [known, second.status()].concat();
        let replacement = refresh(phone.record.as_deref(), "e1", &statuses).unwrap();
        assert_eq!(replacement.state.phase, Phase::Replacement);
        assert!(
            approve(
                phone.record.as_deref(),
                "e1",
                &statuses,
                replacement.state.request_id.as_deref().unwrap()
            )
            .is_err()
        );

        let alone = refresh(phone.record.as_deref(), "e1", &second.status()).unwrap();
        assert_eq!(alone.state.phase, Phase::Approval);
    }
}
