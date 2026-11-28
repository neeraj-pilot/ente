use ente_core::crypto::{self, Key};
use ente_core::{Session, b64, http};
pub use ente_user_entity::WrappedKey;
use ente_user_entity::{Endpoint, KeyError};
use serde::Deserialize;

const ENDPOINT: Endpoint = Endpoint::UserEntity("location");
const PAGE_SIZE: u16 = 500;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Http(#[from] http::Error),
    #[error(transparent)]
    Crypto(#[from] crypto::Error),
    #[error(transparent)]
    Base64(#[from] b64::DecodeError),
    #[error("location tag data is not text: {0}")]
    Utf8(#[from] std::string::FromUtf8Error),
    #[error("location tag is not valid: {0}")]
    Json(#[from] serde_json::Error),
    #[error("the account has location tags but no location tag key")]
    MissingKey,
    #[error("invalid location tag diff: {0}")]
    InvalidDiff(&'static str),
}

pub type Result<T> = std::result::Result<T, Error>;

impl From<ente_user_entity::Error> for Error {
    fn from(error: ente_user_entity::Error) -> Self {
        match error {
            ente_user_entity::Error::Http(error) => Self::Http(error),
            ente_user_entity::Error::Crypto(error) => Self::Crypto(error),
            ente_user_entity::Error::Base64(error) => Self::Base64(error),
            ente_user_entity::Error::InvalidDiff(reason) => Self::InvalidDiff(reason),
        }
    }
}

impl From<KeyError> for Error {
    fn from(error: KeyError) -> Self {
        match error {
            KeyError::Crypto(error) => Self::Crypto(error),
            KeyError::Base64(error) => Self::Base64(error),
        }
    }
}

pub struct Page {
    pub updated: Vec<RemoteLocationTag>,
    pub deleted: Vec<String>,
    pub cursor: i64,
    pub has_more: bool,
}

pub struct RemoteLocationTag {
    pub id: String,
    pub updated_at: i64,
    pub data: String,
}

#[derive(Clone, Debug, PartialEq, Deserialize)]
pub struct LocationTag {
    pub name: String,
    #[serde(rename = "radius")]
    pub radius_km: f64,
    #[serde(rename = "centerPoint")]
    pub center: Center,
}

#[derive(Clone, Copy, Debug, PartialEq, Deserialize)]
pub struct Center {
    pub latitude: f64,
    pub longitude: f64,
}

impl LocationTag {
    pub fn from_json(data: &str) -> Result<Self> {
        Ok(serde_json::from_str(data)?)
    }
}

pub async fn fetch_key(session: &Session) -> Result<Option<WrappedKey>> {
    Ok(ente_user_entity::fetch_key(session, ENDPOINT).await?)
}

pub async fn diff(session: &Session, key: Option<&WrappedKey>, since: i64) -> Result<Page> {
    let page = ente_user_entity::diff(session, ENDPOINT, since, PAGE_SIZE).await?;
    let key = key.map(|key| key.open(&session.master_key)).transpose()?;
    decrypt_page(page, key.as_ref())
}

fn decrypt_page(page: ente_user_entity::Page, key: Option<&Key>) -> Result<Page> {
    let mut updated = Vec::new();
    let mut deleted = Vec::new();
    for entity in page.entities {
        if entity.is_deleted {
            deleted.push(entity.id);
        } else {
            let data = String::from_utf8(entity.decrypt(key.ok_or(Error::MissingKey)?)?)?;
            updated.push(RemoteLocationTag {
                id: entity.id,
                updated_at: entity.updated_at,
                data,
            });
        }
    }
    Ok(Page {
        updated,
        deleted,
        cursor: page.cursor,
        has_more: page.has_more,
    })
}

#[cfg(test)]
mod tests {
    use ente_core::crypto::blob;
    use ente_user_entity::Entity;
    use serde_json::json;

    use super::*;

    fn sealed(id: &str, updated_at: i64, plaintext: &[u8], key: &Key) -> Entity {
        let encrypted = blob::encrypt(plaintext, key).unwrap();
        Entity {
            id: id.to_owned(),
            encrypted_data: Some(b64::encode(&encrypted.encrypted_data)),
            header: Some(b64::encode(encrypted.decryption_header.as_bytes())),
            is_deleted: false,
            updated_at,
        }
    }

    fn page(entities: Vec<Entity>, key: Option<&Key>) -> Result<Page> {
        decrypt_page(
            ente_user_entity::Page {
                entities,
                cursor: 30,
                has_more: false,
            },
            key,
        )
    }

    #[test]
    fn reads_the_fields_the_apps_write() {
        let tag = LocationTag::from_json(
            &json!({
                "name": "Home",
                "radius": 2.0,
                "aSquare": 0.0003,
                "bSquare": 0.0004,
                "centerPoint": {"latitude": 48.85, "longitude": 2.35},
            })
            .to_string(),
        )
        .unwrap();
        assert_eq!(
            tag,
            LocationTag {
                name: "Home".into(),
                radius_km: 2.0,
                center: Center {
                    latitude: 48.85,
                    longitude: 2.35,
                },
            }
        );
        for invalid in [
            json!({"name": "Home", "centerPoint": {"latitude": 1, "longitude": 2}}),
            json!({"name": "Home", "radius": 2, "centerPoint": {"latitude": null, "longitude": 2}}),
        ] {
            assert!(matches!(
                LocationTag::from_json(&invalid.to_string()),
                Err(Error::Json(_))
            ));
        }
    }

    #[test]
    fn page_decrypts_plain_json_and_lists_deletions() {
        let key = Key::generate();
        let deleted = Entity {
            id: "t2".into(),
            encrypted_data: None,
            header: None,
            is_deleted: true,
            updated_at: 30,
        };
        let page = page(
            vec![sealed("t1", 20, br#"{"name":"Home"}"#, &key), deleted],
            Some(&key),
        )
        .unwrap();
        let updated: Vec<_> = page
            .updated
            .iter()
            .map(|tag| (tag.id.as_str(), tag.updated_at, tag.data.as_str()))
            .collect();
        assert_eq!(updated, [("t1", 20, r#"{"name":"Home"}"#)]);
        assert_eq!(page.deleted, ["t2"]);
        assert_eq!((page.cursor, page.has_more), (30, false));
    }

    #[test]
    fn live_tags_need_their_key() {
        let key = Key::generate();
        let live = || vec![sealed("t1", 5, b"{}", &key)];
        assert!(matches!(page(live(), None), Err(Error::MissingKey)));
        assert!(matches!(
            page(live(), Some(&Key::generate())),
            Err(Error::Crypto(_))
        ));
        assert!(matches!(
            page(vec![sealed("t1", 5, &[0xff], &key)], Some(&key)),
            Err(Error::Utf8(_))
        ));
    }
}
