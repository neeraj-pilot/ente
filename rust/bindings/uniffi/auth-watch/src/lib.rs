uniffi::setup_scaffolding!("ente_auth_watch");

use std::sync::Arc;

use ente_auth_watch as watch;

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum WatchError {
    #[error("invalid watch data")]
    InvalidData,
    #[error("watch data is too large")]
    PayloadTooLarge,
    #[error("the watch enrollment does not match")]
    WrongEnrollment,
    #[error("the vault changed")]
    StaleVault,
}

impl From<watch::Error> for WatchError {
    fn from(error: watch::Error) -> Self {
        match error {
            watch::Error::InvalidData => Self::InvalidData,
            watch::Error::PayloadTooLarge => Self::PayloadTooLarge,
            watch::Error::WrongEnrollment => Self::WrongEnrollment,
            watch::Error::StaleVault => Self::StaleVault,
        }
    }
}

#[derive(uniffi::Record)]
pub struct Entry {
    pub id: String,
    pub issuer: String,
    pub account: String,
    pub period: u32,
    pub pinned: bool,
    pub tags: Vec<String>,
}

#[derive(uniffi::Object)]
pub struct Codes(watch::Snapshot);

#[uniffi::export]
impl Codes {
    pub fn entries(&self) -> Vec<Entry> {
        self.0
            .entries
            .iter()
            .map(|entry| Entry {
                id: entry.id.clone(),
                issuer: entry.issuer.clone(),
                account: entry.account.clone(),
                period: entry.generator.period(),
                pinned: entry.pinned,
                tags: entry.tags.clone(),
            })
            .collect()
    }

    pub fn code(&self, id: &str, unix_seconds: u64) -> Option<String> {
        self.0.code(id, unix_seconds)
    }
}

#[derive(uniffi::Record)]
pub struct WatchKey {
    pub secret: Vec<u8>,
    pub enrollment_id: String,
}

#[derive(uniffi::Record)]
pub struct WatchRead {
    pub enrollment_id: Option<String>,
    pub codes: Arc<Codes>,
    pub remove_envelope: bool,
    pub remove_key: bool,
    pub status: Vec<u8>,
}

#[uniffi::export]
pub fn generate_key() -> WatchKey {
    let (secret, enrollment) = watch::generate_key();
    WatchKey {
        secret,
        enrollment_id: enrollment.id(),
    }
}

#[uniffi::export]
pub fn read_watch(key: Option<Vec<u8>>, stored: Option<Vec<u8>>) -> Result<WatchRead, WatchError> {
    let read = watch::read(key.as_deref(), stored.as_deref())?;
    Ok(WatchRead {
        enrollment_id: read.enrollment.as_ref().map(watch::Enrollment::id),
        status: read.status(false)?,
        codes: Arc::new(Codes(read.snapshot)),
        remove_envelope: read.remove_envelope,
        remove_key: read.remove_key,
    })
}

#[uniffi::export]
pub fn should_store(
    key: Option<Vec<u8>>,
    stored: Option<Vec<u8>>,
    incoming: Vec<u8>,
) -> Result<bool, WatchError> {
    Ok(watch::should_store(
        key.as_deref(),
        stored.as_deref(),
        &incoming,
    )?)
}

#[uniffi::export]
pub fn storage_failed_status() -> Result<Vec<u8>, WatchError> {
    Ok(watch::WatchStatus::storage_failed().encode()?)
}

#[uniffi::export]
pub fn format_code(code: String) -> String {
    ente_auth_codes::format_code(&code)
}

#[cfg(test)]
mod tests {
    use super::*;

    const SNAPSHOT: &[u8] = br#"{"entries":[{"id":"7","issuer":"Ente","account":"a","secret":"MTIzNDU2Nzg5MDEyMzQ1Njc4OTA=","generator":"totp","algorithm":"sha1","digits":6,"period":30,"pinned":false,"tags":[]}]}"#;

    fn seen(status: Vec<u8>) -> Vec<watch::SeenStatus> {
        vec![watch::SeenStatus {
            connected: true,
            data: status,
        }]
    }

    #[test]
    fn follows_a_phone_through_pairing_sync_and_retire() {
        let key = generate_key();
        let mut stored = None;
        let mut status = read_watch(Some(key.secret.clone()), None).unwrap().status;
        let mut phone = watch::refresh(None, "e", &seen(status.clone())).unwrap();
        assert_eq!(
            phone.state.request_id.as_deref(),
            Some(key.enrollment_id.as_str())
        );

        phone = watch::approve(
            phone.record.as_deref(),
            "e",
            &seen(status.clone()),
            &key.enrollment_id,
        )
        .unwrap();
        phone = watch::publish(
            phone.record.as_deref(),
            "e",
            &seen(status.clone()),
            SNAPSHOT,
            &key.enrollment_id,
            "e",
        )
        .unwrap();
        let envelope = phone.state.envelope.clone().unwrap();
        assert!(should_store(Some(key.secret.clone()), stored.clone(), envelope.clone()).unwrap());
        stored = Some(envelope);

        let read = read_watch(Some(key.secret.clone()), stored.clone()).unwrap();
        let entries = read.codes.entries();
        assert_eq!((entries[0].id.as_str(), entries[0].period), ("7", 30));
        assert_eq!(read.codes.code("7", 59).as_deref(), Some("287082"));
        status = read.status;
        phone = watch::refresh(phone.record.as_deref(), "e", &seen(status.clone())).unwrap();
        assert_eq!(phone.state.phase, watch::Phase::Synced);

        phone = watch::disable(
            phone.record.as_deref(),
            "e",
            &seen(status),
            &key.enrollment_id,
        )
        .unwrap();
        let retire = phone.state.envelope.clone().unwrap();
        assert!(should_store(Some(key.secret.clone()), stored, retire.clone()).unwrap());
        let read = read_watch(Some(key.secret), Some(retire)).unwrap();
        assert!(read.remove_key && read.enrollment_id.is_none() && read.codes.entries().is_empty());
        phone = watch::refresh(phone.record.as_deref(), "e", &seen(read.status)).unwrap();
        assert_eq!(phone.state.phase, watch::Phase::Disabled);
        assert_eq!(phone.state.envelope, None);
    }
}
