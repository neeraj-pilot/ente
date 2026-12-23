//! Incremental decryption cache for remote collections and files.
//!
//! Store callers must follow two invariants:
//! 1. Persist both `input_hash` and the decryption outcome (`Readable` vs `Unreadable`)
//!    so callers never mistake a cached unreadable record for readable metadata. Pass
//!    `None` instead of `CachedInput::Unreadable` when retrying previously unreadable rows.
//! 2. Always persist the returned envelope fields (`updation_time`, metadata versions,
//!    `file_decryption_header`, and `thumbnail_decryption_header`) even when `metadata`
//!    is `Metadata::Cached(_)`, because those unencrypted envelope fields are intentionally
//!    excluded from `input_hash`.

use ente_collections::client::EncryptedMetadata;
use ente_core::{
    Session, b64,
    crypto::{Key, hash},
};
use serde_json::{Value, json};

use crate::{
    collections::{self, RemoteCollection},
    files::{self, RemoteFile},
    source::Documents,
};

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Encode(#[from] serde_json::Error),
    #[error(transparent)]
    Hash(#[from] ente_core::crypto::Error),
    #[error(transparent)]
    Open(#[from] files::Error),
}

impl ente_core::http::AsHttpError for Error {
    fn as_http_error(&self) -> Option<&ente_core::http::Error> {
        match self {
            Self::Open(error) => error.as_http_error(),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CachedInput<'a> {
    Readable(&'a str),
    Unreadable(&'a str),
}

impl<'a> CachedInput<'a> {
    fn input_hash(self) -> &'a str {
        match self {
            Self::Readable(hash) | Self::Unreadable(hash) => hash,
        }
    }

    fn outcome(self) -> CachedOutcome {
        match self {
            Self::Readable(_) => CachedOutcome::Readable,
            Self::Unreadable(_) => CachedOutcome::Unreadable,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CachedOutcome {
    Readable,
    Unreadable,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CollectionEnvelope {
    pub updation_time: i64,
    pub magic_metadata_version: Option<i64>,
    pub pub_magic_metadata_version: Option<i64>,
    pub shared_magic_metadata_version: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FileEnvelope<'a> {
    pub updation_time: i64,
    pub file_decryption_header: &'a str,
    pub thumbnail_decryption_header: Option<&'a str>,
    pub magic_metadata_version: Option<i64>,
    pub pub_magic_metadata_version: Option<i64>,
}

pub struct CollectionSync {
    pub metadata: Metadata,
    pub envelope: CollectionEnvelope,
}

pub struct FileSync<'a> {
    pub metadata: Metadata,
    pub envelope: FileEnvelope<'a>,
}

pub enum Metadata {
    Cached(CachedOutcome),
    Opened {
        input_hash: String,
        key: Key,
        documents: Documents,
    },
    Unreadable {
        input_hash: String,
        error: files::Error,
    },
}

pub fn collection(
    session: &Session,
    remote: &RemoteCollection,
    cached: Option<CachedInput<'_>>,
) -> Result<CollectionSync, Error> {
    let parent_key = if remote.owner.id == session.user_id {
        session.master_key.as_bytes().as_slice()
    } else {
        session.secret_key.as_bytes().as_slice()
    };
    let input = json!({
        "encryptedKey": remote.encrypted_key,
        "keyDecryptionNonce": remote.key_decryption_nonce,
        "kekEncryptedKey": remote.kek_encrypted_key,
        "kekKeyDecryptionNonce": remote.kek_key_decryption_nonce,
        "pqEncryptedKey": remote.pq_encrypted_key,
        "pqWrappedEncryptedKey": remote.pq_wrapped_encrypted_key,
        "name": remote.name,
        "encryptedName": remote.encrypted_name,
        "nameDecryptionNonce": remote.name_decryption_nonce,
        "magicMetadata": encrypted(remote.magic_metadata.as_ref()),
        "pubMagicMetadata": encrypted(remote.pub_magic_metadata.as_ref()),
        "sharedMagicMetadata": encrypted(remote.shared_magic_metadata.as_ref()),
    });
    let metadata = decode(input, parent_key, cached, || {
        collections::decrypt(remote, session).map_err(Into::into)
    })?;
    Ok(CollectionSync {
        metadata,
        envelope: CollectionEnvelope {
            updation_time: remote.updation_time,
            magic_metadata_version: remote
                .magic_metadata
                .as_ref()
                .and_then(EncryptedMetadata::version),
            pub_magic_metadata_version: remote
                .pub_magic_metadata
                .as_ref()
                .and_then(EncryptedMetadata::version),
            shared_magic_metadata_version: remote
                .shared_magic_metadata
                .as_ref()
                .and_then(EncryptedMetadata::version),
        },
    })
}

pub fn file<'a>(
    collection_key: &Key,
    remote: &'a RemoteFile,
    cached: Option<CachedInput<'_>>,
) -> Result<FileSync<'a>, Error> {
    let input = json!({
        "encryptedKey": remote.encrypted_key,
        "keyDecryptionNonce": remote.key_decryption_nonce,
        "metadata": {
            "encryptedData": remote.metadata.encrypted_data,
            "decryptionHeader": remote.metadata.decryption_header,
        },
        "magicMetadata": encrypted(remote.magic_metadata.as_ref()),
        "pubMagicMetadata": encrypted(remote.pub_magic_metadata.as_ref()),
    });
    let metadata = decode(input, collection_key.as_bytes(), cached, || {
        files::decrypt(remote, collection_key)
    })?;
    Ok(FileSync {
        metadata,
        envelope: FileEnvelope {
            updation_time: remote.updation_time,
            file_decryption_header: &remote.file.decryption_header,
            thumbnail_decryption_header: remote.thumbnail_decryption_header(),
            magic_metadata_version: remote
                .magic_metadata
                .as_ref()
                .and_then(EncryptedMetadata::version),
            pub_magic_metadata_version: remote
                .pub_magic_metadata
                .as_ref()
                .and_then(EncryptedMetadata::version),
        },
    })
}

fn encrypted(metadata: Option<&EncryptedMetadata>) -> Option<Value> {
    metadata.map(|m| json!({"data": m.data, "header": m.header}))
}

fn decode(
    input: Value,
    parent_key: &[u8],
    cached: Option<CachedInput<'_>>,
    decrypt: impl FnOnce() -> Result<(Key, Documents), files::Error>,
) -> Result<Metadata, Error> {
    let input_hash = b64::encode(&hash::hash(
        &serde_json::to_vec(&input)?,
        Some(32),
        Some(parent_key),
    )?);

    if let Some(cached) = cached
        && cached.input_hash() == input_hash
    {
        return Ok(Metadata::Cached(cached.outcome()));
    }
    match decrypt() {
        Ok((key, documents)) => Ok(Metadata::Opened {
            input_hash,
            key,
            documents,
        }),
        Err(error) if is_record_failure(&error) => Ok(Metadata::Unreadable { input_hash, error }),
        Err(error) => Err(error.into()),
    }
}

fn is_record_failure(error: &files::Error) -> bool {
    use ente_collections::Error as CollectionError;
    use files::Error;
    match error {
        Error::Base64(_)
        | Error::Collections(
            CollectionError::Decode(_)
            | CollectionError::MissingEncryptedKey
            | CollectionError::MissingKeyDecryptionNonce
            | CollectionError::InvalidCollection { .. },
        ) => true,
        Error::Crypto(error) | Error::Collections(CollectionError::Crypto(error)) => {
            decryption_failure(error)
        }
        _ => false,
    }
}

fn decryption_failure(error: &ente_core::crypto::Error) -> bool {
    use ente_core::crypto::Error::*;
    matches!(
        error,
        InvalidKeyLength { .. }
            | InvalidNonceLength { .. }
            | InvalidHeaderLength { .. }
            | CiphertextTooShort { .. }
            | DecryptionFailed
            | StreamPullFailed
            | StreamTruncated
            | StreamTrailingData
            | SealedBoxOpenFailed
    )
}
