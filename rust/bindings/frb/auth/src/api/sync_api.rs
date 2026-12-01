use ente_core::crypto::{Key, SecretVec};
use ente_frb_lib::session::Session;
use flutter_rust_bridge::frb;
use uuid::Uuid;

pub enum AuthSyncError {
    Unauthorized,
    Other { message: String },
}

impl From<ente_auth::Error> for AuthSyncError {
    fn from(error: ente_auth::Error) -> Self {
        match &error {
            ente_auth::Error::Http(http) if http.status_code() == Some(401) => Self::Unauthorized,
            _ => Self::Other {
                message: ente_core::error::chain(&error),
            },
        }
    }
}

impl From<uuid::Error> for AuthSyncError {
    fn from(error: uuid::Error) -> Self {
        Self::Other {
            message: error.to_string(),
        }
    }
}

pub struct EncryptedEntity {
    pub encrypted_data: String,
    pub header: String,
}

pub enum DecryptedEntity {
    Plaintext { value: String },
    Failed { message: String },
}

pub struct AuthEntity {
    pub id: String,
    pub encrypted_data: String,
    pub header: String,
    pub created_at: i64,
    pub updated_at: i64,
}

pub struct AuthDiffPage {
    pub entities: Vec<AuthEntity>,
    pub deleted_ids: Vec<String>,
    pub next_cursor: i64,
    pub has_more: bool,
    pub server_time: Option<i64>,
}

pub async fn get_or_create_key(session: &Session) -> Result<Vec<u8>, AuthSyncError> {
    let key = ente_auth::get_or_create_key(session.as_ref()).await?;
    Ok(key.as_bytes().to_vec())
}

#[frb(sync)]
pub fn generate_key() -> Vec<u8> {
    Key::generate().as_bytes().to_vec()
}

#[frb(sync)]
pub fn encrypt_entity(plaintext: String, key: Vec<u8>) -> Result<EncryptedEntity, AuthSyncError> {
    let key = Key::try_from(SecretVec::new(key)).map_err(ente_auth::Error::from)?;
    let encrypted = ente_auth::encrypt_entity(plaintext.as_bytes(), &key)?;
    Ok(EncryptedEntity {
        encrypted_data: encrypted.encrypted_data,
        header: encrypted.header,
    })
}

pub fn decrypt_entities(
    entries: Vec<EncryptedEntity>,
    key: Vec<u8>,
) -> Result<Vec<DecryptedEntity>, AuthSyncError> {
    let key = Key::try_from(SecretVec::new(key)).map_err(ente_auth::Error::from)?;
    Ok(entries
        .into_iter()
        .map(|entry| decrypt_one(&entry, &key))
        .collect())
}

fn decrypt_one(entry: &EncryptedEntity, key: &Key) -> DecryptedEntity {
    let result =
        ente_auth::decrypt_entity(&entry.encrypted_data, &entry.header, key).and_then(|bytes| {
            std::str::from_utf8(&bytes)
                .map(str::to_owned)
                .map_err(|_| ente_auth::Error::InvalidRecord)
        });
    match result {
        Ok(value) => DecryptedEntity::Plaintext { value },
        Err(error) => DecryptedEntity::Failed {
            message: ente_core::error::chain(&error),
        },
    }
}

pub async fn get_diff(session: &Session, since_time: i64) -> Result<AuthDiffPage, AuthSyncError> {
    let page = ente_auth::diff(session.as_ref(), since_time).await?;
    let mut entities = Vec::new();
    let mut deleted_ids = Vec::new();
    for entity in page.entities {
        if entity.is_deleted {
            deleted_ids.push(entity.id.to_string());
            continue;
        }
        let (Some(encrypted_data), Some(header)) = (entity.encrypted_data, entity.header) else {
            return Err(ente_auth::Error::InvalidRecord.into());
        };
        entities.push(AuthEntity {
            id: entity.id.to_string(),
            encrypted_data,
            header,
            created_at: entity.created_at,
            updated_at: entity.updated_at,
        });
    }
    Ok(AuthDiffPage {
        entities,
        deleted_ids,
        next_cursor: page.next_cursor,
        has_more: page.has_more,
        server_time: page.server_time,
    })
}

pub async fn create_entity(
    session: &Session,
    encrypted_data: String,
    header: String,
) -> Result<String, AuthSyncError> {
    let id = ente_auth::create_entity(session.as_ref(), &encrypted_data, &header).await?;
    Ok(id.to_string())
}

pub async fn update_entity(
    session: &Session,
    id: String,
    encrypted_data: String,
    header: String,
) -> Result<(), AuthSyncError> {
    let id = Uuid::try_parse(&id)?;
    Ok(ente_auth::update_entity(session.as_ref(), id, &encrypted_data, &header).await?)
}

pub async fn delete_entity(session: &Session, id: String) -> Result<(), AuthSyncError> {
    let id = Uuid::try_parse(&id)?;
    Ok(ente_auth::delete_entity(session.as_ref(), id).await?)
}
