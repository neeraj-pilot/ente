#![cfg(feature = "museum")]

use ente_core::{
    Session, b64,
    crypto::{Key, SecretKey, blob, secretbox},
    http::{ApiConfig, Auth},
};
use ente_photos::location_tags::{self, Center, LocationTag};
use ente_test_support::{Museum, TestResult, account_fixture};
use serde::Deserialize;
use serde_json::{Value, json};

#[test]
fn location_tags_against_museum() -> TestResult {
    Museum::run(|museum| tokio::runtime::Runtime::new()?.block_on(run(museum.endpoint())))
}

async fn run(endpoint: &str) -> TestResult {
    let owner = session(endpoint).await?;

    assert_eq!(location_tags::fetch_key(&owner).await?, None);
    let empty = location_tags::diff(&owner, None, 0).await?;
    assert!(empty.updated.is_empty() && empty.deleted.is_empty());
    assert_eq!((empty.cursor, empty.has_more), (0, false));

    let key = Key::generate();
    create_key(&owner, &key).await?;
    let wrapped = location_tags::fetch_key(&owner)
        .await?
        .ok_or("missing location tag key")?;
    assert_eq!(wrapped.open(&owner.master_key)?, key);
    let home = create_tag(
        &owner,
        &key,
        &json!({
            "name": "Home",
            "radius": 2.0,
            "aSquare": 0.0003,
            "bSquare": 0.0004,
            "centerPoint": {"latitude": 48.8566, "longitude": 2.3522},
        }),
    )
    .await?;
    let gone = create_tag(&owner, &key, &json!({"name": "Gone"})).await?;
    owner
        .api
        .delete("/user-entity/entity")
        .query(&[("id", gone.as_str())])
        .send()
        .await?
        .error_for_code()
        .await?;

    let page = location_tags::diff(&owner, Some(&wrapped), 0).await?;
    assert_eq!(page.deleted, [gone]);
    assert_eq!(page.updated.len(), 1);
    let remote = &page.updated[0];
    assert_eq!(remote.id, home);
    assert_eq!(
        LocationTag::from_json(&remote.data)?,
        LocationTag {
            name: "Home".into(),
            radius_km: 2.0,
            center: Center {
                latitude: 48.8566,
                longitude: 2.3522,
            },
        }
    );

    let caught_up = location_tags::diff(&owner, Some(&wrapped), page.cursor).await?;
    assert!(caught_up.updated.is_empty() && caught_up.deleted.is_empty());
    assert_eq!(caught_up.cursor, page.cursor);
    Ok(())
}

async fn session(endpoint: &str) -> TestResult<Session> {
    let account = account_fixture::create_account(endpoint, "location-tags").await?;
    Ok(Session::new(
        ApiConfig {
            origin: endpoint.into(),
            client_package: Some("io.ente.photos".into()),
            client_version: None,
            user_agent: Some("ente-photos-location-tags-e2e".into()),
            auth: Some(Auth::User(account.auth_token.clone())),
        },
        account.user_id,
        Key::try_from_slice(&account.master_key)?,
        Key::try_from_slice(&account.recovery_key)?,
        SecretKey::try_from_slice(&account.secret_key)?,
    )?)
}

async fn create_key(session: &Session, key: &Key) -> TestResult {
    let wrapped = secretbox::encrypt(key.as_bytes(), &session.master_key);
    session
        .api
        .post("/user-entity/key")
        .json(&json!({
            "type": "location",
            "encryptedKey": b64::encode(&wrapped.encrypted_data),
            "header": b64::encode(wrapped.nonce.as_bytes()),
        }))
        .send()
        .await?
        .error_for_code()
        .await?;
    Ok(())
}

async fn create_tag(session: &Session, key: &Key, data: &Value) -> TestResult<String> {
    #[derive(Deserialize)]
    struct Created {
        id: String,
    }
    let encrypted = blob::encrypt(data.to_string().as_bytes(), key)?;
    let created: Created = session
        .api
        .post("/user-entity/entity")
        .json(&json!({
            "type": "location",
            "encryptedData": b64::encode(&encrypted.encrypted_data),
            "header": b64::encode(encrypted.decryption_header.as_bytes()),
        }))
        .send()
        .await?
        .error_for_code()
        .await?
        .json()
        .await?;
    Ok(created.id)
}
