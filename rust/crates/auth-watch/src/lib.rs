mod envelope;
mod phone;
mod watch;

pub use ente_auth_codes::Snapshot;
pub use envelope::{
    Enrollment, Envelope, Kind, MAX_ENVELOPE_BYTES, MAX_SNAPSHOT_BYTES, Receipt, generate_key,
};
pub use phone::{Phase, PhoneState, PhoneUpdate, SeenStatus, approve, disable, publish, refresh};
pub use watch::{WatchRead, WatchStatus, read, should_store};

#[derive(thiserror::Error, Debug, PartialEq, Eq)]
pub enum Error {
    #[error("invalid watch data")]
    InvalidData,
    #[error("watch data is too large")]
    PayloadTooLarge,
    #[error("the watch enrollment does not match")]
    WrongEnrollment,
    #[error("the vault changed")]
    StaleVault,
}

impl From<ente_auth_codes::Error> for Error {
    fn from(_: ente_auth_codes::Error) -> Self {
        Self::InvalidData
    }
}

pub type Result<T> = std::result::Result<T, Error>;

mod base64_bytes {
    use base64::{Engine, engine::general_purpose::STANDARD};
    use serde::{Deserialize, Deserializer, Serializer};

    pub fn serialize<S: Serializer>(bytes: &[u8], serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(&STANDARD.encode(bytes))
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(deserializer: D) -> Result<Vec<u8>, D::Error> {
        let text = String::deserialize(deserializer)?;
        STANDARD.decode(text).map_err(serde::de::Error::custom)
    }
}

#[cfg(test)]
pub(crate) fn entry(id: &str) -> ente_auth_codes::Entry {
    ente_auth_codes::Entry {
        id: id.to_owned(),
        issuer: "Ente".to_owned(),
        account: "a@example.org".to_owned(),
        secret: b"12345678901234567890".to_vec(),
        generator: ente_auth_codes::Generator::Totp {
            algorithm: ente_auth_codes::Algorithm::Sha1,
            digits: 8,
            period: 30,
        },
        pinned: false,
        tags: vec![],
    }
}
