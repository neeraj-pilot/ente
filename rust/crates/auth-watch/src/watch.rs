use serde::{Deserialize, Serialize};

use crate::{Enrollment, Envelope, Error, Kind, Receipt, Result, Snapshot};

const MAX_STATUS_BYTES: usize = 4096;
const VERSION: u32 = 2;

/// What the watch reports to the phone.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WatchStatus {
    version: u32,
    pub enrollment: Option<Enrollment>,
    pub receipt: Option<Receipt>,
    #[serde(default)]
    pub storage_error: bool,
}

impl WatchStatus {
    pub fn storage_failed() -> Self {
        Self {
            version: VERSION,
            storage_error: true,
            ..Self::default()
        }
    }

    pub fn encode(&self) -> Result<Vec<u8>> {
        serde_json::to_vec(self).map_err(|_| Error::InvalidData)
    }

    pub(crate) fn decode(data: &[u8]) -> Result<Self> {
        if data.len() > MAX_STATUS_BYTES {
            return Err(Error::PayloadTooLarge);
        }
        let status: Self = serde_json::from_slice(data).map_err(|_| Error::InvalidData)?;
        if status.version != VERSION {
            return Err(Error::InvalidData);
        }
        if let Some(enrollment) = &status.enrollment {
            enrollment.validate()?;
        }
        if let Some(receipt) = &status.receipt {
            receipt.validate()?;
            if status
                .enrollment
                .as_ref()
                .is_some_and(|enrollment| enrollment.id() != receipt.enrollment)
            {
                return Err(Error::WrongEnrollment);
            }
        }
        Ok(status)
    }
}

/// The watch's state, plus which stored items the platform must delete.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct WatchRead {
    pub enrollment: Option<Enrollment>,
    pub snapshot: Snapshot,
    pub receipt: Option<Receipt>,
    pub remove_envelope: bool,
    pub remove_key: bool,
}

impl WatchRead {
    fn empty() -> Self {
        Self {
            enrollment: None,
            snapshot: Snapshot::default(),
            receipt: None,
            remove_envelope: false,
            remove_key: false,
        }
    }

    pub fn status(&self, storage_error: bool) -> Result<Vec<u8>> {
        WatchStatus {
            version: VERSION,
            enrollment: self.enrollment.clone(),
            receipt: self.receipt.clone(),
            storage_error,
        }
        .encode()
    }
}

/// Opens the stored envelope with the stored key. Items that no longer fit,
/// such as an envelope without a key or a key from an older format, are
/// marked for deletion.
pub fn read(key: Option<&[u8]>, stored: Option<&[u8]>) -> Result<WatchRead> {
    let envelope = stored.and_then(|data| Envelope::decode(data.to_vec()).ok());
    let remove_unreadable = stored.is_some() && envelope.is_none();
    let Some(key) = key else {
        if let Some(envelope) = envelope.filter(|envelope| envelope.kind() == Kind::Retire) {
            return Ok(WatchRead {
                receipt: Some(Receipt::applied(&envelope)),
                ..WatchRead::empty()
            });
        }
        return Ok(WatchRead {
            remove_envelope: stored.is_some(),
            ..WatchRead::empty()
        });
    };
    let Ok(enrollment) = Enrollment::for_secret(key) else {
        return Ok(WatchRead {
            remove_envelope: stored.is_some(),
            remove_key: true,
            ..WatchRead::empty()
        });
    };
    let Some(envelope) = envelope else {
        return Ok(WatchRead {
            enrollment: Some(enrollment),
            remove_envelope: remove_unreadable,
            ..WatchRead::empty()
        });
    };
    let snapshot = envelope.open(key)?;
    let retired = envelope.kind() == Kind::Retire;
    Ok(WatchRead {
        enrollment: (!retired).then_some(enrollment),
        snapshot,
        receipt: Some(Receipt::applied(&envelope)),
        remove_envelope: false,
        remove_key: retired,
    })
}

/// Whether the watch should store an envelope from the phone in place of
/// the one it has.
pub fn should_store(key: Option<&[u8]>, stored: Option<&[u8]>, incoming: &[u8]) -> Result<bool> {
    let current = read(key, stored)?;
    let envelope = Envelope::decode(incoming.to_vec())?;
    let Some(key) = key.filter(|_| !current.remove_key) else {
        return if current.receipt == Some(Receipt::applied(&envelope)) {
            Ok(false)
        } else {
            Err(Error::WrongEnrollment)
        };
    };
    envelope.open(key)?;
    match &current.receipt {
        Some(receipt) => receipt.needs_replacement(&envelope),
        None => Ok(true),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::code::tests::entry;
    use crate::generate_key;

    #[test]
    fn stores_newer_envelopes_only() {
        let (key, enrollment) = generate_key();
        let snapshot = Snapshot {
            entries: vec![entry("1")],
        };
        let first = Envelope::seal(&snapshot, &enrollment, 1, Kind::Snapshot).unwrap();
        let second = Envelope::seal(&snapshot, &enrollment, 2, Kind::Snapshot).unwrap();

        assert!(should_store(Some(&key), None, first.data()).unwrap());
        assert!(should_store(Some(&key), Some(first.data()), second.data()).unwrap());
        assert!(!should_store(Some(&key), Some(second.data()), first.data()).unwrap());
        assert_eq!(
            should_store(Some(&generate_key().0), None, first.data()),
            Err(Error::WrongEnrollment)
        );
    }

    #[test]
    fn retire_drops_the_key_and_keeps_a_receipt() {
        let (key, enrollment) = generate_key();
        let retire = Envelope::seal(&Snapshot::default(), &enrollment, 4, Kind::Retire).unwrap();

        let state = read(Some(&key), Some(retire.data())).unwrap();
        assert!(state.remove_key && state.enrollment.is_none());

        let state = read(None, Some(retire.data())).unwrap();
        assert_eq!(state.receipt, Some(Receipt::applied(&retire)));
        assert!(!should_store(None, Some(retire.data()), retire.data()).unwrap());
    }

    #[test]
    fn clears_items_it_cannot_use() {
        let (key, _) = generate_key();
        let state = read(Some(&key), Some(b"v1 data")).unwrap();
        assert!(state.remove_envelope && !state.remove_key && state.enrollment.is_some());

        let state = read(Some(b"{\"suite\":\"p256\"}"), None).unwrap();
        assert!(state.remove_key && state.enrollment.is_none());
    }

    #[test]
    fn status_round_trips_and_checks_consistency() {
        let (key, enrollment) = generate_key();
        let envelope =
            Envelope::seal(&Snapshot::default(), &enrollment, 1, Kind::Snapshot).unwrap();
        let state = read(Some(&key), Some(envelope.data())).unwrap();
        let status = WatchStatus::decode(&state.status(false).unwrap()).unwrap();
        assert_eq!(status.enrollment, Some(enrollment));
        assert_eq!(status.receipt, Some(Receipt::applied(&envelope)));

        let mut mismatched = status;
        mismatched.enrollment = Some(generate_key().1);
        assert_eq!(
            WatchStatus::decode(&mismatched.encode().unwrap()),
            Err(Error::WrongEnrollment)
        );
        assert!(WatchStatus::decode(&WatchStatus::storage_failed().encode().unwrap()).is_ok());
    }
}
