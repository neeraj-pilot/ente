use ente_collections::{client::EncryptedMetadata, lock_collection_key};
use ente_core::{
    Session, b64,
    crypto::{Key, SecretKey, blob, secretbox},
    http::ApiConfig,
};
use ente_photos::{
    collections::RemoteCollection,
    files::RemoteFile,
    sync::{self, CachedInput, CachedOutcome, Metadata},
};
use ente_test_support::TestResult;
use serde_json::json;

#[test]
fn collection_reuse_ignores_timestamps_but_surfaces_updated_envelope_and_tracks_metadata()
-> TestResult {
    let session = Session::new(
        ApiConfig::new("http://localhost".into()),
        1,
        Key::generate(),
        Key::generate(),
        SecretKey::generate(),
        None,
    )?;
    let key = Key::generate();
    let locked = lock_collection_key(&session, &key)?;
    let mut remote: RemoteCollection = serde_json::from_value(json!({
        "id": 2, "owner": {"id": session.user_id}, "type": "album", "name": "Trip",
        "updationTime": 3,
        "kekEncryptedKey": locked.kek_encrypted_key,
        "kekKeyDecryptionNonce": locked.kek_key_decryption_nonce,
    }))?;
    let encrypt = |data: &[u8], version: i64| -> TestResult<EncryptedMetadata> {
        let encrypted = blob::encrypt(data, &key)?;
        Ok(EncryptedMetadata {
            data: b64::encode(&encrypted.encrypted_data),
            header: b64::encode(encrypted.decryption_header.as_bytes()),
            extra: serde_json::Map::from_iter([("version".into(), json!(version))]),
        })
    };
    remote.pub_magic_metadata = Some(encrypt(br#"{"caption":"Before"}"#, 1)?);
    let synced = sync::collection(&session, &remote, None)?;
    let Metadata::Opened { input_hash, .. } = synced.metadata else {
        panic!("expected decrypted album metadata");
    };
    assert_eq!(synced.envelope.updation_time, 3);
    assert_eq!(synced.envelope.pub_magic_metadata_version, Some(1));

    // Unencrypted envelope updates (updationTime / metadata version) reuse decryption
    // while surfacing the fresh envelope fields for persistence.
    remote.updation_time += 10;
    remote
        .pub_magic_metadata
        .as_mut()
        .unwrap()
        .extra
        .insert("version".into(), json!(2));
    let cached = sync::collection(&session, &remote, Some(CachedInput::Readable(&input_hash)))?;
    assert!(matches!(
        cached.metadata,
        Metadata::Cached(CachedOutcome::Readable)
    ));
    assert_eq!(cached.envelope.updation_time, 13);
    assert_eq!(cached.envelope.pub_magic_metadata_version, Some(2));

    let updated = br#"{"caption":"After"}"#;
    remote.pub_magic_metadata = Some(encrypt(updated, 3)?);
    let Metadata::Opened { documents, .. } =
        sync::collection(&session, &remote, Some(CachedInput::Readable(&input_hash)))?.metadata
    else {
        panic!("expected updated album metadata");
    };
    assert_eq!(documents.public.as_deref(), Some(updated.as_slice()));
    Ok(())
}

#[test]
fn file_sync_enforces_readable_unreadable_outcome_and_updates_envelope_on_cache_hit() -> TestResult
{
    let collection_key = Key::generate();
    let file_key = Key::generate();
    let wrapped = secretbox::encrypt(file_key.as_bytes(), &collection_key);
    let original = br#"{"title":"a.jpg","hash":"original"}"#;
    let metadata = blob::encrypt(original, &file_key)?;
    let mut remote: RemoteFile = serde_json::from_value(json!({
        "id": 1, "ownerID": 2, "collectionID": 3, "updationTime": 4, "isDeleted": false,
        "encryptedKey": b64::encode(&wrapped.encrypted_data),
        "keyDecryptionNonce": b64::encode(wrapped.nonce.as_bytes()),
        "file": {"decryptionHeader": "file-hdr-1"},
        "thumbnail": {"decryptionHeader": "thumb-hdr-1"},
        "metadata": {
            "encryptedData": b64::encode(&metadata.encrypted_data),
            "decryptionHeader": b64::encode(metadata.decryption_header.as_bytes())
        }
    }))?;

    let synced = sync::file(&collection_key, &remote, None)?;
    let Metadata::Opened {
        input_hash,
        key,
        documents,
    } = synced.metadata
    else {
        panic!("expected decrypted metadata");
    };
    assert_eq!(key.as_bytes(), file_key.as_bytes());
    assert_eq!(documents.original, original);
    assert_eq!(synced.envelope.updation_time, 4);
    assert_eq!(synced.envelope.file_decryption_header, "file-hdr-1");
    assert_eq!(
        synced.envelope.thumbnail_decryption_header,
        Some("thumb-hdr-1")
    );

    // Changing unencrypted envelope fields returns Cached(Readable) AND surfaces all updated
    // headers/timestamps/versions so the store persists them without re-decrypting.
    remote.updation_time = 99;
    remote.file.decryption_header = "file-hdr-2".into();
    remote.extra.insert(
        "thumbnail".into(),
        json!({"decryptionHeader": "thumb-hdr-2"}),
    );
    let cached = sync::file(
        &collection_key,
        &remote,
        Some(CachedInput::Readable(&input_hash)),
    )?;
    assert!(matches!(
        cached.metadata,
        Metadata::Cached(CachedOutcome::Readable)
    ));
    assert_eq!(cached.envelope.updation_time, 99);
    assert_eq!(cached.envelope.file_decryption_header, "file-hdr-2");
    assert_eq!(
        cached.envelope.thumbnail_decryption_header,
        Some("thumb-hdr-2")
    );

    // Different collection key produces a different input_hash and fails to decrypt.
    let wrong_key = Key::generate();
    let Metadata::Unreadable {
        input_hash: bad_hash,
        ..
    } = sync::file(
        &wrong_key,
        &remote,
        Some(CachedInput::Readable(&input_hash)),
    )?
    .metadata
    else {
        panic!("expected unreadable metadata");
    };

    // Passing CachedInput::Unreadable preserves the Unreadable outcome explicitly instead of
    // masquerading as a readable cache hit.
    let cached_bad = sync::file(
        &wrong_key,
        &remote,
        Some(CachedInput::Unreadable(&bad_hash)),
    )?;
    assert!(matches!(
        cached_bad.metadata,
        Metadata::Cached(CachedOutcome::Unreadable)
    ));
    assert_eq!(cached_bad.envelope.updation_time, 99);

    // Corrupting encrypted metadata invalidates the cached input_hash.
    remote.metadata.encrypted_data = Some("!".into());
    assert!(matches!(
        sync::file(
            &collection_key,
            &remote,
            Some(CachedInput::Readable(&input_hash))
        )?
        .metadata,
        Metadata::Unreadable { .. }
    ));
    Ok(())
}
