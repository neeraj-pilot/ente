use std::{path::Path, time::Duration};

use reqwest::{
    Client, RequestBuilder, Response, StatusCode,
    header::{HeaderValue, ORIGIN},
    redirect::Policy,
};
use serde::{Deserialize, Serialize};
use serde_json::json;
use tokio::{
    fs::File,
    io::{AsyncReadExt, AsyncSeekExt},
};
use url::Url;

use crate::print::PrintError;

const ORDERS: &str = "https://photobook-orders.ente.com";
const EDITOR: &str = "https://photobook.ente.com";
const COVER: &str = "layflat";
const PART_BYTES: u64 = 16 * 1024 * 1024;
const MAX_BYTES: u64 = 2 * 1024 * 1024 * 1024;

pub(crate) struct Checkout {
    origin: String,
    pages: usize,
    title: String,
    destination: Option<(Client, String)>,
    upload: Option<Upload>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Session {
    id: String,
    upload_id: String,
    token: String,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct Part {
    part_number: usize,
    etag: String,
}

struct Upload {
    url: String,
    token: HeaderValue,
    upload_id: String,
    parts: Vec<Part>,
    file: Option<File>,
    bytes: u64,
    sent: u64,
}

fn client() -> Result<Client, PrintError> {
    ente_core::http::client_builder()
        .redirect(Policy::none())
        .connect_timeout(Duration::from_secs(15))
        .timeout(Duration::from_secs(120))
        .build()
        .map_err(|_| PrintError::Network)
}

fn valid_country(country: &str) -> bool {
    country.len() == 2 && country.bytes().all(|b| b.is_ascii_uppercase())
}

pub async fn buyer_country() -> Option<String> {
    fetch_buyer_country(ORDERS).await
}

async fn fetch_buyer_country(origin: &str) -> Option<String> {
    let response = client()
        .ok()?
        .get(format!("{origin}/cdn-cgi/trace"))
        .header("Cache-Control", "no-store")
        .send()
        .await
        .ok()?;
    if !response.status().is_success() {
        return None;
    }
    response
        .text()
        .await
        .ok()?
        .lines()
        .filter_map(|line| line.strip_prefix("loc="))
        .find(|code| valid_country(code))
        .map(str::to_owned)
}

async fn send(request: RequestBuilder, retry: bool) -> Result<Response, PrintError> {
    let request = request.header(ORIGIN, EDITOR);
    for attempt in 1..=3 {
        let result = request
            .try_clone()
            .ok_or(PrintError::Rejected)?
            .send()
            .await;
        let status = match result {
            Ok(response) if response.status().is_success() => return Ok(response),
            Ok(response) => response.status(),
            Err(_) => StatusCode::SERVICE_UNAVAILABLE,
        };
        if status == StatusCode::FORBIDDEN {
            return Err(PrintError::Expired);
        }
        if status == StatusCode::CONFLICT {
            return Err(PrintError::Busy);
        }
        if !status.is_server_error() && status != StatusCode::TOO_MANY_REQUESTS {
            return Err(PrintError::Rejected);
        }
        if !retry || attempt == 3 {
            return Err(PrintError::Network);
        }
        tokio::time::sleep(Duration::from_secs(attempt)).await;
    }
    Err(PrintError::Network)
}

impl Checkout {
    pub(crate) fn new(pages: usize, title: &str) -> Self {
        Self {
            origin: ORDERS.to_owned(),
            pages,
            title: title.to_owned(),
            destination: None,
            upload: None,
        }
    }

    pub(crate) async fn check_delivery(&mut self, country: &str) -> Result<bool, PrintError> {
        if self.upload.is_some() {
            return Err(PrintError::Busy);
        }
        self.destination = None;
        if crate::editor::spine_title(&self.title) != Some(self.title.as_str()) {
            return Err(PrintError::InvalidTitle);
        }
        if !valid_country(country) {
            return Err(PrintError::Rejected);
        }
        let client = client()?;
        let response = client
            .post(format!("{}/checkout", self.origin))
            .header(ORIGIN, EDITOR)
            .json(&json!({
                "cover": COVER, "pages": self.pages, "destination": {"countryCode": country}
            }))
            .send()
            .await
            .map_err(|_| PrintError::Network)?;
        match response.status() {
            StatusCode::NO_CONTENT => {
                self.destination = Some((client, country.to_owned()));
                Ok(true)
            }
            StatusCode::UNPROCESSABLE_ENTITY => Ok(false),
            _ => Err(PrintError::Network),
        }
    }

    async fn start(&self, path: &Path, client: &Client) -> Result<Upload, PrintError> {
        let file = File::open(path).await.map_err(|_| PrintError::Storage)?;
        let bytes = file
            .metadata()
            .await
            .map_err(|_| PrintError::Storage)?
            .len();
        if bytes > MAX_BYTES {
            return Err(PrintError::TooLarge);
        }
        let request = client.post(format!("{}/uploads", self.origin)).json(
            &json!({"cover": COVER, "pages": self.pages, "title": self.title, "bytes": bytes}),
        );
        let session: Session = send(request, false)
            .await?
            .json()
            .await
            .map_err(|_| PrintError::Rejected)?;
        if session.id.len() != 36
            || !session
                .id
                .bytes()
                .all(|b| b.is_ascii_hexdigit() || b == b'-')
            || session.upload_id.is_empty()
            || session.token.is_empty()
        {
            return Err(PrintError::Rejected);
        }
        let mut token = HeaderValue::from_str(&session.token).map_err(|_| PrintError::Rejected)?;
        token.set_sensitive(true);
        Ok(Upload {
            url: format!("{}/uploads/{}", self.origin, session.id),
            token,
            upload_id: session.upload_id,
            parts: Vec::new(),
            file: Some(file),
            bytes,
            sent: 0,
        })
    }

    pub(crate) async fn upload_next(&mut self, path: &Path) -> Result<u8, PrintError> {
        let (client, _) = self.destination.as_ref().ok_or(PrintError::Rejected)?;
        if self.upload.is_none() {
            self.upload = Some(self.start(path, client).await?);
        }
        let upload = self.upload.as_mut().ok_or(PrintError::Rejected)?;
        let result = upload.next(client).await;
        if result.as_ref().is_err_and(|e| *e != PrintError::Network) {
            self.abort().await;
        }
        result
    }

    pub(crate) async fn abort(&mut self) {
        if self.upload.as_ref().is_some_and(|u| u.file.is_some())
            && let Some(upload) = self.upload.take()
            && let Some((client, _)) = &self.destination
        {
            let request = upload
                .authorize(client.delete(&upload.url))
                .timeout(Duration::from_secs(8));
            let _ = send(request, false).await;
        }
    }

    pub(crate) async fn open(&mut self) -> Result<String, PrintError> {
        #[derive(Deserialize)]
        struct Invoice {
            checkout: String,
        }
        let (client, country) = self.destination.as_ref().ok_or(PrintError::Rejected)?;
        let upload = self
            .upload
            .as_ref()
            .filter(|u| u.file.is_none())
            .ok_or(PrintError::Rejected)?;
        let request = client
            .post(format!("{}/checkout", upload.url))
            .header("X-Upload-Token", &upload.token)
            .json(&json!({ "countryCode": country }));
        let response = match send(request, false).await {
            Err(PrintError::Expired) => {
                self.upload = None;
                return Err(PrintError::Expired);
            }
            result => result?,
        };
        let invoice: Invoice = response.json().await.map_err(|_| PrintError::Rejected)?;
        let url = Url::parse(&invoice.checkout).map_err(|_| PrintError::Rejected)?;
        if url.scheme() != "https"
            || !url.has_host()
            || !url.username().is_empty()
            || url.password().is_some()
        {
            return Err(PrintError::Rejected);
        }
        Ok(url.into())
    }
}

impl Upload {
    fn authorize(&self, request: RequestBuilder) -> RequestBuilder {
        request
            .header("X-Upload-Token", &self.token)
            .query(&[("uploadId", &self.upload_id)])
    }

    async fn next(&mut self, client: &Client) -> Result<u8, PrintError> {
        let Some(file) = self.file.as_mut() else {
            return Ok(100);
        };
        if self.sent < self.bytes {
            let n = self.parts.len() + 1;
            let length = PART_BYTES.min(self.bytes - self.sent);
            let mut chunk = vec![0; length as usize];
            file.seek(std::io::SeekFrom::Start(self.sent))
                .await
                .map_err(|_| PrintError::Storage)?;
            file.read_exact(&mut chunk)
                .await
                .map_err(|_| PrintError::Storage)?;
            let request = self
                .authorize(client.put(&self.url))
                .query(&[("part", n)])
                .timeout(Duration::from_secs(600))
                .body(chunk);
            let part: Part = send(request, true)
                .await?
                .json()
                .await
                .map_err(|_| PrintError::Rejected)?;
            if part.part_number != n || part.etag.is_empty() {
                return Err(PrintError::Rejected);
            }
            self.parts.push(part);
            self.sent += length;
            return Ok((100 * self.sent / self.bytes).min(99) as u8);
        }
        #[derive(Deserialize)]
        struct Stored {
            bytes: u64,
        }
        let request = self.authorize(client.post(&self.url)).json(&self.parts);
        let stored: Stored = send(request, true)
            .await?
            .json()
            .await
            .map_err(|_| PrintError::Rejected)?;
        if stored.bytes != self.bytes {
            return Err(PrintError::Rejected);
        }
        self.file = None;
        Ok(100)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use mockito::{Matcher, Server};

    const ID: &str = "4b3d2755-7fec-4d25-83af-4fdc36667b23";

    #[tokio::test]
    async fn buyer_country_uses_only_a_two_letter_trace_location() {
        let mut server = Server::new_async().await;
        let _trace = server
            .mock("GET", "/cdn-cgi/trace")
            .with_body("colo=AMS\nloc=USA\nloc=de\nloc=FR\r\ntls=TLSv1.3\n")
            .create_async()
            .await;
        assert_eq!(
            fetch_buyer_country(&server.url()).await.as_deref(),
            Some("FR")
        );
    }

    #[tokio::test]
    async fn changing_destination_clears_delivery_and_checkout_resumes_after_upload() {
        let mut server = Server::new_async().await;
        let mut order = Checkout::new(24, "旅行");
        order.origin = server.url();
        let check = server
            .mock("POST", "/checkout")
            .match_header("origin", EDITOR)
            .match_header("x-auth-token", Matcher::Missing)
            .match_body(Matcher::Json(
                json!({"cover":"layflat","pages":24,"destination":{"countryCode":"US"}}),
            ))
            .with_status(204)
            .expect(2)
            .create_async()
            .await;
        let _denied = server
            .mock("POST", "/checkout")
            .match_body(Matcher::PartialJson(
                json!({"destination":{"countryCode":"AU"}}),
            ))
            .with_status(422)
            .create_async()
            .await;
        assert!(order.check_delivery("US").await.unwrap());
        assert!(!order.check_delivery("AU").await.unwrap());
        let file = tempfile::NamedTempFile::new().unwrap();
        assert_eq!(
            order.upload_next(file.path()).await,
            Err(PrintError::Rejected)
        );
        assert!(order.check_delivery("US").await.unwrap());

        std::fs::write(file.path(), b"%PDF-").unwrap();
        let create = server
            .mock("POST", "/uploads")
            .match_body(Matcher::Json(
                json!({"pages":24,"title":"旅行","cover":"layflat","bytes":5}),
            ))
            .with_body(json!({"uploadId":"part+id","id":ID,"token":"token"}).to_string())
            .expect(2)
            .create_async()
            .await;
        let url = format!("/uploads/{ID}?uploadId=part%2Bid");
        let offline = server
            .mock("PUT", format!("{url}&part=1").as_str())
            .match_body("%PDF-")
            .with_status(503)
            .expect(3)
            .create_async()
            .await;
        assert_eq!(
            order.upload_next(file.path()).await,
            Err(PrintError::Network)
        );
        offline.assert_async().await;
        offline.remove_async().await;
        let put = server
            .mock("PUT", format!("{url}&part=1").as_str())
            .match_header("x-upload-token", "token")
            .match_header("content-length", "5")
            .match_body("%PDF-")
            .with_body(r#"{"partNumber":1,"etag":"abc"}"#)
            .expect(2)
            .create_async()
            .await;
        let delete = server
            .mock("DELETE", url.as_str())
            .match_header("x-upload-token", "token")
            .with_status(204)
            .create_async()
            .await;
        assert_eq!(order.upload_next(file.path()).await, Ok(99));
        assert_eq!(order.open().await, Err(PrintError::Rejected));
        order.abort().await;

        let finish = server
            .mock("POST", url.as_str())
            .match_header("x-upload-token", "token")
            .match_body(Matcher::Json(json!([{"partNumber":1,"etag":"abc"}])))
            .with_body(r#"{"bytes":5}"#)
            .create_async()
            .await;
        assert_eq!(order.upload_next(file.path()).await, Ok(99));
        assert_eq!(order.upload_next(file.path()).await, Ok(100));
        assert_eq!(order.check_delivery("CA").await, Err(PrintError::Busy));
        let invoice = format!("/uploads/{ID}/checkout");
        let busy = server
            .mock("POST", invoice.as_str())
            .with_status(409)
            .create_async()
            .await;
        assert_eq!(order.open().await, Err(PrintError::Busy));
        busy.remove_async().await;
        let checkout = server
            .mock("POST", invoice.as_str())
            .match_header("x-upload-token", "token")
            .match_body(Matcher::Json(json!({"countryCode":"US"})))
            .with_body(r#"{"checkout":"https://shop.example/pay"}"#)
            .create_async()
            .await;
        assert_eq!(order.open().await.unwrap(), "https://shop.example/pay");
        order.abort().await;
        for mock in [check, create, put, delete, finish, checkout] {
            mock.assert_async().await;
        }
    }
}
