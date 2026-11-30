use std::collections::HashSet;

use ente_primitives::otp;
use serde::{Deserialize, Serialize};

use crate::{Error, MAX_SNAPSHOT_BYTES, Result};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Generator {
    Totp,
    Steam,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Algorithm {
    Sha1,
    Sha256,
    Sha512,
}

impl From<Algorithm> for otp::Algorithm {
    fn from(value: Algorithm) -> Self {
        match value {
            Algorithm::Sha1 => Self::Sha1,
            Algorithm::Sha256 => Self::Sha256,
            Algorithm::Sha512 => Self::Sha512,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Entry {
    pub id: String,
    pub issuer: String,
    pub account: String,
    #[serde(with = "crate::base64_bytes")]
    pub secret: Vec<u8>,
    pub generator: Generator,
    pub algorithm: Algorithm,
    pub digits: u32,
    pub period: u32,
    pub pinned: bool,
    pub tags: Vec<String>,
}

impl Entry {
    fn validate(&self) -> Result<()> {
        if self.id.is_empty() || self.secret.is_empty() {
            return Err(Error::InvalidData);
        }
        let valid = match self.generator {
            Generator::Totp => {
                (1..=10).contains(&self.digits) && (1..=i32::MAX as u32).contains(&self.period)
            }
            Generator::Steam => {
                self.algorithm == Algorithm::Sha1 && self.digits == 5 && self.period == 30
            }
        };
        if valid {
            Ok(())
        } else {
            Err(Error::InvalidData)
        }
    }

    pub fn code(&self, unix_seconds: u64) -> Result<String> {
        match self.generator {
            Generator::Totp => otp::totp(
                &self.secret,
                unix_seconds,
                u64::from(self.period),
                self.digits,
                self.algorithm.into(),
            ),
            Generator::Steam => otp::steam(&self.secret, unix_seconds),
        }
        .map_err(|_| Error::InvalidData)
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Snapshot {
    pub entries: Vec<Entry>,
}

impl Snapshot {
    pub fn decode(data: &[u8]) -> Result<Self> {
        if data.len() > MAX_SNAPSHOT_BYTES {
            return Err(Error::PayloadTooLarge);
        }
        let snapshot: Self = serde_json::from_slice(data).map_err(|_| Error::InvalidData)?;
        snapshot.validate()?;
        Ok(snapshot)
    }

    pub(crate) fn encode(&self) -> Result<Vec<u8>> {
        self.validate()?;
        let data = serde_json::to_vec(self).map_err(|_| Error::InvalidData)?;
        if data.len() > MAX_SNAPSHOT_BYTES {
            return Err(Error::PayloadTooLarge);
        }
        Ok(data)
    }

    fn validate(&self) -> Result<()> {
        let mut ids = HashSet::with_capacity(self.entries.len());
        for entry in &self.entries {
            entry.validate()?;
            if !ids.insert(entry.id.as_str()) {
                return Err(Error::InvalidData);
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

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    pub(crate) fn entry(id: &str) -> Entry {
        Entry {
            id: id.to_owned(),
            issuer: "Ente".to_owned(),
            account: "a@example.org".to_owned(),
            secret: b"12345678901234567890".to_vec(),
            generator: Generator::Totp,
            algorithm: Algorithm::Sha1,
            digits: 8,
            period: 30,
            pinned: false,
            tags: vec![],
        }
    }

    #[test]
    fn rfc_6238_codes() {
        let mut entry = entry("1");
        for (time, expected) in [(59, "94287082"), (1_111_111_109, "07081804")] {
            assert_eq!(entry.code(time).unwrap(), expected);
        }
        entry.algorithm = Algorithm::Sha256;
        entry.secret = b"12345678901234567890123456789012".to_vec();
        assert_eq!(entry.code(59).unwrap(), "46119246");
    }

    #[test]
    fn steam_rules() {
        let mut entry = entry("1");
        entry.generator = Generator::Steam;
        assert_eq!(entry.validate(), Err(Error::InvalidData));
        entry.digits = 5;
        assert!(entry.validate().is_ok());
        assert_eq!(entry.code(59).unwrap().len(), 5);
    }

    #[test]
    fn decodes_dart_snapshot_and_rejects_duplicates() {
        let data = br#"{"entries":[{"id":"7","issuer":"Ente","account":"a","secret":"MTIzNDU2Nzg5MDEyMzQ1Njc4OTA=","generator":"totp","algorithm":"sha1","digits":6,"period":30,"pinned":true,"tags":["work"]}]}"#;
        let snapshot = Snapshot::decode(data).unwrap();
        assert_eq!(snapshot.entries[0].code(59).unwrap(), "287082");

        let duplicate = Snapshot {
            entries: vec![entry("1"), entry("1")],
        };
        assert_eq!(duplicate.encode(), Err(Error::InvalidData));
    }

    #[test]
    fn groups_digits() {
        assert_eq!(format_code("123456"), "123 456");
        assert_eq!(format_code("1234567"), "123 4 567");
        assert_eq!(format_code("12345678"), "123 45 678");
        assert_eq!(format_code("PV9M4"), "PV9M4");
    }
}
