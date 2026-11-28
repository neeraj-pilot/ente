use ente_core::crypto::secretbox;
use mockito::{Matcher, Mock, Server};

use super::files::{collection, page, remote_file_with};
use super::*;

fn tag_key(server: &mut Server, key: &Key) -> Mock {
    let wrapped = secretbox::encrypt(key.as_bytes(), &Key::from_bytes([0; 32]));
    server
        .mock("GET", "/user-entity/key")
        .match_query(Matcher::UrlEncoded("type".into(), "location".into()))
        .with_body(json!({"encryptedKey": b64::encode(&wrapped.encrypted_data), "header": b64::encode(wrapped.nonce.as_bytes())}).to_string())
        .expect(1)
        .create()
}

fn tags(server: &mut Server, rows: &[Value]) -> Mock {
    server
        .mock("GET", "/user-entity/entity/diff")
        .match_query(Matcher::AllOf(vec![
            Matcher::UrlEncoded("type".into(), "location".into()),
            Matcher::UrlEncoded("sinceTime".into(), "0".into()),
            Matcher::UrlEncoded("limit".into(), "500".into()),
        ]))
        .with_body(json!({"diff": rows}).to_string())
        .expect(1)
        .create()
}

fn tag(key: &Key, id: &str, updated_at: i64, data: &Value) -> Value {
    let encrypted = blob::encrypt(data.to_string().as_bytes(), key).unwrap();
    json!({"id": id, "isDeleted": false, "updatedAt": updated_at,
        "encryptedData": b64::encode(&encrypted.encrypted_data),
        "header": b64::encode(encrypted.decryption_header.as_bytes())})
}

fn place(name: &str, latitude: f64, longitude: f64, radius: f64) -> Value {
    json!({"name": name, "radius": radius, "aSquare": 0.0, "bSquare": 0.0,
        "centerPoint": {"latitude": latitude, "longitude": longitude}})
}

#[test]
fn location_tags_count_and_filter_files_and_follow_a_new_key() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let album_key = Key::generate();
    let _albums = server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(json!({"collections": [collection(1, "Album", &album_key)]}).to_string())
        .create();
    let file = |id: i64, location: Value| {
        let mut metadata = json!({"title": format!("{id}.jpg"), "fileType": 0,
            "creationTime": 1_700_000_000_000_000i64});
        metadata
            .as_object_mut()
            .unwrap()
            .extend(location.as_object().unwrap().clone());
        remote_file_with(id, &album_key, b"original", &metadata, &json!({})).0
    };
    let _files = page(
        &mut server,
        1,
        0,
        json!([
            file(1, json!({"latitude": 60.0, "longitude": 2.0})),
            file(2, json!({"latitude": 48.86, "longitude": 2.35})),
            file(3, json!({})),
        ]),
        false,
    )
    .create();
    let key = Key::generate();
    let first_key = tag_key(&mut server, &key);
    let first = tags(
        &mut server,
        &[
            tag(&key, "home", 1, &place("Home", 48.8566, 2.3522, 2.0)),
            tag(&key, "north", 2, &place("North", 60.0, 2.0, 10.0)),
            tag(&key, "sea", 3, &place("Sea", 0.0, -30.0, 1.0)),
            tag(&key, "broken", 4, &json!({"name": "Broken", "radius": 1})),
        ],
    );
    let ids = |selector: &str| {
        home.json(&[
            "--offline",
            "photos",
            "file",
            "list",
            "--location-tag",
            selector,
        ])
        .as_array()
        .unwrap()
        .iter()
        .map(|file| file["id"].as_str().unwrap().to_owned())
        .collect::<Vec<_>>()
    };

    let output = home.run(&["photos", "location-tag", "list", "--json"]);
    let error = failure(&output);
    assert!(error.contains("location tag broken:"), "{error}");
    assert!(error.contains("location tag list is incomplete"), "{error}");
    assert_eq!(
        serde_json::from_slice::<Value>(&output.stdout).unwrap(),
        json!([
            {"id": "home", "name": "Home", "latitude": 48.8566, "longitude": 2.3522,
                "radiusKm": 2.0, "fileCount": 1},
            {"id": "north", "name": "North", "latitude": 60.0, "longitude": 2.0,
                "radiusKm": 10.0, "fileCount": 1},
            {"id": "sea", "name": "Sea", "latitude": 0.0, "longitude": -30.0,
                "radiusKm": 1.0, "fileCount": 0},
        ])
    );
    assert_eq!(ids("Home"), ["2"]);
    assert_eq!(ids("north"), ["1"]);
    assert!(ids("sea").is_empty());
    let offline = |selector: &str| {
        failure(&home.run(&[
            "--offline",
            "photos",
            "file",
            "list",
            "--location-tag",
            selector,
        ]))
    };
    assert!(offline("Nowhere").contains("no location tag matches \"Nowhere\""));
    assert!(offline("Broken").contains("location tag broken:"));
    first_key.assert();
    first_key.remove();
    first.assert();
    first.remove();

    let new_key = Key::generate();
    let second_key = tag_key(&mut server, &new_key);
    let second = tags(
        &mut server,
        &[tag(&new_key, "work", 5, &place("Work", 60.0, 2.0, 1.0))],
    );
    assert_eq!(
        home.json(&["photos", "location-tag", "list"]),
        json!([{"id": "work", "name": "Work", "latitude": 60.0, "longitude": 2.0,
            "radiusKm": 1.0, "fileCount": 1}])
    );
    second_key.assert();
    second.assert();
}
