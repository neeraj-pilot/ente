use hmac::{Hmac, KeyInit, Mac};
use serde::{Deserialize, Serialize};
use sha1::Sha1;
use sha2::{Sha256, Sha512};
use zeroize::Zeroizing;

#[derive(thiserror::Error, Debug, PartialEq, Eq)]
pub enum Error {
    #[error("Invalid Base32 OTP secret")]
    InvalidSecret,
    #[error("OTP requires one to ten digits and a positive period")]
    InvalidParameters,
}

pub type Result<T> = std::result::Result<T, Error>;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Algorithm {
    Sha1,
    Sha256,
    Sha512,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "generator", rename_all = "lowercase")]
pub enum Generator {
    Totp {
        algorithm: Algorithm,
        digits: u32,
        period: u32,
    },
    Steam,
}

impl Generator {
    pub fn period(self) -> u32 {
        match self {
            Self::Totp { period, .. } => period,
            Self::Steam => 30,
        }
    }

    pub fn validate(self) -> Result<()> {
        match self {
            Self::Totp { digits, period, .. } => check(u64::from(period), digits),
            Self::Steam => Ok(()),
        }
    }

    pub fn code(self, secret: &[u8], unix_seconds: u64) -> Result<String> {
        match self {
            Self::Totp {
                algorithm,
                digits,
                period,
            } => totp(secret, unix_seconds, u64::from(period), digits, algorithm),
            Self::Steam => steam(secret, unix_seconds),
        }
    }
}

pub fn decode_secret(secret: &str) -> Result<Zeroizing<Vec<u8>>> {
    let secret = Zeroizing::new(secret.trim().replace(' ', ""));
    let mut bytes = Zeroizing::new(Vec::new());
    let mut buffer = 0u32;
    let mut bits = 0;
    for byte in secret
        .trim_end_matches('=')
        .bytes()
        .map(|b| b.to_ascii_uppercase())
    {
        let value = match byte {
            b'A'..=b'Z' => byte - b'A',
            b'2'..=b'7' => byte - b'2' + 26,
            _ => return Err(Error::InvalidSecret),
        };
        buffer = (buffer << 5) | u32::from(value);
        bits += 5;
        if bits >= 8 {
            bits -= 8;
            bytes.push((buffer >> bits) as u8);
        }
    }
    if bytes.is_empty() {
        return Err(Error::InvalidSecret);
    }
    Ok(bytes)
}

pub fn totp(
    secret: &[u8],
    time: u64,
    period: u64,
    digits: u32,
    algorithm: Algorithm,
) -> Result<String> {
    check(period, digits)?;
    let value = u64::from(truncate(secret, time / period, algorithm)?);
    Ok(format!(
        "{:0width$}",
        value % 10u64.pow(digits),
        width = digits as usize
    ))
}

pub fn steam(secret: &[u8], time: u64) -> Result<String> {
    let alphabet = b"23456789BCDFGHJKMNPQRTVWXY";
    let mut value = truncate(secret, time / 30, Algorithm::Sha1)?;
    Ok((0..5)
        .map(|_| {
            let letter = alphabet[value as usize % alphabet.len()] as char;
            value /= alphabet.len() as u32;
            letter
        })
        .collect())
}

fn check(period: u64, digits: u32) -> Result<()> {
    if period == 0 || !(1..=10).contains(&digits) {
        return Err(Error::InvalidParameters);
    }
    Ok(())
}

fn digest<M: Mac + KeyInit>(secret: &[u8], counter: u64) -> Result<Zeroizing<Vec<u8>>> {
    let mut mac = M::new_from_slice(secret).map_err(|_| Error::InvalidSecret)?;
    mac.update(&counter.to_be_bytes());
    Ok(Zeroizing::new(mac.finalize().into_bytes().to_vec()))
}

fn truncate(secret: &[u8], counter: u64, algorithm: Algorithm) -> Result<u32> {
    let digest = match algorithm {
        Algorithm::Sha1 => digest::<Hmac<Sha1>>(secret, counter),
        Algorithm::Sha256 => digest::<Hmac<Sha256>>(secret, counter),
        Algorithm::Sha512 => digest::<Hmac<Sha512>>(secret, counter),
    }?;
    let offset = (digest[digest.len() - 1] & 15) as usize;
    let bytes = &digest[offset..offset + 4];
    Ok(u32::from_be_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]) & 0x7fff_ffff)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rfc6238_vectors_and_extended_formats() {
        let sha1 = b"12345678901234567890";
        let sha256 = b"12345678901234567890123456789012";
        let sha512 = b"1234567890123456789012345678901234567890123456789012345678901234";
        for (time, expected) in [
            (59, ["94287082", "46119246", "90693936"]),
            (20_000_000_000, ["65353130", "77737706", "47863826"]),
        ] {
            for ((secret, algorithm), expected) in [
                (sha1.as_slice(), Algorithm::Sha1),
                (sha256.as_slice(), Algorithm::Sha256),
                (sha512.as_slice(), Algorithm::Sha512),
            ]
            .into_iter()
            .zip(expected)
            {
                assert_eq!(totp(secret, time, 30, 8, algorithm).unwrap(), expected);
            }
        }
        assert_eq!(totp(sha1, 59, 30, 1, Algorithm::Sha1).unwrap(), "2");
        assert_eq!(
            totp(sha1, 59, 30, 10, Algorithm::Sha1).unwrap(),
            "1094287082"
        );
        assert_eq!(steam(sha1, 59).unwrap(), "PV9M4");
        assert_eq!(steam(sha1, 60).unwrap(), "B26KJ");
        for (period, digits) in [(0, 6), (30, 0), (30, 11)] {
            assert!(totp(sha1, 59, period, digits, Algorithm::Sha1).is_err());
        }
    }

    #[test]
    fn secrets_allow_app_normalization_and_short_keys() {
        let secret = decode_secret("  my= = ====  ").unwrap();
        assert_eq!(secret.as_slice(), b"f");
        assert_eq!(totp(&secret, 59, 30, 6, Algorithm::Sha1).unwrap(), "300412");
        assert_eq!(decode_secret("mzxw 6ytb").unwrap().as_slice(), b"fooba");
        for invalid in ["", "!secret!", "AAAA1", "A"] {
            assert!(decode_secret(invalid).is_err());
        }
    }

    #[test]
    fn generators_serialize_only_what_they_use() {
        let steam = Generator::Steam;
        assert_eq!(
            serde_json::to_string(&steam).unwrap(),
            r#"{"generator":"steam"}"#
        );
        assert_eq!(steam.code(b"12345678901234567890", 59).unwrap(), "PV9M4");
        let totp = Generator::Totp {
            algorithm: Algorithm::Sha256,
            digits: 8,
            period: 60,
        };
        let json = serde_json::to_string(&totp).unwrap();
        assert_eq!(
            json,
            r#"{"generator":"totp","algorithm":"sha256","digits":8,"period":60}"#
        );
        assert_eq!(serde_json::from_str::<Generator>(&json).unwrap(), totp);
        let invalid = Generator::Totp {
            algorithm: Algorithm::Sha1,
            digits: 11,
            period: 30,
        };
        assert_eq!(invalid.validate(), Err(Error::InvalidParameters));
    }
}
