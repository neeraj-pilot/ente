pub mod backup;
pub mod code;
#[cfg(feature = "import")]
pub mod import;
pub mod record;

use ente_core::{
    Session, b64,
    crypto::{self, Header, Key, Nonce, blob, secretbox},
    http, otp,
};
use serde::{Deserialize, Serialize};
use serde_json::json;
use uuid::Uuid;
use zeroize::Zeroizing;

pub const PAGE_SIZE: usize = 5000;

#[derive(thiserror::Error, Debug)]
pub enum Error {
    #[error(transparent)]
    Http(#[from] http::Error),
    #[error(transparent)]
    Crypto(#[from] crypto::Error),
    #[error(transparent)]
    Otp(#[from] otp::Error),
    #[error("invalid Auth base64 encoding")]
    Base64(#[from] b64::DecodeError),
    #[error("unreadable Auth record")]
    InvalidRecord,
    #[error("invalid Auth code parameters")]
    InvalidCodeParameters,
    #[error("HOTP code generation is not supported yet")]
    UnsupportedHotp,
    #[error("invalid encrypted Auth export")]
    InvalidBackup,
    #[error("unsupported Auth export version")]
    UnsupportedVersion,
    #[error("invalid Auth diff: {0}")]
    InvalidDiff(&'static str),
}

pub type Result<T> = std::result::Result<T, Error>;

#[derive(Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct WrappedKey {
    pub encrypted_key: String,
    pub header: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Entity {
    pub id: Uuid,
    pub created_at: i64,
    pub updated_at: i64,
    pub is_deleted: bool,
    pub encrypted_data: Option<String>,
    pub header: Option<String>,
}

pub async fn fetch_key(session: &Session) -> Result<Option<WrappedKey>> {
    Ok(http::retry(|| async {
        let response = session.api.get("/authenticator/key").send().await?;
        if response.status() == 404 {
            return Ok(None);
        }
        response.error_for_code().await?.json().await.map(Some)
    })
    .await?)
}

pub struct DiffPage {
    pub entities: Vec<Entity>,
    pub next_cursor: i64,
    pub has_more: bool,
    pub server_time: Option<i64>,
}

pub async fn create_key(session: &Session, key: &WrappedKey) -> Result<()> {
    session
        .api
        .post("/authenticator/key")
        .json(key)
        .send()
        .await?
        .error_for_code()
        .await?;
    Ok(())
}

pub async fn diff(session: &Session, since: i64) -> Result<DiffPage> {
    #[derive(Deserialize)]
    struct Response {
        diff: Vec<Entity>,
        timestamp: Option<i64>,
    }
    let response: Response = http::retry(|| async {
        session
            .api
            .get("/authenticator/entity/diff")
            .query(&[("sinceTime", since), ("limit", PAGE_SIZE as i64)])
            .send()
            .await?
            .error_for_code()
            .await?
            .json()
            .await
    })
    .await?;
    page(response.diff, since, PAGE_SIZE, response.timestamp)
}

fn page(
    entities: Vec<Entity>,
    since: i64,
    limit: usize,
    server_time: Option<i64>,
) -> Result<DiffPage> {
    if entities.iter().any(|entity| entity.updated_at <= since) {
        return Err(Error::InvalidDiff("entity is not newer than the cursor"));
    }
    let has_more = entities.len() >= limit;
    let next_cursor = match entities.iter().map(|entity| entity.updated_at).max() {
        None => since,
        Some(newest) if !has_more => newest,
        Some(newest) if entities.iter().all(|entity| entity.updated_at == newest) => {
            return Err(Error::InvalidDiff("a full page shares one timestamp"));
        }
        Some(newest) => newest - 1,
    };
    Ok(DiffPage {
        entities,
        next_cursor,
        has_more,
        server_time,
    })
}

pub async fn create_entity(session: &Session, encrypted_data: &str, header: &str) -> Result<Uuid> {
    #[derive(Deserialize)]
    struct Created {
        id: Uuid,
    }
    let created: Created = session
        .api
        .post("/authenticator/entity")
        .json(&json!({"encryptedData": encrypted_data, "header": header}))
        .send()
        .await?
        .error_for_code()
        .await?
        .json()
        .await?;
    Ok(created.id)
}

pub async fn update_entity(
    session: &Session,
    id: Uuid,
    encrypted_data: &str,
    header: &str,
) -> Result<()> {
    Ok(http::retry(|| async {
        session
            .api
            .put("/authenticator/entity")
            .json(&json!({"id": id, "encryptedData": encrypted_data, "header": header}))
            .send()
            .await?
            .error_for_code()
            .await
            .map(drop)
    })
    .await?)
}

pub async fn delete_entity(session: &Session, id: Uuid) -> Result<()> {
    Ok(http::retry(|| async {
        session
            .api
            .delete("/authenticator/entity")
            .query(&[("id", id)])
            .send()
            .await?
            .error_for_code()
            .await
            .map(drop)
    })
    .await?)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EncryptedEntity {
    pub encrypted_data: String,
    pub header: String,
}

pub fn wrap_key(key: &Key, master_key: &Key) -> WrappedKey {
    let encrypted = secretbox::encrypt(key.as_bytes(), master_key);
    WrappedKey {
        encrypted_key: b64::encode(&encrypted.encrypted_data),
        header: b64::encode(encrypted.nonce.as_bytes()),
    }
}

pub async fn get_or_create_key(session: &Session) -> Result<Key> {
    if let Some(wrapped) = fetch_key(session).await? {
        return open_key(&wrapped, &session.master_key);
    }
    let key = Key::generate();
    let wrapped = wrap_key(&key, &session.master_key);
    match create_key(session, &wrapped).await {
        Ok(()) => Ok(key),
        Err(error) if matches!(&error, Error::Http(http) if http.status_code() == Some(409)) => {
            if let Some(remote) = fetch_key(session).await? {
                open_key(&remote, &session.master_key)
            } else {
                Err(error)
            }
        }
        Err(error) => Err(error),
    }
}

pub fn open_key(wrapped: &WrappedKey, master_key: &Key) -> Result<Key> {
    let nonce = Nonce::try_from_slice(&b64::decode(&wrapped.header)?)?;
    let plaintext = Zeroizing::new(secretbox::decrypt(
        &b64::decode(&wrapped.encrypted_key)?,
        &nonce,
        master_key,
    )?);
    Ok(Key::try_from_slice(&plaintext)?)
}

pub fn encrypt_entity(plaintext: &[u8], key: &Key) -> Result<EncryptedEntity> {
    let encrypted = blob::encrypt(plaintext, key)?;
    Ok(EncryptedEntity {
        encrypted_data: b64::encode(&encrypted.encrypted_data),
        header: b64::encode(encrypted.decryption_header.as_bytes()),
    })
}

pub fn decrypt_entity(encrypted_data: &str, header: &str, key: &Key) -> Result<Zeroizing<Vec<u8>>> {
    let data = b64::decode(encrypted_data)?;
    let header = Header::try_from_slice(&b64::decode(header)?)?;
    Ok(Zeroizing::new(blob::decrypt_legacy(&data, &header, key)?))
}

pub fn decrypt_entities(entries: &[EncryptedEntity], key: &Key) -> Vec<Result<Zeroizing<String>>> {
    entries
        .iter()
        .map(|entry| {
            let bytes = decrypt_entity(&entry.encrypted_data, &entry.header, key)?;
            std::str::from_utf8(&bytes)
                .map(|text| Zeroizing::new(text.to_owned()))
                .map_err(|_| Error::InvalidRecord)
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use ente_core::crypto::stream::Encryptor;

    fn tombstones(stamps: &[i64]) -> Vec<Entity> {
        stamps
            .iter()
            .map(|&updated_at| Entity {
                id: Uuid::nil(),
                created_at: 0,
                updated_at,
                is_deleted: true,
                encrypted_data: None,
                header: None,
            })
            .collect()
    }

    fn cursor(stamps: &[i64], since: i64) -> (i64, bool) {
        let page = page(tombstones(stamps), since, 4, None).unwrap();
        (page.next_cursor, page.has_more)
    }

    #[test]
    fn a_short_page_moves_the_cursor_to_its_newest_row() {
        assert_eq!(cursor(&[12, 30, 20], 10), (30, false));
        assert_eq!(cursor(&[], 42), (42, false));
    }

    #[test]
    fn a_full_page_rereads_its_newest_timestamp() {
        assert_eq!(cursor(&[1, 2, 3, 4], 0), (3, true));
        assert_eq!(cursor(&[1, 2, 3, 1000], 0), (999, true));
    }

    #[test]
    fn rows_at_or_before_the_cursor_or_a_tied_full_page_are_invalid() {
        for (stamps, since) in [(&[10][..], 10), (&[11, 9], 10), (&[7, 7, 7, 7], 0)] {
            assert!(matches!(
                page(tombstones(stamps), since, 4, None),
                Err(Error::InvalidDiff(_))
            ));
        }
    }

    #[test]
    fn wrap_and_open_key_round_trip() {
        let master = Key::generate();
        let auth_key = Key::generate();
        let wrapped = wrap_key(&auth_key, &master);
        assert_eq!(open_key(&wrapped, &master).unwrap(), auth_key);
        assert!(open_key(&wrapped, &Key::generate()).is_err());
    }

    #[test]
    fn entity_encryption_and_legacy_decryption_round_trip() {
        let key = Key::generate();
        let plaintext = br#""otpauth://totp/Example?secret=JBSWY3DPEHPK3PXP""#;
        let encrypted = encrypt_entity(plaintext, &key).unwrap();
        assert_eq!(
            decrypt_entity(&encrypted.encrypted_data, &encrypted.header, &key)
                .unwrap()
                .as_slice(),
            plaintext
        );
        assert!(
            decrypt_entity(
                &encrypted.encrypted_data,
                &encrypted.header,
                &Key::generate()
            )
            .is_err()
        );
        assert!(decrypt_entity("not-base64!", &encrypted.header, &key).is_err());
        assert!(decrypt_entity(&encrypted.encrypted_data, "AAAA", &key).is_err());

        // Pre-November 2025 Auth entities omitted the secretstream TAG_FINAL marker.
        let mut stream = Encryptor::new(&key);
        let legacy_cipher = stream.push(plaintext, false).unwrap();
        let legacy_header = b64::encode(stream.header().as_bytes());
        assert_eq!(
            decrypt_entity(&b64::encode(&legacy_cipher), &legacy_header, &key)
                .unwrap()
                .as_slice(),
            plaintext
        );
    }

    #[test]
    fn batch_decryption_returns_per_entry_results_without_aborting() {
        let key = Key::generate();
        let first = encrypt_entity(br#""otpauth://totp/First?secret=AAA""#, &key).unwrap();
        let corrupt = EncryptedEntity {
            encrypted_data: "not-base64!".into(),
            header: first.header.clone(),
        };
        let non_utf8 = encrypt_entity(&[0xff, 0xfe], &key).unwrap();
        let last = encrypt_entity(br#""otpauth://totp/Last?secret=BBB""#, &key).unwrap();

        let results = decrypt_entities(&[first, corrupt, non_utf8, last], &key);
        assert_eq!(results.len(), 4);
        assert_eq!(
            results[0].as_ref().unwrap().as_str(),
            r#""otpauth://totp/First?secret=AAA""#
        );
        assert!(matches!(results[1], Err(Error::Base64(_))));
        assert!(matches!(results[2], Err(Error::InvalidRecord)));
        assert_eq!(
            results[3].as_ref().unwrap().as_str(),
            r#""otpauth://totp/Last?secret=BBB""#
        );
    }
}
