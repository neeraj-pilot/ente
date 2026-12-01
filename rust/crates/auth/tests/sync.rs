#![cfg(test)]
#![cfg(feature = "museum")]

use ente_core::{crypto::Key, http::Auth};
use ente_test_support::{Museum, TestResult, account_fixture::create_account_for_app};

const CLIENT_PACKAGE: &str = "io.ente.auth";

#[test]
fn key_entities_and_diff_pages_round_trip() -> TestResult {
    Museum::run_async(|endpoint| async move {
        let account = create_account_for_app(&endpoint, "auth-sync", CLIENT_PACKAGE).await?;
        let session = account.session_for_app(&endpoint, CLIENT_PACKAGE, "ente-auth-tests")?;

        assert!(ente_auth::fetch_key(&session).await?.is_none());
        let key = ente_auth::get_or_create_key(&session).await?;
        assert_eq!(ente_auth::get_or_create_key(&session).await?, key);
        assert!(ente_auth::fetch_key(&session).await?.is_some());

        let duplicate = ente_auth::wrap_key(&Key::generate(), &session.master_key);
        let Err(ente_auth::Error::Http(error)) = ente_auth::create_key(&session, &duplicate).await
        else {
            panic!("expected an HTTP 409 conflict for a duplicate key");
        };
        assert_eq!(error.status_code(), Some(409));

        let kept_enc = ente_auth::encrypt_entity(b"kept", &key)?;
        let edited_enc = ente_auth::encrypt_entity(b"edit", &key)?;
        let removed_enc = ente_auth::encrypt_entity(b"gone", &key)?;
        let kept =
            ente_auth::create_entity(&session, &kept_enc.encrypted_data, &kept_enc.header).await?;
        let edited =
            ente_auth::create_entity(&session, &edited_enc.encrypted_data, &edited_enc.header)
                .await?;
        let removed =
            ente_auth::create_entity(&session, &removed_enc.encrypted_data, &removed_enc.header)
                .await?;

        let first = ente_auth::diff(&session, 0).await?;
        let ids: Vec<_> = first.entities.iter().map(|entity| entity.id).collect();
        assert_eq!(ids, [kept, edited, removed]);
        assert!(first.entities.iter().all(|entity| entity.created_at > 0));
        assert_eq!(first.next_cursor, first.entities[2].updated_at);
        assert!(!first.has_more);
        assert!(first.server_time.is_some());
        assert_eq!(
            ente_auth::decrypt_entity(
                first.entities[0].encrypted_data.as_deref().unwrap(),
                first.entities[0].header.as_deref().unwrap(),
                &key,
            )?
            .as_slice(),
            b"kept"
        );

        let updated_enc = ente_auth::encrypt_entity(b"new", &key)?;
        ente_auth::update_entity(
            &session,
            edited,
            &updated_enc.encrypted_data,
            &updated_enc.header,
        )
        .await?;
        ente_auth::delete_entity(&session, removed).await?;
        let second = ente_auth::diff(&session, first.next_cursor).await?;
        let [changed, deleted] = &second.entities[..] else {
            panic!("expected the edit and the tombstone");
        };
        assert_eq!(changed.id, edited);
        assert_eq!(
            ente_auth::decrypt_entity(
                changed.encrypted_data.as_deref().unwrap(),
                changed.header.as_deref().unwrap(),
                &key,
            )?
            .as_slice(),
            b"new"
        );
        assert_eq!(deleted.id, removed);
        assert!(deleted.is_deleted && deleted.encrypted_data.is_none());
        assert_eq!(second.next_cursor, deleted.updated_at);

        let empty = ente_auth::diff(&session, second.next_cursor).await?;
        assert!(empty.entities.is_empty());
        assert_eq!(empty.next_cursor, second.next_cursor);

        session.api.set_auth(Some(Auth::User("expired".into())));
        let Err(ente_auth::Error::Http(error)) = ente_auth::diff(&session, 0).await else {
            panic!("expected an HTTP error for an expired token");
        };
        assert_eq!(error.status_code(), Some(401));
        Ok(())
    })
}
