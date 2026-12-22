#[cfg(feature = "gzip")]
use std::io::{Read, Write};

use ente_core::crypto::{self, Header, Key, Nonce, SecretVec, blob, secretbox};
use ente_core::{Session, b64, http};
#[cfg(feature = "gzip")]
use flate2::Compression;
#[cfg(feature = "gzip")]
use flate2::read::GzDecoder;
#[cfg(feature = "gzip")]
use flate2::write::GzEncoder;
use serde::{Deserialize, Serialize};
#[cfg(feature = "gzip")]
use zeroize::Zeroize;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Http(#[from] http::Error),
    #[error(transparent)]
    Crypto(#[from] crypto::Error),
    #[error(transparent)]
    Base64(#[from] b64::DecodeError),
    #[cfg(feature = "gzip")]
    #[error("entity data could not be decompressed: {0}")]
    Decompress(std::io::Error),
    #[cfg(feature = "gzip")]
    #[error("entity data could not be compressed: {0}")]
    Compress(std::io::Error),
    #[error("entity data is not valid UTF-8: {0}")]
    InvalidUtf8(#[from] std::string::FromUtf8Error),
    #[error("the account has entities of this type but no entity key")]
    MissingKey,
    #[error("user entity conflict")]
    Conflict,
    #[error("invalid entity diff: {0}")]
    InvalidDiff(&'static str),
}

pub type Result<T> = std::result::Result<T, Error>;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum EntityType {
    #[serde(rename = "location")]
    Location,
    #[serde(rename = "person")]
    Person,
    #[serde(rename = "cgroup")]
    CGroup,
    #[serde(rename = "smart_album")]
    SmartAlbum,
    #[serde(rename = "memory")]
    Memory,
    #[serde(rename = "contact")]
    Contact,
    #[serde(rename = "space")]
    Space,
    #[serde(rename = "library_share")]
    LibraryShare,
}

impl EntityType {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Location => "location",
            Self::Person => "person",
            Self::CGroup => "cgroup",
            Self::SmartAlbum => "smart_album",
            Self::Memory => "memory",
            Self::Contact => "contact",
            Self::Space => "space",
            Self::LibraryShare => "library_share",
        }
    }

    pub const fn is_gzipped(self) -> bool {
        !matches!(self, Self::Location | Self::Person)
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WrappedKey {
    pub encrypted_key: String,
    pub header: String,
}

pub struct ResolvedKey {
    pub key: Key,
    pub wrapped: WrappedKey,
}

pub fn wrap_key(key: &Key, master_key: &Key) -> WrappedKey {
    let encrypted = secretbox::encrypt(key.as_bytes(), master_key);
    WrappedKey {
        encrypted_key: b64::encode(&encrypted.encrypted_data),
        header: b64::encode(encrypted.nonce.as_bytes()),
    }
}

pub fn open_key(wrapped: &WrappedKey, master_key: &Key) -> Result<Key> {
    let encrypted_key = b64::decode(&wrapped.encrypted_key)?;
    let header = b64::decode(&wrapped.header)?;
    let plaintext = SecretVec::new(secretbox::decrypt(
        &encrypted_key,
        &Nonce::try_from_slice(&header)?,
        master_key,
    )?);
    Ok(Key::try_from_slice(&plaintext)?)
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct EntityKeyRequest<'a> {
    r#type: EntityType,
    encrypted_key: &'a str,
    header: &'a str,
}

pub async fn fetch_key(session: &Session, entity_type: EntityType) -> Result<Option<WrappedKey>> {
    http::retry(|| async {
        let response = session
            .api
            .get("/user-entity/key")
            .query(&[("type", entity_type.as_str())])
            .send()
            .await?;
        if response.status() == 404 {
            return Ok(None);
        }
        response.error_for_code().await?.json().await.map(Some)
    })
    .await
    .map_err(Into::into)
}

pub async fn create_key(
    session: &Session,
    entity_type: EntityType,
    wrapped: &WrappedKey,
) -> Result<()> {
    let response = session
        .api
        .post("/user-entity/key")
        .json(&EntityKeyRequest {
            r#type: entity_type,
            encrypted_key: &wrapped.encrypted_key,
            header: &wrapped.header,
        })
        .send()
        .await?;
    if response.status() == 409 {
        return Err(Error::Conflict);
    }
    response.error_for_code().await?;
    Ok(())
}

pub async fn ensure_key(
    session: &Session,
    entity_type: EntityType,
    wrapped: &WrappedKey,
) -> Result<WrappedKey> {
    let response = session
        .api
        .post("/user-entity/key/ensure")
        .json(&EntityKeyRequest {
            r#type: entity_type,
            encrypted_key: &wrapped.encrypted_key,
            header: &wrapped.header,
        })
        .send()
        .await?;
    Ok(response.error_for_code().await?.json().await?)
}

pub async fn get_or_create_key(
    session: &Session,
    entity_type: EntityType,
    cached: Option<&WrappedKey>,
) -> Result<ResolvedKey> {
    if let Some(wrapped) = cached {
        let key = open_key(wrapped, &session.master_key)?;
        return Ok(ResolvedKey {
            key,
            wrapped: wrapped.clone(),
        });
    }
    if let Some(wrapped) = fetch_key(session, entity_type).await? {
        let key = open_key(&wrapped, &session.master_key)?;
        return Ok(ResolvedKey { key, wrapped });
    }
    let key = Key::generate();
    let wrapped = wrap_key(&key, &session.master_key);
    match create_key(session, entity_type, &wrapped).await {
        Ok(()) => Ok(ResolvedKey { key, wrapped }),
        Err(Error::Conflict) => {
            let remote = fetch_key(session, entity_type)
                .await?
                .ok_or(Error::Conflict)?;
            let key = open_key(&remote, &session.master_key)?;
            Ok(ResolvedKey {
                key,
                wrapped: remote,
            })
        }
        Err(error) => Err(error),
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RawEntity {
    pub id: String,
    #[serde(default, rename = "userID")]
    pub user_id: i64,
    #[serde(default, rename = "type")]
    pub entity_type: Option<EntityType>,
    pub encrypted_data: Option<String>,
    pub header: Option<String>,
    pub is_deleted: bool,
    #[serde(default)]
    pub created_at: i64,
    pub updated_at: i64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DiffPage {
    pub entities: Vec<RawEntity>,
    pub cursor: i64,
    pub has_more: bool,
}

pub fn page(entities: Vec<RawEntity>, since: i64, limit: u16) -> Result<DiffPage> {
    if entities.iter().any(|entity| entity.updated_at <= since) {
        return Err(Error::InvalidDiff("entity is not newer than the cursor"));
    }
    let has_more = entities.len() >= usize::from(limit);
    let cursor = next_cursor(&entities, since, has_more)?;
    Ok(DiffPage {
        entities,
        cursor,
        has_more,
    })
}

fn next_cursor(entities: &[RawEntity], since: i64, has_more: bool) -> Result<i64> {
    let Some(newest) = entities.iter().map(|entity| entity.updated_at).max() else {
        return Ok(since);
    };
    if !has_more {
        return Ok(newest);
    }
    if entities.iter().all(|entity| entity.updated_at == newest) {
        return Err(Error::InvalidDiff("a full page shares one timestamp"));
    }
    Ok(newest - 1)
}

pub async fn diff(
    session: &Session,
    entity_type: EntityType,
    since: i64,
    limit: u16,
) -> Result<DiffPage> {
    #[derive(Deserialize)]
    struct Response {
        diff: Vec<RawEntity>,
    }
    let query = [
        ("sinceTime", since.to_string()),
        ("limit", limit.to_string()),
        ("type", entity_type.as_str().to_owned()),
    ];
    let response: Response = http::retry(|| async {
        session
            .api
            .get("/user-entity/entity/diff")
            .query(&query)
            .send()
            .await?
            .error_for_code()
            .await?
            .json()
            .await
    })
    .await?;
    page(response.diff, since, limit)
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SealedPayload {
    pub encrypted_data: String,
    pub header: String,
}

pub fn seal_bytes(plaintext: &[u8], key: &Key) -> Result<SealedPayload> {
    let encrypted = blob::encrypt(plaintext, key)?;
    Ok(SealedPayload {
        encrypted_data: b64::encode(&encrypted.encrypted_data),
        header: b64::encode(encrypted.decryption_header.as_bytes()),
    })
}

pub fn open_bytes(encrypted_data: &str, header: &str, key: &Key) -> Result<Vec<u8>> {
    Ok(blob::decrypt(
        &b64::decode(encrypted_data)?,
        &Header::try_from_slice(&b64::decode(header)?)?,
        key,
    )?)
}

pub async fn create(
    session: &Session,
    entity_type: EntityType,
    id: Option<&str>,
    sealed: &SealedPayload,
) -> Result<RawEntity> {
    #[derive(Serialize)]
    #[serde(rename_all = "camelCase")]
    struct Request<'a> {
        r#type: EntityType,
        #[serde(skip_serializing_if = "Option::is_none")]
        id: Option<&'a str>,
        encrypted_data: &'a str,
        header: &'a str,
    }
    let response = session
        .api
        .post("/user-entity/entity")
        .json(&Request {
            r#type: entity_type,
            id,
            encrypted_data: &sealed.encrypted_data,
            header: &sealed.header,
        })
        .send()
        .await?;
    if response.status() == 409 {
        return Err(Error::Conflict);
    }
    Ok(response.error_for_code().await?.json().await?)
}

pub async fn update(
    session: &Session,
    entity_type: EntityType,
    id: &str,
    sealed: &SealedPayload,
    expected_updated_at: Option<i64>,
) -> Result<RawEntity> {
    #[derive(Serialize)]
    #[serde(rename_all = "camelCase")]
    struct Request<'a> {
        id: &'a str,
        r#type: EntityType,
        encrypted_data: &'a str,
        header: &'a str,
        #[serde(skip_serializing_if = "Option::is_none")]
        expected_updated_at: Option<i64>,
    }
    let response = session
        .api
        .put("/user-entity/entity")
        .json(&Request {
            id,
            r#type: entity_type,
            encrypted_data: &sealed.encrypted_data,
            header: &sealed.header,
            expected_updated_at,
        })
        .send()
        .await?;
    if response.status() == 409 {
        return Err(Error::Conflict);
    }
    Ok(response.error_for_code().await?.json().await?)
}

pub async fn delete(session: &Session, id: &str) -> Result<()> {
    session
        .api
        .delete("/user-entity/entity")
        .query(&[("id", id)])
        .send()
        .await?
        .error_for_code()
        .await?;
    Ok(())
}

#[cfg(feature = "gzip")]
pub fn seal_payload(entity_type: EntityType, plaintext: &str, key: &Key) -> Result<SealedPayload> {
    if !entity_type.is_gzipped() {
        return seal_bytes(plaintext.as_bytes(), key);
    }
    let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
    encoder
        .write_all(plaintext.as_bytes())
        .map_err(Error::Compress)?;
    let mut compressed = encoder.finish().map_err(Error::Compress)?;
    let result = seal_bytes(&compressed, key);
    compressed.zeroize();
    result
}

#[cfg(feature = "gzip")]
pub fn open_payload(
    entity_type: EntityType,
    encrypted_data: &str,
    header: &str,
    key: &Key,
) -> Result<String> {
    let mut raw = open_bytes(encrypted_data, header, key)?;
    if !entity_type.is_gzipped() {
        return Ok(String::from_utf8(raw)?);
    }
    let mut json = String::new();
    let result = GzDecoder::new(raw.as_slice())
        .read_to_string(&mut json)
        .map_err(Error::Decompress);
    raw.zeroize();
    result?;
    Ok(json)
}

#[cfg(feature = "gzip")]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Entity {
    pub id: String,
    pub user_id: i64,
    pub updated_at: i64,
    pub data: String,
}

#[cfg(feature = "gzip")]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DecryptedDiffPage {
    pub updated: Vec<Entity>,
    pub deleted: Vec<String>,
    pub cursor: i64,
    pub has_more: bool,
    pub wrapped_key: Option<WrappedKey>,
}

#[cfg(feature = "gzip")]
pub async fn diff_decrypted(
    session: &Session,
    entity_type: EntityType,
    since: i64,
    limit: u16,
    cached_key: Option<&WrappedKey>,
) -> Result<DecryptedDiffPage> {
    let diff = diff(session, entity_type, since, limit).await?;
    let (key, wrapped_key) = if diff.entities.iter().any(|entity| !entity.is_deleted) {
        if let Some(cached) = cached_key {
            (Some(open_key(cached, &session.master_key)?), None)
        } else {
            let wrapped = fetch_key(session, entity_type)
                .await?
                .ok_or(Error::MissingKey)?;
            let key = open_key(&wrapped, &session.master_key)?;
            (Some(key), Some(wrapped))
        }
    } else {
        (None, None)
    };
    decrypt_page(entity_type, diff, key.as_ref(), wrapped_key)
}

#[cfg(feature = "gzip")]
fn decrypt_page(
    entity_type: EntityType,
    diff: DiffPage,
    key: Option<&Key>,
    wrapped_key: Option<WrappedKey>,
) -> Result<DecryptedDiffPage> {
    let mut updated = Vec::new();
    let mut deleted = Vec::new();
    for entity in diff.entities {
        if entity.is_deleted {
            deleted.push(entity.id);
        } else {
            let (Some(encrypted_data), Some(header)) = (&entity.encrypted_data, &entity.header)
            else {
                return Err(Error::InvalidDiff("live entity without encrypted data"));
            };
            let key = key.ok_or(Error::MissingKey)?;
            let data = open_payload(entity_type, encrypted_data, header, key)?;
            updated.push(Entity {
                id: entity.id,
                user_id: entity.user_id,
                updated_at: entity.updated_at,
                data,
            });
        }
    }
    Ok(DecryptedDiffPage {
        updated,
        deleted,
        cursor: diff.cursor,
        has_more: diff.has_more,
        wrapped_key,
    })
}

#[cfg(feature = "gzip")]
pub struct SavedEntity {
    pub entity: Entity,
    pub wrapped_key: Option<WrappedKey>,
}

#[cfg(feature = "gzip")]
pub async fn save(
    session: &Session,
    entity_type: EntityType,
    id: Option<&str>,
    create_with_id: bool,
    plaintext: &str,
    expected_updated_at: Option<i64>,
    cached_key: Option<&WrappedKey>,
) -> Result<SavedEntity> {
    let (key, wrapped_key) = if let Some(cached) = cached_key {
        (open_key(cached, &session.master_key)?, None)
    } else {
        let resolved = get_or_create_key(session, entity_type, None).await?;
        (resolved.key, Some(resolved.wrapped))
    };
    let sealed = seal_payload(entity_type, plaintext, &key)?;
    let raw = match (id, create_with_id) {
        (Some(id), false) => update(session, entity_type, id, &sealed, expected_updated_at).await?,
        (id, _) => create(session, entity_type, id, &sealed).await?,
    };
    Ok(SavedEntity {
        entity: Entity {
            id: raw.id,
            user_id: raw.user_id,
            updated_at: raw.updated_at,
            data: plaintext.to_owned(),
        },
        wrapped_key,
    })
}

#[cfg(test)]
mod tests {
    use ente_core::crypto::SecretKey;
    use ente_core::http::{ApiConfig, Auth};
    use mockito::{Matcher, Server};
    use serde_json::json;

    use super::*;

    fn test_session(origin: String, master_key: Key) -> Session {
        Session::new(
            ApiConfig {
                origin,
                client_package: Some("io.ente.photos".to_owned()),
                client_version: None,
                user_agent: Some("ente-user-entity-test".to_owned()),
                auth: Some(Auth::User("token".to_owned())),
            },
            7,
            master_key,
            Key::generate(),
            SecretKey::generate(),
            None,
        )
        .unwrap()
    }

    fn tombstone(id: &str, updated_at: i64) -> RawEntity {
        RawEntity {
            id: id.to_owned(),
            user_id: 7,
            entity_type: Some(EntityType::CGroup),
            encrypted_data: None,
            header: None,
            is_deleted: true,
            created_at: updated_at,
            updated_at,
        }
    }

    #[test]
    fn wraps_and_opens_entity_key() {
        let master = Key::generate();
        let entity_key = Key::generate();
        let wrapped = wrap_key(&entity_key, &master);
        let opened = open_key(&wrapped, &master).unwrap();
        assert_eq!(opened.as_bytes(), entity_key.as_bytes());
        assert!(open_key(&wrapped, &Key::generate()).is_err());
    }

    #[test]
    fn seals_and_opens_raw_bytes() {
        let key = Key::generate();
        let sealed = seal_bytes(b"hello", &key).unwrap();
        assert_eq!(
            open_bytes(&sealed.encrypted_data, &sealed.header, &key).unwrap(),
            b"hello"
        );
    }

    #[test]
    fn empty_page_keeps_cursor() {
        let diff = page(Vec::new(), 42, 500).unwrap();
        assert!(diff.entities.is_empty());
        assert_eq!(diff.cursor, 42);
        assert!(!diff.has_more);
    }

    #[test]
    fn short_page_advances_to_newest() {
        let diff = page(vec![tombstone("a", 15), tombstone("b", 25)], 10, 500).unwrap();
        assert_eq!(diff.cursor, 25);
        assert!(!diff.has_more);
    }

    #[test]
    fn full_page_rereads_newest_timestamp() {
        let entities = (1..=500)
            .map(|stamp| tombstone(&stamp.to_string(), stamp))
            .collect();
        let diff = page(entities, 0, 500).unwrap();
        assert!(diff.has_more);
        assert_eq!(diff.cursor, 499);
    }

    #[test]
    fn full_page_sharing_one_timestamp_fails() {
        let entities = (0..500)
            .map(|index| tombstone(&index.to_string(), 7))
            .collect();
        assert!(matches!(page(entities, 0, 500), Err(Error::InvalidDiff(_))));
    }

    #[test]
    fn rejects_stale_row() {
        assert!(matches!(
            page(vec![tombstone("a", 10)], 10, 500),
            Err(Error::InvalidDiff(_))
        ));
    }

    #[test]
    fn raw_entity_defaults_omitted_fields() {
        let entity: RawEntity = serde_json::from_value(json!({
            "id": "p1",
            "encryptedData": "abc",
            "header": "def",
            "isDeleted": false,
            "updatedAt": 12
        }))
        .unwrap();
        assert_eq!(entity.user_id, 0);
        assert_eq!(entity.entity_type, None);
        assert_eq!(entity.created_at, 0);
    }

    #[tokio::test]
    async fn update_maps_409_to_conflict() {
        let mut server = Server::new_async().await;
        let mock = server
            .mock("PUT", "/user-entity/entity")
            .with_status(409)
            .expect(1)
            .create_async()
            .await;
        let session = test_session(server.url(), Key::generate());
        let sealed = seal_bytes(b"{}", &Key::generate()).unwrap();
        let err = update(
            &session,
            EntityType::LibraryShare,
            "ls_7_8",
            &sealed,
            Some(10),
        )
        .await
        .unwrap_err();
        assert!(matches!(err, Error::Conflict));
        mock.assert_async().await;
    }

    #[tokio::test]
    async fn get_or_create_key_refetches_after_409() {
        let mut server = Server::new_async().await;
        let master = Key::generate();
        let existing_key = Key::generate();
        let existing_wrapped = wrap_key(&existing_key, &master);

        let first_get = server
            .mock("GET", "/user-entity/key")
            .match_query(Matcher::UrlEncoded("type".into(), "contact".into()))
            .with_status(404)
            .expect(1)
            .create_async()
            .await;
        let create_mock = server
            .mock("POST", "/user-entity/key")
            .with_status(409)
            .expect(1)
            .create_async()
            .await;
        let second_get = server
            .mock("GET", "/user-entity/key")
            .match_query(Matcher::UrlEncoded("type".into(), "contact".into()))
            .with_status(200)
            .with_body(
                json!({
                    "userID": 7,
                    "type": "contact",
                    "encryptedKey": existing_wrapped.encrypted_key,
                    "header": existing_wrapped.header,
                    "createdAt": 1
                })
                .to_string(),
            )
            .expect(1)
            .create_async()
            .await;

        let session = test_session(server.url(), master);
        let resolved = get_or_create_key(&session, EntityType::Contact, None)
            .await
            .unwrap();
        assert_eq!(resolved.key.as_bytes(), existing_key.as_bytes());
        assert_eq!(resolved.wrapped, existing_wrapped);

        first_get.assert_async().await;
        create_mock.assert_async().await;
        second_get.assert_async().await;
    }

    #[cfg(feature = "gzip")]
    #[test]
    fn round_trips_plain_and_gzipped_payloads() {
        let key = Key::generate();
        for entity_type in [
            EntityType::Location,
            EntityType::Person,
            EntityType::CGroup,
            EntityType::LibraryShare,
        ] {
            let plaintext = r#"{"name":"Ada"}"#;
            let sealed = seal_payload(entity_type, plaintext, &key).unwrap();
            let opened =
                open_payload(entity_type, &sealed.encrypted_data, &sealed.header, &key).unwrap();
            assert_eq!(opened, plaintext, "{entity_type:?}");
        }
        let plain = seal_payload(EntityType::Location, r#"{"x":1}"#, &key).unwrap();
        assert!(
            open_payload(
                EntityType::CGroup,
                &plain.encrypted_data,
                &plain.header,
                &key
            )
            .is_err()
        );
    }

    #[cfg(feature = "gzip")]
    #[tokio::test]
    async fn diff_decrypted_skips_key_for_deletions_and_reports_missing_key() {
        let mut server = Server::new_async().await;
        let session = test_session(server.url(), Key::generate());

        let del_mock = server
            .mock("GET", "/user-entity/entity/diff")
            .match_query(Matcher::AllOf(vec![
                Matcher::UrlEncoded("sinceTime".into(), "0".into()),
                Matcher::UrlEncoded("limit".into(), "500".into()),
                Matcher::UrlEncoded("type".into(), "cgroup".into()),
            ]))
            .with_status(200)
            .with_body(
                json!({
                    "diff": [{"id": "p1", "isDeleted": true, "updatedAt": 5}]
                })
                .to_string(),
            )
            .expect(1)
            .create_async()
            .await;

        let page = diff_decrypted(&session, EntityType::CGroup, 0, 500, None)
            .await
            .unwrap();
        assert_eq!(page.deleted, ["p1"]);
        assert!(page.updated.is_empty());
        assert!(page.wrapped_key.is_none());
        del_mock.assert_async().await;
        del_mock.remove_async().await;

        let live_mock = server
            .mock("GET", "/user-entity/entity/diff")
            .match_query(Matcher::AllOf(vec![
                Matcher::UrlEncoded("sinceTime".into(), "5".into()),
                Matcher::UrlEncoded("limit".into(), "500".into()),
                Matcher::UrlEncoded("type".into(), "cgroup".into()),
            ]))
            .with_status(200)
            .with_body(
                json!({
                    "diff": [{"id": "p2", "encryptedData": "abc", "header": "def", "isDeleted": false, "updatedAt": 6}]
                })
                .to_string(),
            )
            .expect(1)
            .create_async()
            .await;
        let key_mock = server
            .mock("GET", "/user-entity/key")
            .match_query(Matcher::UrlEncoded("type".into(), "cgroup".into()))
            .with_status(404)
            .expect(1)
            .create_async()
            .await;

        let err = diff_decrypted(&session, EntityType::CGroup, 5, 500, None)
            .await
            .unwrap_err();
        assert!(matches!(err, Error::MissingKey));
        live_mock.assert_async().await;
        key_mock.assert_async().await;
    }

    #[cfg(feature = "gzip")]
    #[test]
    fn decrypt_page_rejects_live_entity_without_encrypted_data() {
        let key = Key::generate();
        let diff = DiffPage {
            entities: vec![RawEntity {
                id: "p1".to_owned(),
                user_id: 7,
                entity_type: Some(EntityType::CGroup),
                encrypted_data: None,
                header: Some("def".to_owned()),
                is_deleted: false,
                created_at: 5,
                updated_at: 5,
            }],
            cursor: 5,
            has_more: false,
        };
        assert!(matches!(
            decrypt_page(EntityType::CGroup, diff, Some(&key), None),
            Err(Error::InvalidDiff(_))
        ));
    }
}
