mod attachment;
mod contact;

pub use attachment::{
    AttachmentType, delete_attachment, delete_profile_picture, get_attachment_encrypted,
    get_profile_picture, set_attachment, set_profile_picture,
};
pub use contact::{
    ContactData, ContactRecord, create_contact, delete_contact, get_contact, get_diff,
    update_contact,
};

use ente_core::Session;
use ente_core::b64;
use ente_core::crypto::{Key, SecretVec, secretbox};
use ente_user_entity::{EntityType, WrappedKey};
use serde::{Deserialize, Serialize};

use crate::Result;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct WrappedRootContactKey {
    pub encrypted_key: String,
    pub header: String,
}

impl From<WrappedKey> for WrappedRootContactKey {
    fn from(value: WrappedKey) -> Self {
        Self {
            encrypted_key: value.encrypted_key,
            header: value.header,
        }
    }
}

impl From<&WrappedRootContactKey> for WrappedKey {
    fn from(value: &WrappedRootContactKey) -> Self {
        Self {
            encrypted_key: value.encrypted_key.clone(),
            header: value.header.clone(),
        }
    }
}

pub struct ContactOutput<T> {
    pub value: T,
    pub wrapped_root_contact_key: Option<WrappedRootContactKey>,
}

struct RootContactKey {
    key: Key,
    wrapped: WrappedRootContactKey,
}

impl RootContactKey {
    fn encrypt_contact_key(&self, contact_key: &[u8]) -> Result<String> {
        let encrypted = secretbox::encrypt_combined(contact_key, &self.key);
        Ok(b64::encode(&encrypted))
    }

    fn decrypt_contact_key(&self, encrypted_key: &str) -> Result<SecretVec> {
        let encrypted_key = b64::decode(encrypted_key)?;
        let contact_key = secretbox::decrypt_combined(&encrypted_key, &self.key)?;
        Ok(SecretVec::new(contact_key))
    }
}

impl<T> ContactOutput<T> {
    fn new(value: T, root_contact_key: Option<RootContactKey>) -> Self {
        Self {
            value,
            wrapped_root_contact_key: root_contact_key.map(|key| key.wrapped),
        }
    }
}

async fn root_contact_key(
    session: &Session,
    cached: Option<&WrappedRootContactKey>,
) -> Result<RootContactKey> {
    let cached = cached.map(WrappedKey::from);
    let resolved =
        ente_user_entity::get_or_create_key(session, EntityType::Contact, cached.as_ref()).await?;
    Ok(RootContactKey {
        key: resolved.key,
        wrapped: resolved.wrapped.into(),
    })
}
