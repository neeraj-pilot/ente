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

/// The phone's view after a refresh. `record` is what the platform must store
/// (`None` means delete it) and `envelope` is what it must offer the watch.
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

/// Reads the stored record, applies the watch's latest status, and decides
/// the phase. A vault epoch change clears what the watch holds.
pub fn refresh(record: Option<&[u8]>, epoch: &str, status: Option<&[u8]>) -> Result<PhoneUpdate> {
    let mut record = read(record, epoch)?;
    let Ok(status) = status.map(WatchStatus::decode).transpose() else {
        return update(record, None, true);
    };
    if let (Some(current), Some(receipt)) =
        (&record, status.as_ref().and_then(|s| s.receipt.clone()))
    {
        record = Some(acknowledge(current, receipt, epoch)?);
    }
    if record.is_none()
        && let Some(watch) = &status
        && let (Some(enrollment), Some(receipt)) = (&watch.enrollment, &watch.receipt)
        && receipt.enrollment == enrollment.id()
    {
        record = Some(start(
            enrollment.clone(),
            Some(receipt),
            epoch,
            Kind::Retire,
        )?);
    }
    update(record, status, false)
}

/// Starts syncing to the enrollment the watch is asking to have approved.
pub fn approve(
    record: Option<&[u8]>,
    epoch: &str,
    status: &[u8],
    enrollment_id: &str,
) -> Result<PhoneUpdate> {
    let status = WatchStatus::decode(status)?;
    let enrollment = status
        .enrollment
        .clone()
        .filter(|enrollment| enrollment.id() == enrollment_id)
        .ok_or(Error::WrongEnrollment)?;
    if read(record, epoch)?.map(|record| record.enrollment) == Some(enrollment.clone()) {
        return Err(Error::WrongEnrollment);
    }
    let record = start(enrollment, status.receipt.as_ref(), epoch, Kind::Snapshot)?;
    update(Some(record), Some(status), false)
}

/// Encrypts the current codes for the approved watch.
pub fn publish(
    record: Option<&[u8]>,
    epoch: &str,
    status: &[u8],
    snapshot: &[u8],
    enrollment_id: &str,
    vault_epoch: &str,
) -> Result<PhoneUpdate> {
    if epoch != vault_epoch {
        return Err(Error::StaleVault);
    }
    let status = WatchStatus::decode(status)?;
    let previous = read(record, epoch)?
        .filter(|record| {
            record.enrollment.id() == enrollment_id
                && status.enrollment.as_ref().map(Enrollment::id).as_deref() == Some(enrollment_id)
        })
        .ok_or(Error::WrongEnrollment)?;
    let record = replace(
        &previous,
        &Snapshot::decode(snapshot)?,
        epoch,
        Kind::Snapshot,
    )?;
    update(Some(record), Some(status), false)
}

/// Tells the watch to delete its codes and key.
pub fn disable(record: Option<&[u8]>, epoch: &str, enrollment_id: &str) -> Result<PhoneUpdate> {
    let previous = read(record, epoch)?
        .filter(|record| record.enrollment.id() == enrollment_id)
        .ok_or(Error::WrongEnrollment)?;
    let record = if previous.envelope()?.kind() == Kind::Retire {
        previous
    } else {
        replace(&previous, &Snapshot::default(), epoch, Kind::Retire)?
    };
    update(Some(record), None, false)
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

fn update(
    record: Option<Record>,
    status: Option<WatchStatus>,
    invalid: bool,
) -> Result<PhoneUpdate> {
    let kind = record
        .as_ref()
        .map(Record::envelope)
        .transpose()?
        .map(|envelope| envelope.kind());
    let delivered = record
        .as_ref()
        .map(Record::delivered)
        .transpose()?
        .unwrap_or(false);
    let watch_enrollment = status
        .as_ref()
        .and_then(|status| status.enrollment.as_ref());
    let phase = if invalid || status.as_ref().is_some_and(|status| status.storage_error) {
        Phase::Failed
    } else if status
        .as_ref()
        .is_some_and(|status| status.enrollment.is_none() && status.receipt.is_none())
    {
        if kind == Some(Kind::Retire) {
            Phase::Disabled
        } else {
            Phase::Setup
        }
    } else if let Some(enrollment) = watch_enrollment
        && record.as_ref().map(|record| &record.enrollment) != Some(enrollment)
    {
        Phase::Approval
    } else if kind == Some(Kind::Retire) {
        if delivered {
            Phase::Disabled
        } else {
            Phase::Retiring
        }
    } else if watch_enrollment.is_some() {
        if delivered {
            Phase::Synced
        } else {
            Phase::Pending
        }
    } else if record.is_none() {
        Phase::Setup
    } else {
        Phase::Pending
    };
    Ok(PhoneUpdate {
        state: PhoneState {
            phase,
            enrollment_id: record.as_ref().map(|record| record.enrollment.id()),
            request_id: watch_enrollment.map(Enrollment::id),
            envelope: record.as_ref().map(|record| record.envelope.clone()),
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

        fn status(&self) -> Vec<u8> {
            watch_read(Some(&self.key), self.stored.as_deref())
                .unwrap()
                .status(false)
                .unwrap()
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
        let mut phone = refresh(None, "e1", Some(&watch.status())).unwrap();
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
        phone = refresh(phone.record.as_deref(), "e1", Some(&watch.status())).unwrap();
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

        phone = disable(phone.record.as_deref(), "e1", &id).unwrap();
        watch.receive(&phone);
        assert!(watch.codes().is_empty());
        phone = refresh(phone.record.as_deref(), "e1", Some(&watch.status())).unwrap();
        assert_eq!(phone.state.phase, Phase::Disabled);
    }

    #[test]
    fn vault_change_clears_the_watch() {
        let mut watch = Watch::new();
        let mut phone = refresh(None, "e1", Some(&watch.status())).unwrap();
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
        phone = refresh(phone.record.as_deref(), "e2", Some(&watch.status())).unwrap();
        watch.receive(&phone);
        assert!(watch.codes().is_empty());
    }
}
