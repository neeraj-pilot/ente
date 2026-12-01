use std::collections::HashSet;

use serde::{Deserialize, Serialize};

pub use ente_core::otp::{Algorithm, Generator};

#[derive(thiserror::Error, Debug, PartialEq, Eq)]
pub enum Error {
    #[error(transparent)]
    Otp(#[from] ente_core::otp::Error),
    #[error("invalid Auth code snapshot")]
    InvalidSnapshot,
}

pub type Result<T> = std::result::Result<T, Error>;

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Entry {
    pub id: String,
    pub issuer: String,
    pub account: String,
    #[serde(with = "base64_bytes")]
    pub secret: Vec<u8>,
    #[serde(flatten)]
    pub generator: Generator,
    pub pinned: bool,
    pub tags: Vec<String>,
}

impl Entry {
    pub fn validate(&self) -> Result<()> {
        if self.id.is_empty()
            || self.secret.is_empty()
            || i32::try_from(self.generator.period()).is_err()
        {
            return Err(Error::InvalidSnapshot);
        }
        Ok(self.generator.validate()?)
    }

    pub fn code(&self, unix_seconds: u64) -> Result<String> {
        Ok(self.generator.code(&self.secret, unix_seconds)?)
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Snapshot {
    pub entries: Vec<Entry>,
}

impl Snapshot {
    pub fn decode(data: &[u8]) -> Result<Self> {
        let snapshot: Self = serde_json::from_slice(data).map_err(|_| Error::InvalidSnapshot)?;
        snapshot.validate()?;
        Ok(snapshot)
    }

    pub fn encode(&self) -> Result<Vec<u8>> {
        self.validate()?;
        serde_json::to_vec(self).map_err(|_| Error::InvalidSnapshot)
    }

    pub fn code(&self, id: &str, unix_seconds: u64) -> Option<String> {
        self.entries
            .iter()
            .find(|entry| entry.id == id)?
            .code(unix_seconds)
            .ok()
    }

    fn validate(&self) -> Result<()> {
        let mut ids = HashSet::with_capacity(self.entries.len());
        for entry in &self.entries {
            entry.validate()?;
            if !ids.insert(entry.id.as_str()) {
                return Err(Error::InvalidSnapshot);
            }
        }
        Ok(())
    }
}

pub fn format_code(code: &str) -> String {
    let sizes: &[usize] = match code.len() {
        6 => &[3, 3],
        7 => &[3, 1, 3],
        8 => &[3, 2, 3],
        9 => &[3, 3, 3],
        _ => return code.to_owned(),
    };
    let mut groups = Vec::with_capacity(sizes.len());
    let mut rest = code;
    for &size in sizes {
        let (group, tail) = rest.split_at(size);
        groups.push(group);
        rest = tail;
    }
    groups.join(" ")
}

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
mod tests {
    use super::*;

    #[test]
    fn snapshots_round_trip_and_generate_by_id() {
        let data = br#"{"entries":[{"id":"7","issuer":"Ente","account":"a","secret":"MTIzNDU2Nzg5MDEyMzQ1Njc4OTA=","generator":"totp","algorithm":"sha1","digits":6,"period":30,"pinned":true,"tags":["work"]},{"id":"8","issuer":"Steam","account":"b","secret":"MTIzNDU2Nzg5MDEyMzQ1Njc4OTA=","generator":"steam","pinned":false,"tags":[]}]}"#;
        let snapshot = Snapshot::decode(data).unwrap();
        assert_eq!(snapshot.code("7", 59).as_deref(), Some("287082"));
        assert_eq!(snapshot.code("8", 59).as_deref(), Some("PV9M4"));
        assert_eq!(snapshot.code("9", 59), None);
        assert_eq!(snapshot.entries[1].generator.period(), 30);
        assert_eq!(
            Snapshot::decode(&snapshot.encode().unwrap()).unwrap(),
            snapshot
        );
    }

    #[test]
    fn rejects_duplicate_ids_and_bad_parameters() {
        let entry = Entry {
            id: "1".to_owned(),
            issuer: "Ente".to_owned(),
            account: "a".to_owned(),
            secret: b"12345678901234567890".to_vec(),
            generator: Generator::Totp {
                algorithm: Algorithm::Sha1,
                digits: 6,
                period: 30,
            },
            pinned: false,
            tags: vec![],
        };
        let duplicate = Snapshot {
            entries: vec![entry.clone(), entry.clone()],
        };
        assert_eq!(duplicate.encode(), Err(Error::InvalidSnapshot));
        let mut invalid = entry;
        invalid.generator = Generator::Totp {
            algorithm: Algorithm::Sha1,
            digits: 11,
            period: 30,
        };
        assert_eq!(
            invalid.validate(),
            Err(Error::Otp(ente_core::otp::Error::InvalidParameters))
        );
        invalid.generator = Generator::Totp {
            algorithm: Algorithm::Sha1,
            digits: 6,
            period: u32::MAX,
        };
        assert_eq!(invalid.validate(), Err(Error::InvalidSnapshot));
    }

    #[test]
    fn groups_digits() {
        assert_eq!(format_code("123456"), "123 456");
        assert_eq!(format_code("1234567"), "123 4 567");
        assert_eq!(format_code("12345678"), "123 45 678");
        assert_eq!(format_code("PV9M4"), "PV9M4");
    }
}
