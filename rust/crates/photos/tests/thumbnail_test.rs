use std::time::Duration;

use ente_core::{
    Session,
    crypto::{Key, SecretKey, blob},
    http::{ApiConfig, AsHttpError, Auth, CancelToken, ResponseFailureKind},
};
use ente_photos::files::{self, Error};
use ente_test_support::TestResult;
use mockito::{Matcher, Server};
use serde_json::json;

fn test_session(origin: String, cancel: Option<CancelToken>) -> TestResult<Session> {
    let session = Session::new(
        ApiConfig {
            origin,
            client_package: Some("io.ente.photos".into()),
            client_version: Some("1.0.0".into()),
            user_agent: None,
            auth: Some(Auth::User("test-token".into())),
        },
        42,
        Key::generate(),
        Key::generate(),
        SecretKey::generate(),
        None,
    )?;
    Ok(match cancel {
        Some(token) => session.with_cancel(token),
        None => session,
    })
}

#[tokio::test]
async fn download_thumbnail_fetches_and_decrypts_v3_object() -> TestResult {
    let mut server = Server::new_async().await;
    let key = Key::generate();
    let plaintext = b"\xff\xd8\xff\xe0fake-jpeg-thumbnail-bytes";
    let encrypted = blob::encrypt(plaintext, &key)?;

    let url_mock = server
        .mock("GET", "/files/thumbnail/v3/12345")
        .match_header("x-auth-token", "test-token")
        .with_status(200)
        .with_header("content-type", "application/json")
        .with_body(json!({"url": format!("{}/thumb-obj", server.url())}).to_string())
        .expect(1)
        .create_async()
        .await;
    let object_mock = server
        .mock("GET", "/thumb-obj")
        .match_header("x-auth-token", Matcher::Missing)
        .match_header("x-client-package", Matcher::Missing)
        .with_status(200)
        .with_header("content-type", "application/octet-stream")
        .with_body(&encrypted.encrypted_data)
        .expect(1)
        .create_async()
        .await;

    let session = test_session(server.url(), None)?;
    let decrypted =
        files::download_thumbnail(&session, 12345, &key, &encrypted.decryption_header).await?;

    assert_eq!(decrypted, plaintext);
    url_mock.assert_async().await;
    object_mock.assert_async().await;
    Ok(())
}

#[tokio::test]
async fn download_thumbnail_maps_v3_404_and_400_not_found_without_leaking_file_id() -> TestResult {
    let mut server = Server::new_async().await;
    let key = Key::generate();
    let encrypted = blob::encrypt(b"thumb", &key)?;
    let session = test_session(server.url(), None)?;

    let unavailable = server
        .mock("GET", "/files/thumbnail/v3/777888")
        .with_status(404)
        .expect(1)
        .create_async()
        .await;
    let err = files::download_thumbnail(&session, 777888, &key, &encrypted.decryption_header)
        .await
        .unwrap_err();
    assert!(matches!(err, Error::ThumbnailApiUnavailable));
    assert!(!err.to_string().contains("777888"));
    unavailable.assert_async().await;

    let not_found = server
        .mock("GET", "/files/thumbnail/v3/999000")
        .with_status(400)
        .with_header("content-type", "application/json")
        .with_body(r#"{"code":"NOT_FOUND","message":"requested object was not found"}"#)
        .expect(1)
        .create_async()
        .await;
    let err = files::download_thumbnail(&session, 999000, &key, &encrypted.decryption_header)
        .await
        .unwrap_err();
    assert!(matches!(err, Error::ThumbnailNotFound));
    assert!(!err.to_string().contains("999000"));
    not_found.assert_async().await;
    Ok(())
}

#[tokio::test]
async fn download_thumbnail_classifies_cloudflare_403_html_200_and_malformed_json() -> TestResult {
    let mut server = Server::new_async().await;
    let key = Key::generate();
    let encrypted = blob::encrypt(b"thumb", &key)?;
    let session = test_session(server.url(), None)?;

    // 1. Cloudflare 403 challenge carrying local-only CF-Ray and Retry-After without raw file ID.
    let cf_403 = server
        .mock("GET", "/files/thumbnail/v3/555123")
        .with_status(403)
        .with_header("content-type", "text/html; charset=UTF-8")
        .with_header("cf-ray", "abc123-SIN")
        .with_header("cf-mitigated", "challenge")
        .with_header("retry-after", "60")
        .with_body("<!DOCTYPE html><html><title>Just a moment</title></html>")
        .expect(1)
        .create_async()
        .await;
    let err = files::download_thumbnail(&session, 555123, &key, &encrypted.decryption_header)
        .await
        .unwrap_err();
    let unexpected = err.as_http_error().unwrap().unexpected_response().unwrap();
    assert_eq!(unexpected.status, 403);
    assert_eq!(unexpected.kind, ResponseFailureKind::Challenge);
    assert_eq!(unexpected.path, "/files/thumbnail/v3/:id");
    assert_eq!(unexpected.cf_ray.as_deref(), Some("abc123-SIN"));
    assert_eq!(unexpected.retry_after, Some(Duration::from_secs(60)));
    assert!(!err.to_string().contains("555123"));
    assert!(!err.to_string().contains("abc123-SIN"));
    cf_403.assert_async().await;

    // 2. Presigned storage URL returning 200 HTML captive portal instead of ciphertext.
    let signed = server
        .mock("GET", "/files/thumbnail/v3/555124")
        .with_status(200)
        .with_header("content-type", "application/json")
        .with_body(json!({"url": format!("{}/portal/555124", server.url())}).to_string())
        .expect(1)
        .create_async()
        .await;
    let portal = server
        .mock("GET", "/portal/555124")
        .with_status(200)
        .with_header("content-type", "text/html")
        .with_body("<html>Wi-Fi login</html>")
        .expect(1)
        .create_async()
        .await;
    let err = files::download_thumbnail(&session, 555124, &key, &encrypted.decryption_header)
        .await
        .unwrap_err();
    let unexpected = err.as_http_error().unwrap().unexpected_response().unwrap();
    assert_eq!(unexpected.status, 200);
    assert_eq!(unexpected.kind, ResponseFailureKind::UnexpectedContentType);
    assert_eq!(unexpected.path, "/portal/:id");
    assert!(!err.to_string().contains("555124"));
    signed.assert_async().await;
    portal.assert_async().await;

    // 3. Malformed JSON top-level shape (array instead of object).
    let bad_shape = server
        .mock("GET", "/files/thumbnail/v3/555125")
        .with_status(200)
        .with_header("content-type", "application/json")
        .with_body("[]")
        .expect(1)
        .create_async()
        .await;
    let err = files::download_thumbnail(&session, 555125, &key, &encrypted.decryption_header)
        .await
        .unwrap_err();
    let unexpected = err.as_http_error().unwrap().unexpected_response().unwrap();
    assert_eq!(unexpected.kind, ResponseFailureKind::MalformedJson);
    assert_eq!(unexpected.path, "/files/thumbnail/v3/:id");
    bad_shape.assert_async().await;
    Ok(())
}

#[tokio::test]
async fn download_thumbnail_honors_session_cancel_token() -> TestResult {
    let server = Server::new_async().await;
    let key = Key::generate();
    let encrypted = blob::encrypt(b"thumb", &key)?;
    let cancel = CancelToken::new();
    cancel.cancel();
    let session = test_session(server.url(), Some(cancel))?;

    let err = files::download_thumbnail(&session, 1, &key, &encrypted.decryption_header)
        .await
        .unwrap_err();
    assert!(
        err.as_http_error()
            .is_some_and(ente_core::http::Error::is_cancelled)
    );
    Ok(())
}
