mod envelope;
mod phone;
mod watch;

pub use ente_auth_codes::{Snapshot, format_code};
pub use envelope::{Enrollment, Receipt, generate_key};
use envelope::{Envelope, Kind};
pub use phone::{Phase, PhoneUpdate, SeenStatus, approve, disable, publish, refresh};
use watch::WatchStatus;
pub use watch::{WatchRead, read, storage_failed_status};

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

#[cfg(test)]
pub(crate) fn entry(id: &str) -> ente_auth_codes::Entry {
    ente_auth_codes::Entry {
        id: id.to_owned(),
        issuer: "Ente".to_owned(),
        account: "a@example.org".to_owned(),
        secret: b"12345678901234567890".to_vec().into(),
        generator: ente_auth_codes::Generator::Totp {
            algorithm: ente_auth_codes::Algorithm::Sha1,
            digits: 8,
            period: 30,
        },
        pinned: false,
        tags: vec![],
    }
}
