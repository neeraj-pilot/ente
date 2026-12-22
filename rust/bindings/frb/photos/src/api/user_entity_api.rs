use ente_frb_lib::session::Session;
use ente_user_entity::{
    DecryptedDiffPage, Entity, EntityType, Error, ResolvedKey, SavedEntity, WrappedKey,
};
use flutter_rust_bridge::frb;

#[frb(non_opaque)]
pub enum UserEntityError {
    Conflict,
    Other { message: String },
}

impl From<Error> for UserEntityError {
    fn from(error: Error) -> Self {
        match error {
            Error::Conflict => Self::Conflict,
            other => Self::Other {
                message: ente_core::error::chain(&other),
            },
        }
    }
}

pub enum UserEntityType {
    Location,
    Person,
    CGroup,
    SmartAlbum,
    Memory,
    Contact,
    Space,
    LibraryShare,
}

impl From<UserEntityType> for EntityType {
    fn from(value: UserEntityType) -> Self {
        match value {
            UserEntityType::Location => Self::Location,
            UserEntityType::Person => Self::Person,
            UserEntityType::CGroup => Self::CGroup,
            UserEntityType::SmartAlbum => Self::SmartAlbum,
            UserEntityType::Memory => Self::Memory,
            UserEntityType::Contact => Self::Contact,
            UserEntityType::Space => Self::Space,
            UserEntityType::LibraryShare => Self::LibraryShare,
        }
    }
}

#[frb(non_opaque)]
pub struct WrappedUserEntityKey {
    pub encrypted_key: String,
    pub header: String,
}

impl From<WrappedKey> for WrappedUserEntityKey {
    fn from(value: WrappedKey) -> Self {
        Self {
            encrypted_key: value.encrypted_key,
            header: value.header,
        }
    }
}

impl From<WrappedUserEntityKey> for WrappedKey {
    fn from(value: WrappedUserEntityKey) -> Self {
        Self {
            encrypted_key: value.encrypted_key,
            header: value.header,
        }
    }
}

pub struct ResolvedUserEntityKey {
    pub key: Vec<u8>,
    pub wrapped: WrappedUserEntityKey,
}

impl From<ResolvedKey> for ResolvedUserEntityKey {
    fn from(value: ResolvedKey) -> Self {
        Self {
            key: value.key.as_bytes().to_vec(),
            wrapped: value.wrapped.into(),
        }
    }
}

pub struct UserEntityRecord {
    pub id: String,
    pub user_id: i64,
    pub updated_at: i64,
    pub data: String,
}

impl From<Entity> for UserEntityRecord {
    fn from(value: Entity) -> Self {
        Self {
            id: value.id,
            user_id: value.user_id,
            updated_at: value.updated_at,
            data: value.data,
        }
    }
}

pub struct UserEntityDiffPage {
    pub updated: Vec<UserEntityRecord>,
    pub deleted: Vec<String>,
    pub cursor: i64,
    pub has_more: bool,
    pub wrapped_key: Option<WrappedUserEntityKey>,
}

impl From<DecryptedDiffPage> for UserEntityDiffPage {
    fn from(value: DecryptedDiffPage) -> Self {
        Self {
            updated: value.updated.into_iter().map(Into::into).collect(),
            deleted: value.deleted,
            cursor: value.cursor,
            has_more: value.has_more,
            wrapped_key: value.wrapped_key.map(Into::into),
        }
    }
}

pub struct SavedUserEntity {
    pub entity: UserEntityRecord,
    pub wrapped_key: Option<WrappedUserEntityKey>,
}

impl From<SavedEntity> for SavedUserEntity {
    fn from(value: SavedEntity) -> Self {
        Self {
            entity: value.entity.into(),
            wrapped_key: value.wrapped_key.map(Into::into),
        }
    }
}

pub async fn get_or_create_key(
    session: &Session,
    entity_type: UserEntityType,
    cached: Option<WrappedUserEntityKey>,
) -> Result<ResolvedUserEntityKey, UserEntityError> {
    let cached = cached.map(Into::into);
    Ok(
        ente_user_entity::get_or_create_key(session.as_ref(), entity_type.into(), cached.as_ref())
            .await?
            .into(),
    )
}

pub async fn diff(
    session: &Session,
    entity_type: UserEntityType,
    since: i64,
    limit: u16,
    cached_key: Option<WrappedUserEntityKey>,
) -> Result<UserEntityDiffPage, UserEntityError> {
    let cached_key = cached_key.map(Into::into);
    Ok(ente_user_entity::diff_decrypted(
        session.as_ref(),
        entity_type.into(),
        since,
        limit,
        cached_key.as_ref(),
    )
    .await?
    .into())
}

pub async fn save(
    session: &Session,
    entity_type: UserEntityType,
    id: Option<String>,
    create_with_id: bool,
    plaintext: String,
    expected_updated_at: Option<i64>,
    cached_key: Option<WrappedUserEntityKey>,
) -> Result<SavedUserEntity, UserEntityError> {
    let cached_key = cached_key.map(Into::into);
    Ok(ente_user_entity::save(
        session.as_ref(),
        entity_type.into(),
        id.as_deref(),
        create_with_id,
        &plaintext,
        expected_updated_at,
        cached_key.as_ref(),
    )
    .await?
    .into())
}

pub async fn delete(session: &Session, id: String) -> Result<(), UserEntityError> {
    Ok(ente_user_entity::delete(session.as_ref(), &id).await?)
}
