use std::future::Future;
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, PoisonError, RwLock, Weak};
use std::task::{Context, Poll, Waker};
use std::time::Duration;

#[cfg(target_arch = "wasm32")]
use gloo_timers::future::sleep;
#[cfg(not(target_arch = "wasm32"))]
use tokio::time::sleep;

use reqwest::Method;
use reqwest::header::{HeaderName, HeaderValue};
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use thiserror::Error;
use zeroize::ZeroizeOnDrop;

use crate::urls::api_url;

const CLIENT_PACKAGE: HeaderName = HeaderName::from_static("x-client-package");
const CLIENT_VERSION: HeaderName = HeaderName::from_static("x-client-version");
const AUTH_TOKEN: HeaderName = HeaderName::from_static("x-auth-token");
const ACCESS_TOKEN: HeaderName = HeaderName::from_static("x-auth-access-token");
const ACCESS_TOKEN_JWT: HeaderName = HeaderName::from_static("x-auth-access-token-jwt");
const LINK_DEVICE_TOKEN: HeaderName = HeaderName::from_static("x-auth-link-device-token");
const CAST_ACCESS_TOKEN: HeaderName = HeaderName::from_static("x-cast-access-token");
const SPACE_SESSION_TOKEN: HeaderName = HeaderName::from_static("x-space-session-token");

#[derive(Error, Debug)]
pub enum Error {
    #[error(transparent)]
    Network(NetworkError),

    #[error("HTTP {status} at {path}")]
    Http { status: u16, path: String },

    #[error("HTTP {status} {code} at {path}")]
    Api {
        status: u16,
        path: String,
        code: String,
        message: Option<String>,
    },

    #[error(transparent)]
    Parse(ParseError),

    #[error("{0}")]
    UnexpectedResponse(Box<UnexpectedResponse>),

    #[error("Request cancelled")]
    Cancelled,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ResponseFailureKind {
    Challenge,
    UnexpectedContentType,
    MalformedJson,
}

impl std::fmt::Display for ResponseFailureKind {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Challenge => f.write_str("challenge"),
            Self::UnexpectedContentType => f.write_str("unexpected content type"),
            Self::MalformedJson => f.write_str("malformed JSON"),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UnexpectedResponse {
    pub status: u16,
    pub path: String,
    pub kind: ResponseFailureKind,
    pub content_type: Option<String>,
    pub cf_ray: Option<String>,
    pub retry_after: Option<Duration>,
}

impl UnexpectedResponse {
    pub fn is_recoverable(&self) -> bool {
        true
    }
}

impl std::fmt::Display for UnexpectedResponse {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "HTTP {} ({}) at {}", self.status, self.kind, self.path)
    }
}

const MAX_HEADER_VALUE_LEN: usize = 128;
const MAX_CF_RAY_LEN: usize = 64;
const MAX_RETRY_AFTER_SECS: u64 = 3600;

fn redact_path_ids(path: &str) -> String {
    let mut out = String::with_capacity(path.len());
    for (idx, segment) in path.split('/').enumerate() {
        if idx > 0 {
            out.push('/');
        }
        if !segment.is_empty() && segment.bytes().all(|b| b.is_ascii_digit()) {
            out.push_str(":id");
        } else {
            out.push_str(segment);
        }
    }
    out
}

fn header_ascii(
    headers: &reqwest::header::HeaderMap,
    name: &str,
    max_len: usize,
) -> Option<String> {
    let value = headers.get(name)?.to_str().ok()?.trim();
    if value.is_empty() || value.len() > max_len || !value.is_ascii() {
        return None;
    }
    Some(value.to_owned())
}

fn response_content_type(headers: &reqwest::header::HeaderMap) -> Option<String> {
    let raw = headers.get(reqwest::header::CONTENT_TYPE)?.to_str().ok()?;
    let media = raw.split(';').next()?.trim();
    if media.is_empty() || media.len() > MAX_HEADER_VALUE_LEN || !media.is_ascii() {
        return None;
    }
    Some(media.to_ascii_lowercase())
}

fn response_cf_ray(headers: &reqwest::header::HeaderMap) -> Option<String> {
    header_ascii(headers, "cf-ray", MAX_CF_RAY_LEN)
}

fn response_retry_after(headers: &reqwest::header::HeaderMap) -> Option<Duration> {
    let value = headers
        .get(reqwest::header::RETRY_AFTER)?
        .to_str()
        .ok()?
        .trim();
    let secs: u64 = value.parse().ok()?;
    Some(Duration::from_secs(secs.min(MAX_RETRY_AFTER_SECS)))
}

fn has_cf_mitigated(headers: &reqwest::header::HeaderMap) -> bool {
    headers
        .get("cf-mitigated")
        .and_then(|v| v.to_str().ok())
        .is_some_and(|v| !v.trim().is_empty())
}

fn is_cloudflare_edge(headers: &reqwest::header::HeaderMap) -> bool {
    has_cf_mitigated(headers)
        || response_cf_ray(headers).is_some()
        || headers
            .get(reqwest::header::SERVER)
            .and_then(|v| v.to_str().ok())
            .is_some_and(|v| v.trim().eq_ignore_ascii_case("cloudflare"))
}

fn is_html_content_type(content_type: Option<&str>) -> bool {
    matches!(content_type, Some("text/html" | "application/xhtml+xml"))
}

fn is_json_content_type(content_type: Option<&str>) -> bool {
    match content_type {
        Some(ct) => ct == "application/json" || ct.ends_with("+json"),
        None => false,
    }
}

fn looks_like_html(body: &[u8]) -> bool {
    let trimmed = body.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(body);
    let trimmed = trimmed.trim_ascii_start();
    let prefix = &trimmed[..trimmed.len().min(32)];
    let Ok(text) = std::str::from_utf8(prefix) else {
        return false;
    };
    let lower = text.to_ascii_lowercase();
    lower.starts_with("<!doctype html")
        || lower.starts_with("<html")
        || lower.starts_with("<head")
        || lower.starts_with("<body")
}

fn unexpected_response(
    status: u16,
    path: &str,
    headers: &reqwest::header::HeaderMap,
    kind: ResponseFailureKind,
) -> Error {
    Error::UnexpectedResponse(Box::new(UnexpectedResponse {
        status,
        path: redact_path_ids(path),
        kind,
        content_type: response_content_type(headers),
        cf_ray: response_cf_ray(headers),
        retry_after: response_retry_after(headers),
    }))
}

pub trait AsHttpError {
    fn as_http_error(&self) -> Option<&Error>;
}

impl AsHttpError for Error {
    fn as_http_error(&self) -> Option<&Error> {
        Some(self)
    }
}

#[derive(Clone, Default, Debug)]
pub struct CancelToken(Arc<CancelState>);

#[derive(Default, Debug)]
struct CancelState {
    cancelled: AtomicBool,
    inner: Mutex<CancelInner>,
}

#[derive(Default, Debug)]
struct CancelInner {
    next_id: usize,
    wakers: Vec<(usize, Waker)>,
    children: Vec<Weak<CancelState>>,
}

impl CancelToken {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn is_cancelled(&self) -> bool {
        self.0.cancelled.load(Ordering::Acquire)
    }

    pub fn child(&self) -> Self {
        let child = Self::new();
        self.attach_child(&child);
        child
    }

    pub fn combine(first: &Self, second: &Self) -> Self {
        let child = Self::new();
        first.attach_child(&child);
        second.attach_child(&child);
        child
    }

    fn attach_child(&self, child: &Self) {
        let already_cancelled = {
            let mut inner = self.0.inner.lock().unwrap_or_else(PoisonError::into_inner);
            if self.is_cancelled() {
                true
            } else {
                inner.children.retain(|weak| weak.strong_count() > 0);
                inner.children.push(Arc::downgrade(&child.0));
                false
            }
        };
        if already_cancelled {
            child.cancel();
        }
    }

    pub fn cancel(&self) {
        if self.0.cancelled.swap(true, Ordering::AcqRel) {
            return;
        }
        let (wakers, children) = {
            let mut inner = self.0.inner.lock().unwrap_or_else(PoisonError::into_inner);
            (
                std::mem::take(&mut inner.wakers),
                std::mem::take(&mut inner.children),
            )
        };
        for (_, waker) in wakers {
            waker.wake();
        }
        for child in children {
            if let Some(state) = child.upgrade() {
                Self(state).cancel();
            }
        }
    }

    pub fn cancelled(&self) -> Cancelled {
        Cancelled {
            state: Arc::clone(&self.0),
            waiter_id: None,
        }
    }
}

pub struct Cancelled {
    state: Arc<CancelState>,
    waiter_id: Option<usize>,
}

impl Future for Cancelled {
    type Output = ();

    fn poll(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<()> {
        if self.state.cancelled.load(Ordering::Acquire) {
            self.waiter_id = None;
            return Poll::Ready(());
        }
        let mut inner = self
            .state
            .inner
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        if self.state.cancelled.load(Ordering::Acquire) {
            drop(inner);
            self.waiter_id = None;
            return Poll::Ready(());
        }
        let waker = cx.waker().clone();
        if let Some(id) = self.waiter_id
            && let Some((_, existing)) = inner.wakers.iter_mut().find(|(slot, _)| *slot == id)
        {
            *existing = waker;
            return Poll::Pending;
        }
        let id = inner.next_id;
        inner.next_id = inner.next_id.wrapping_add(1);
        inner.wakers.push((id, waker));
        drop(inner);
        self.waiter_id = Some(id);
        Poll::Pending
    }
}

impl Drop for Cancelled {
    fn drop(&mut self) {
        if let Some(id) = self.waiter_id.take() {
            let mut inner = self
                .state
                .inner
                .lock()
                .unwrap_or_else(PoisonError::into_inner);
            inner.wakers.retain(|(slot, _)| *slot != id);
        }
    }
}

async fn race_cancel<T, Fut: Future<Output = T>>(
    cancel: Option<&CancelToken>,
    future: Fut,
) -> Option<T> {
    let Some(cancel) = cancel else {
        return Some(future.await);
    };
    if cancel.is_cancelled() {
        return None;
    }
    let mut future = std::pin::pin!(future);
    let mut cancelled = std::pin::pin!(cancel.cancelled());
    std::future::poll_fn(|cx| {
        if cancelled.as_mut().poll(cx).is_ready() {
            return Poll::Ready(None);
        }
        if let Poll::Ready(value) = future.as_mut().poll(cx) {
            return Poll::Ready(Some(value));
        }
        Poll::Pending
    })
    .await
}

#[derive(Error, Debug)]
#[error(transparent)]
pub struct NetworkError(reqwest::Error);

#[derive(Error, Debug)]
#[error(transparent)]
pub struct ParseError(serde_json::Error);

impl Error {
    pub fn is_connect(&self) -> bool {
        #[cfg(not(target_arch = "wasm32"))]
        {
            matches!(self, Error::Network(e) if e.0.is_connect())
        }
        #[cfg(target_arch = "wasm32")]
        {
            false
        }
    }

    pub fn is_timeout(&self) -> bool {
        matches!(self, Error::Network(e) if e.0.is_timeout())
    }

    pub fn status_code(&self) -> Option<u16> {
        match self {
            Error::Http { status, .. } | Error::Api { status, .. } => Some(*status),
            Error::UnexpectedResponse(response) => Some(response.status),
            _ => None,
        }
    }

    pub fn unexpected_response(&self) -> Option<&UnexpectedResponse> {
        match self {
            Error::UnexpectedResponse(response) => Some(response),
            _ => None,
        }
    }

    pub fn is_cancelled(&self) -> bool {
        matches!(self, Error::Cancelled)
    }

    pub fn is_auth_token_invalid(&self) -> bool {
        matches!(
            self,
            Error::Api {
                status: 401,
                code,
                ..
            } if code == "AUTH_TOKEN_INVALID"
        )
    }

    pub fn is_retryable(&self) -> bool {
        match self {
            // reqwest also reports interrupted bodies as decoding errors.
            Error::Network(e) => e.0.is_request() || e.0.is_body() || e.0.is_decode(),
            Error::Http { status, .. } | Error::Api { status, .. } => {
                *status == 429 || *status >= 500
            }
            Error::UnexpectedResponse(response) => response.status == 429 || response.status >= 500,
            Error::Parse(_) | Error::Cancelled => false,
        }
    }
}

impl From<reqwest::Error> for Error {
    fn from(mut e: reqwest::Error) -> Self {
        if let Some(url) = e.url_mut() {
            url.set_query(None);
        }
        Error::Network(NetworkError(e))
    }
}

#[cfg(any(target_os = "android", target_os = "linux"))]
pub fn client_builder() -> reqwest::ClientBuilder {
    let mut roots =
        rustls::RootCertStore::from_iter(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
    roots.add_parsable_certificates(rustls_native_certs::load_native_certs().certs);
    let mut tls = rustls::ClientConfig::builder()
        .with_root_certificates(roots)
        .with_no_client_auth();
    tls.alpn_protocols = vec![b"h2".to_vec(), b"http/1.1".to_vec()];
    reqwest::Client::builder().tls_backend_preconfigured(tls)
}

#[cfg(not(any(target_os = "android", target_os = "linux")))]
pub fn client_builder() -> reqwest::ClientBuilder {
    reqwest::Client::builder()
}

#[derive(Clone)]
pub struct Http {
    client: reqwest::Client,
    api_client: reqwest::Client,
    cancel: Option<CancelToken>,
}

impl Http {
    pub fn new() -> Result<Self, Error> {
        let builder = || {
            let builder = client_builder();
            #[cfg(not(target_arch = "wasm32"))]
            let builder = builder
                .connect_timeout(Duration::from_secs(15))
                .read_timeout(Duration::from_secs(30));
            builder
        };
        let client = builder().build()?;
        #[cfg(not(target_arch = "wasm32"))]
        let api_client = builder()
            .redirect(reqwest::redirect::Policy::none())
            .build()?;
        #[cfg(target_arch = "wasm32")]
        let api_client = client.clone();

        Ok(Http {
            client,
            api_client,
            cancel: None,
        })
    }

    pub fn with_cancel(mut self, cancel: CancelToken) -> Self {
        self.cancel = Some(cancel);
        self
    }

    pub fn cancel_token(&self) -> Option<&CancelToken> {
        self.cancel.as_ref()
    }

    pub fn get(&self, url: &str) -> RequestBuilder {
        self.request(Method::GET, url)
    }

    pub fn post(&self, url: &str) -> RequestBuilder {
        self.request(Method::POST, url)
    }

    pub fn put(&self, url: &str) -> RequestBuilder {
        self.request(Method::PUT, url)
    }

    pub fn delete(&self, url: &str) -> RequestBuilder {
        self.request(Method::DELETE, url)
    }

    pub fn head(&self, url: &str) -> RequestBuilder {
        self.request(Method::HEAD, url)
    }

    fn request(&self, method: Method, url: &str) -> RequestBuilder {
        RequestBuilder {
            inner: self.client.request(method, url),
            cancel: self.cancel.clone(),
        }
    }
}

#[derive(ZeroizeOnDrop)]
pub enum Auth {
    User(String),
    PublicAlbum {
        access_token: String,
        jwt: Option<String>,
        link_device: Option<String>,
    },
    Cast(String),
    SpaceSession(String),
}

impl Auth {
    fn apply(&self, builder: reqwest::RequestBuilder) -> reqwest::RequestBuilder {
        match self {
            Auth::User(token) => sensitive_header(builder, AUTH_TOKEN, token),
            Auth::PublicAlbum {
                access_token,
                jwt,
                link_device,
            } => {
                let mut builder = sensitive_header(builder, ACCESS_TOKEN, access_token);
                if let Some(jwt) = jwt {
                    builder = sensitive_header(builder, ACCESS_TOKEN_JWT, jwt);
                }
                if let Some(link_device) = link_device {
                    builder = sensitive_header(builder, LINK_DEVICE_TOKEN, link_device);
                }
                builder
            }
            Auth::Cast(token) => sensitive_header(builder, CAST_ACCESS_TOKEN, token),
            Auth::SpaceSession(token) => sensitive_header(builder, SPACE_SESSION_TOKEN, token),
        }
    }
}

fn sensitive_header(
    builder: reqwest::RequestBuilder,
    name: HeaderName,
    value: &str,
) -> reqwest::RequestBuilder {
    match HeaderValue::from_str(value) {
        Ok(mut value) => {
            value.set_sensitive(true);
            builder.header(name, value)
        }
        // reqwest hits the same parse failure, and reports it at send time.
        Err(_) => builder.header(name, value),
    }
}

pub struct ApiConfig {
    pub origin: String,
    pub client_package: Option<String>,
    pub client_version: Option<String>,
    pub user_agent: Option<String>,
    pub auth: Option<Auth>,
}

impl ApiConfig {
    pub fn new(origin: String) -> Self {
        Self {
            origin,
            client_package: None,
            client_version: None,
            user_agent: None,
            auth: None,
        }
    }
}

pub struct Api {
    http: Http,
    origin: String,
    client_package: Option<String>,
    client_version: Option<String>,
    #[cfg(not(target_arch = "wasm32"))]
    user_agent: Option<String>,
    auth: RwLock<Option<Auth>>,
}

impl Api {
    pub fn new(http: Http, config: ApiConfig) -> Self {
        Self {
            http,
            origin: config.origin,
            client_package: config.client_package,
            client_version: config.client_version,
            #[cfg(not(target_arch = "wasm32"))]
            user_agent: config.user_agent,
            auth: RwLock::new(config.auth),
        }
    }

    pub fn http(&self) -> &Http {
        &self.http
    }

    pub fn with_cancel(mut self, cancel: CancelToken) -> Self {
        self.http = self.http.with_cancel(cancel);
        self
    }

    pub fn cancel_token(&self) -> Option<&CancelToken> {
        self.http.cancel_token()
    }

    pub async fn retry<T, F, Fut>(&self, operation: F) -> Result<T, Error>
    where
        F: FnMut() -> Fut,
        Fut: Future<Output = Result<T, Error>>,
    {
        retry_cancellable(self.cancel_token(), RetryProfile::Interactive, operation).await
    }

    pub async fn retry_with_profile<T, F, Fut>(
        &self,
        profile: RetryProfile,
        operation: F,
    ) -> Result<T, Error>
    where
        F: FnMut() -> Fut,
        Fut: Future<Output = Result<T, Error>>,
    {
        retry_cancellable(self.cancel_token(), profile, operation).await
    }

    pub async fn retry_if<T, E, F, Fut>(
        &self,
        profile: RetryProfile,
        operation: F,
        should_retry: impl Fn(&E) -> bool,
        on_cancelled: impl Fn() -> E,
    ) -> Result<T, E>
    where
        E: std::fmt::Display,
        F: FnMut() -> Fut,
        Fut: Future<Output = Result<T, E>>,
    {
        retry_if_cancellable(
            self.cancel_token(),
            profile,
            operation,
            should_retry,
            on_cancelled,
        )
        .await
    }

    pub fn set_auth(&self, auth: Option<Auth>) {
        *self.auth.write().unwrap_or_else(PoisonError::into_inner) = auth;
    }

    pub fn get(&self, path: &str) -> RequestBuilder {
        self.request(Method::GET, path)
    }

    pub fn post(&self, path: &str) -> RequestBuilder {
        self.request(Method::POST, path)
    }

    pub fn put(&self, path: &str) -> RequestBuilder {
        self.request(Method::PUT, path)
    }

    pub fn delete(&self, path: &str) -> RequestBuilder {
        self.request(Method::DELETE, path)
    }

    pub fn head(&self, path: &str) -> RequestBuilder {
        self.request(Method::HEAD, path)
    }

    pub async fn ping(&self) -> Result<PingResponse, Error> {
        self.get("/ping")
            .send()
            .await?
            .error_for_status()?
            .json()
            .await
    }

    fn request(&self, method: Method, path: &str) -> RequestBuilder {
        let mut builder = self
            .http
            .api_client
            .request(method, api_url(&self.origin, path));
        if let Some(client_package) = &self.client_package {
            builder = builder.header(CLIENT_PACKAGE, client_package);
        }
        if let Some(version) = &self.client_version {
            builder = builder.header(CLIENT_VERSION, version);
        }
        #[cfg(not(target_arch = "wasm32"))]
        if let Some(user_agent) = &self.user_agent {
            builder = builder.header(reqwest::header::USER_AGENT, user_agent);
        }
        if let Some(auth) = &*self.auth.read().unwrap_or_else(PoisonError::into_inner) {
            builder = auth.apply(builder);
        }
        RequestBuilder {
            inner: builder,
            cancel: self.http.cancel.clone(),
        }
    }
}

#[must_use = "a request is only sent when you call send()"]
pub struct RequestBuilder {
    inner: reqwest::RequestBuilder,
    cancel: Option<CancelToken>,
}

impl RequestBuilder {
    pub fn query<Q: Serialize + ?Sized>(self, query: &Q) -> Self {
        Self {
            inner: self.inner.query(query),
            cancel: self.cancel,
        }
    }

    pub fn header(self, name: &str, value: &str) -> Self {
        Self {
            inner: self.inner.header(name, value),
            cancel: self.cancel,
        }
    }

    pub fn json<B: Serialize + ?Sized>(self, body: &B) -> Self {
        Self {
            inner: self.inner.json(body),
            cancel: self.cancel,
        }
    }

    pub fn body(self, body: Vec<u8>) -> Self {
        Self {
            inner: self.inner.body(body),
            cancel: self.cancel,
        }
    }

    #[cfg(target_arch = "wasm32")]
    pub fn credentials_include(self) -> Self {
        Self {
            inner: self.inner.fetch_credentials_include(),
            cancel: self.cancel,
        }
    }

    pub async fn send(self) -> Result<Response, Error> {
        let response = race_cancel(self.cancel.as_ref(), self.inner.send())
            .await
            .ok_or(Error::Cancelled)??;
        Ok(Response {
            inner: response,
            cancel: self.cancel,
        })
    }
}

#[derive(Debug)]
pub struct Response {
    inner: reqwest::Response,
    cancel: Option<CancelToken>,
}

impl Response {
    pub fn status(&self) -> u16 {
        self.inner.status().as_u16()
    }

    pub fn headers(&self) -> &reqwest::header::HeaderMap {
        self.inner.headers()
    }

    pub fn is_proxy_challenge(&self) -> bool {
        let headers = self.inner.headers();
        has_cf_mitigated(headers)
            || (is_cloudflare_edge(headers)
                && is_html_content_type(response_content_type(headers).as_deref()))
    }

    pub fn error_for_status(self) -> Result<SuccessResponse, Error> {
        if self.inner.status().is_success() {
            Ok(SuccessResponse {
                inner: self.inner,
                cancel: self.cancel,
            })
        } else {
            let status = self.inner.status().as_u16();
            let path = self.inner.url().path().to_owned();
            let headers = self.inner.headers();
            if has_cf_mitigated(headers)
                || (is_cloudflare_edge(headers)
                    && is_html_content_type(response_content_type(headers).as_deref()))
            {
                return Err(unexpected_response(
                    status,
                    &path,
                    headers,
                    ResponseFailureKind::Challenge,
                ));
            }
            Err(Error::Http { status, path })
        }
    }

    pub async fn error_for_code(self) -> Result<SuccessResponse, Error> {
        if self.inner.status().is_success() {
            return Ok(SuccessResponse {
                inner: self.inner,
                cancel: self.cancel,
            });
        }
        let status = self.status();
        let path = self.inner.url().path().to_owned();
        let headers = self.inner.headers().clone();
        if has_cf_mitigated(&headers) {
            return Err(unexpected_response(
                status,
                &path,
                &headers,
                ResponseFailureKind::Challenge,
            ));
        }
        let body = race_cancel(self.cancel.as_ref(), self.inner.bytes())
            .await
            .ok_or(Error::Cancelled)??;
        match serde_json::from_slice::<ApiErrorEnvelope>(&body) {
            Ok(envelope) => Err(Error::Api {
                status,
                path,
                code: envelope.code,
                message: envelope.message,
            }),
            Err(_) => {
                let ct = response_content_type(&headers);
                let cloudflare = is_cloudflare_edge(&headers);
                if is_html_content_type(ct.as_deref()) || (cloudflare && looks_like_html(&body)) {
                    let kind = if cloudflare {
                        ResponseFailureKind::Challenge
                    } else {
                        ResponseFailureKind::UnexpectedContentType
                    };
                    return Err(unexpected_response(status, &path, &headers, kind));
                }
                Err(Error::Http { status, path })
            }
        }
    }
}

#[derive(Debug)]
pub struct SuccessResponse {
    inner: reqwest::Response,
    cancel: Option<CancelToken>,
}

impl SuccessResponse {
    pub fn headers(&self) -> &reqwest::header::HeaderMap {
        self.inner.headers()
    }

    pub fn ensure_not_html(self) -> Result<Self, Error> {
        let headers = self.inner.headers();
        let ct = response_content_type(headers);
        let mitigated = has_cf_mitigated(headers);
        if mitigated || is_html_content_type(ct.as_deref()) {
            let status = self.inner.status().as_u16();
            let path = self.inner.url().path();
            let kind = if mitigated || is_cloudflare_edge(headers) {
                ResponseFailureKind::Challenge
            } else {
                ResponseFailureKind::UnexpectedContentType
            };
            return Err(unexpected_response(status, path, headers, kind));
        }
        Ok(self)
    }

    pub async fn json<T: DeserializeOwned>(self) -> Result<T, Error> {
        let response = self.ensure_not_html()?;
        let body = race_cancel(response.cancel.as_ref(), response.inner.bytes())
            .await
            .ok_or(Error::Cancelled)??;
        serde_json::from_slice(&body).map_err(|e| Error::Parse(ParseError(e)))
    }

    pub async fn json_object<T: DeserializeOwned>(self) -> Result<T, Error> {
        let response = self.ensure_not_html()?;
        let status = response.inner.status().as_u16();
        let path = response.inner.url().path().to_owned();
        let headers = response.inner.headers().clone();
        let ct = response_content_type(&headers);
        if ct.is_some() && !is_json_content_type(ct.as_deref()) {
            return Err(unexpected_response(
                status,
                &path,
                &headers,
                ResponseFailureKind::UnexpectedContentType,
            ));
        }
        let body = race_cancel(response.cancel.as_ref(), response.inner.bytes())
            .await
            .ok_or(Error::Cancelled)??;
        if looks_like_html(&body) {
            let kind = if is_cloudflare_edge(&headers) {
                ResponseFailureKind::Challenge
            } else {
                ResponseFailureKind::UnexpectedContentType
            };
            return Err(unexpected_response(status, &path, &headers, kind));
        }
        let value: serde_json::Value = serde_json::from_slice(&body).map_err(|_| {
            unexpected_response(status, &path, &headers, ResponseFailureKind::MalformedJson)
        })?;
        if !value.is_object() {
            return Err(unexpected_response(
                status,
                &path,
                &headers,
                ResponseFailureKind::MalformedJson,
            ));
        }
        serde_json::from_value(value).map_err(|_| {
            unexpected_response(status, &path, &headers, ResponseFailureKind::MalformedJson)
        })
    }

    pub async fn text(self) -> Result<String, Error> {
        let text = race_cancel(self.cancel.as_ref(), self.inner.text())
            .await
            .ok_or(Error::Cancelled)??;
        Ok(text)
    }

    pub async fn bytes(self) -> Result<Vec<u8>, Error> {
        let body = race_cancel(self.cancel.as_ref(), self.inner.bytes())
            .await
            .ok_or(Error::Cancelled)??;
        Ok(body.into())
    }
}

#[cfg(not(target_arch = "wasm32"))]
mod body_stream {
    use std::future::Future;
    use std::pin::Pin;
    use std::task::{Context, Poll};

    use bytes::Bytes;
    use futures_core::Stream;

    use super::{Cancelled, Error, SuccessResponse};

    impl SuccessResponse {
        pub fn bytes_stream(self) -> impl Stream<Item = Result<Bytes, Error>> + Send {
            BytesStream {
                inner: Box::pin(self.inner.bytes_stream()),
                cancelled: self.cancel.map(|token| token.cancelled()),
                done: false,
            }
        }
    }

    struct BytesStream {
        inner: Pin<Box<dyn Stream<Item = reqwest::Result<Bytes>> + Send>>,
        cancelled: Option<Cancelled>,
        done: bool,
    }

    impl Stream for BytesStream {
        type Item = Result<Bytes, Error>;

        fn poll_next(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<Option<Self::Item>> {
            if self.done {
                return Poll::Ready(None);
            }
            if let Some(cancelled) = self.cancelled.as_mut()
                && Pin::new(cancelled).poll(cx).is_ready()
            {
                self.done = true;
                return Poll::Ready(Some(Err(Error::Cancelled)));
            }
            match self.inner.as_mut().poll_next(cx) {
                Poll::Ready(None) => {
                    self.done = true;
                    Poll::Ready(None)
                }
                Poll::Ready(Some(chunk)) => Poll::Ready(Some(chunk.map_err(Error::from))),
                Poll::Pending => Poll::Pending,
            }
        }
    }
}

#[derive(Deserialize)]
struct ApiErrorEnvelope {
    code: String,
    message: Option<String>,
}

#[derive(Deserialize, Debug)]
pub struct PingResponse {
    pub message: String,
    pub id: String,
}

#[derive(Clone, Copy, Debug)]
pub enum RetryProfile {
    Interactive,
    Background,
}

impl RetryProfile {
    fn delays(self) -> [Duration; 3] {
        match self {
            RetryProfile::Interactive => [2, 5, 10].map(Duration::from_secs),
            RetryProfile::Background => [10, 30, 120].map(Duration::from_secs),
        }
    }
}

// Retried operations must be safe to run multiple times.
pub async fn retry<T, F, Fut>(operation: F) -> Result<T, Error>
where
    F: FnMut() -> Fut,
    Fut: Future<Output = Result<T, Error>>,
{
    retry_with_profile(RetryProfile::Interactive, operation).await
}

pub async fn retry_with_profile<T, F, Fut>(profile: RetryProfile, operation: F) -> Result<T, Error>
where
    F: FnMut() -> Fut,
    Fut: Future<Output = Result<T, Error>>,
{
    retry_with_delays(&profile.delays(), operation).await
}

pub async fn retry_cancellable<T, F, Fut>(
    cancel: Option<&CancelToken>,
    profile: RetryProfile,
    operation: F,
) -> Result<T, Error>
where
    F: FnMut() -> Fut,
    Fut: Future<Output = Result<T, Error>>,
{
    retry_operation_cancellable(
        cancel,
        &profile.delays(),
        operation,
        Error::is_retryable,
        || Error::Cancelled,
    )
    .await
}

pub async fn retry_if<T, E, F, Fut>(
    profile: RetryProfile,
    operation: F,
    should_retry: impl Fn(&E) -> bool,
) -> Result<T, E>
where
    E: std::fmt::Display,
    F: FnMut() -> Fut,
    Fut: Future<Output = Result<T, E>>,
{
    retry_operation(&profile.delays(), operation, should_retry).await
}

pub async fn retry_if_cancellable<T, E, F, Fut>(
    cancel: Option<&CancelToken>,
    profile: RetryProfile,
    operation: F,
    should_retry: impl Fn(&E) -> bool,
    on_cancelled: impl Fn() -> E,
) -> Result<T, E>
where
    E: std::fmt::Display,
    F: FnMut() -> Fut,
    Fut: Future<Output = Result<T, E>>,
{
    retry_operation_cancellable(
        cancel,
        &profile.delays(),
        operation,
        should_retry,
        on_cancelled,
    )
    .await
}

async fn retry_with_delays<T, F, Fut>(delays: &[Duration], mut operation: F) -> Result<T, Error>
where
    F: FnMut() -> Fut,
    Fut: Future<Output = Result<T, Error>>,
{
    retry_operation(delays, &mut operation, Error::is_retryable).await
}

async fn retry_operation<T, E, F, Fut>(
    delays: &[Duration],
    mut operation: F,
    should_retry: impl Fn(&E) -> bool,
) -> Result<T, E>
where
    E: std::fmt::Display,
    F: FnMut() -> Fut,
    Fut: Future<Output = Result<T, E>>,
{
    let mut delays = delays.iter();
    loop {
        match operation().await {
            Ok(value) => return Ok(value),
            Err(error) if should_retry(&error) => match delays.next() {
                Some(delay) => {
                    log::warn!("retrying in {delay:?}: {error}");
                    sleep(*delay).await;
                }
                None => return Err(error),
            },
            Err(error) => return Err(error),
        }
    }
}

async fn retry_operation_cancellable<T, E, F, Fut>(
    cancel: Option<&CancelToken>,
    delays: &[Duration],
    mut operation: F,
    should_retry: impl Fn(&E) -> bool,
    on_cancelled: impl Fn() -> E,
) -> Result<T, E>
where
    E: std::fmt::Display,
    F: FnMut() -> Fut,
    Fut: Future<Output = Result<T, E>>,
{
    let mut delays = delays.iter();
    loop {
        let Some(outcome) = race_cancel(cancel, operation()).await else {
            return Err(on_cancelled());
        };
        match outcome {
            Ok(value) => return Ok(value),
            Err(error) if should_retry(&error) => match delays.next() {
                Some(delay) => {
                    log::warn!("retrying in {delay:?}: {error}");
                    if race_cancel(cancel, sleep(*delay)).await.is_none() {
                        return Err(on_cancelled());
                    }
                }
                None => return Err(error),
            },
            Err(error) => return Err(error),
        }
    }
}

#[cfg(test)]
mod tests {
    use futures_core::Stream;
    use mockito::{Matcher, Server, ServerGuard};

    use super::*;

    fn api(server: &ServerGuard, auth: Option<Auth>) -> Api {
        Api::new(
            Http::new().unwrap(),
            ApiConfig {
                origin: server.url(),
                client_package: Some("io.ente.test".into()),
                client_version: Some("1.0".into()),
                user_agent: None,
                auth,
            },
        )
    }

    #[tokio::test]
    async fn api_sends_client_and_auth_headers() {
        let mut server = Server::new_async().await;
        let mock = server
            .mock("GET", "/ping")
            .match_header("x-client-package", "io.ente.test")
            .match_header("x-client-version", "1.0")
            .match_header("x-auth-token", "tok")
            .with_body(r#"{"message":"pong","id":"abc"}"#)
            .create_async()
            .await;

        let api = api(&server, Some(Auth::User("tok".into())));
        let response = api.ping().await.unwrap();

        mock.assert_async().await;
        assert_eq!(response.message, "pong");
        assert_eq!(response.id, "abc");
    }

    #[tokio::test]
    async fn api_sends_space_session_token_header() {
        let mut server = Server::new_async().await;
        let mock = server
            .mock("GET", "/ping")
            .match_header("x-space-session-token", "space-session-token")
            .with_body(r#"{"message":"pong","id":"abc"}"#)
            .create_async()
            .await;

        let response = api(
            &server,
            Some(Auth::SpaceSession("space-session-token".into())),
        )
        .ping()
        .await
        .unwrap();

        mock.assert_async().await;
        assert_eq!(response.message, "pong");
    }

    #[tokio::test]
    async fn api_sends_public_album_auth_headers() {
        let mut server = Server::new_async().await;
        let mock = server
            .mock("GET", "/public-collection/info")
            .match_header("x-auth-access-token", "at")
            .match_header("x-auth-access-token-jwt", "jwt")
            .match_header("x-auth-link-device-token", "ld")
            .match_header("x-auth-token", Matcher::Missing)
            .create_async()
            .await;

        let api = api(
            &server,
            Some(Auth::PublicAlbum {
                access_token: "at".into(),
                jwt: Some("jwt".into()),
                link_device: Some("ld".into()),
            }),
        );
        let response = api.get("/public-collection/info").send().await.unwrap();

        mock.assert_async().await;
        assert_eq!(response.status(), 200);
    }

    #[tokio::test]
    async fn set_auth_changes_subsequent_requests() {
        let mut server = Server::new_async().await;
        let unauthed = server
            .mock("GET", "/a")
            .match_header("x-auth-token", Matcher::Missing)
            .create_async()
            .await;
        let authed = server
            .mock("GET", "/b")
            .match_header("x-auth-token", "tok")
            .create_async()
            .await;

        let api = api(&server, None);
        api.get("/a").send().await.unwrap();
        api.set_auth(Some(Auth::User("tok".into())));
        api.get("/b").send().await.unwrap();

        unauthed.assert_async().await;
        authed.assert_async().await;
    }

    #[tokio::test]
    async fn api_refuses_redirects_while_http_follows_them() {
        let mut server = Server::new_async().await;
        let mut destination = Server::new_async().await;
        let redirect = server
            .mock("GET", "/redirect")
            .with_status(307)
            .with_header("location", &format!("{}/file", destination.url()))
            .expect(2)
            .create_async()
            .await;
        let download = destination
            .mock("GET", "/file")
            .match_header("x-auth-token", Matcher::Missing)
            .with_body("payload")
            .expect(1)
            .create_async()
            .await;
        let api = api(&server, Some(Auth::User("tok".into())));

        let error = api
            .get("/redirect")
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap_err();
        assert!(matches!(error, Error::Http { status: 307, .. }));
        let body = api
            .http()
            .get(&format!("{}/redirect", server.url()))
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap()
            .text()
            .await
            .unwrap();
        assert_eq!(body, "payload");
        redirect.assert_async().await;
        download.assert_async().await;
    }

    #[tokio::test]
    async fn http_sends_only_explicit_headers() {
        let mut server = Server::new_async().await;
        let mock = server
            .mock("PUT", "/upload")
            .match_header("x-client-package", Matcher::Missing)
            .match_header("x-client-version", Matcher::Missing)
            .match_header("x-auth-token", Matcher::Missing)
            .match_header("content-type", Matcher::Missing)
            .match_header("content-md5", "digest")
            .match_body("payload")
            .create_async()
            .await;

        let http = Http::new().unwrap();
        http.put(&format!("{}/upload", server.url()))
            .header("Content-MD5", "digest")
            .body(b"payload".to_vec())
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap();

        mock.assert_async().await;
    }

    #[tokio::test]
    async fn json_body_sets_content_type() {
        let mut server = Server::new_async().await;
        let mock = server
            .mock("POST", "/echo")
            .match_header("content-type", "application/json")
            .match_body(Matcher::JsonString(r#"{"a":1}"#.into()))
            .create_async()
            .await;

        let api = api(&server, None);
        api.post("/echo")
            .json(&serde_json::json!({"a": 1}))
            .send()
            .await
            .unwrap();

        mock.assert_async().await;
    }

    #[tokio::test]
    async fn error_for_status_strips_the_query() {
        let mut server = Server::new_async().await;
        server
            .mock("GET", "/download")
            .match_query(Matcher::Any)
            .with_status(403)
            .create_async()
            .await;

        let api = api(&server, None);
        let err = api
            .get("/download")
            .query(&[("X-Amz-Signature", "secret")])
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap_err();

        let Error::Http { status, path } = &err else {
            panic!("expected Error::Http, got {err:?}");
        };
        assert_eq!(*status, 403);
        assert_eq!(path, "/download");
        assert!(!err.to_string().contains("secret"));
    }

    #[tokio::test]
    async fn error_for_code_reads_the_code() {
        let mut server = Server::new_async().await;
        server
            .mock("GET", "/x")
            .with_status(401)
            .with_body(r#"{"code":"SESSION_EXPIRED","message":"session expired"}"#)
            .create_async()
            .await;

        let api = api(&server, None);
        let err = api
            .get("/x")
            .send()
            .await
            .unwrap()
            .error_for_code()
            .await
            .unwrap_err();

        assert!(matches!(
            &err,
            Error::Api { status: 401, path, code, message }
                if path == "/x" && code == "SESSION_EXPIRED" && message.as_deref() == Some("session expired")
        ));
        assert_eq!(err.to_string(), "HTTP 401 SESSION_EXPIRED at /x");
        assert_eq!(err.status_code(), Some(401));
    }

    #[tokio::test]
    async fn error_for_code_without_a_code_is_a_plain_http_error() {
        let mut server = Server::new_async().await;
        server
            .mock("GET", "/x")
            .with_status(502)
            .with_body("<html>bad gateway</html>")
            .create_async()
            .await;

        let api = api(&server, None);
        let err = api
            .get("/x")
            .send()
            .await
            .unwrap()
            .error_for_code()
            .await
            .unwrap_err();

        assert!(matches!(
            &err,
            Error::Http { status: 502, path } if path == "/x"
        ));
    }

    #[tokio::test]
    async fn error_for_code_passes_a_2xx_through() {
        let mut server = Server::new_async().await;
        server
            .mock("GET", "/x")
            .with_body("ok")
            .create_async()
            .await;

        let api = api(&server, None);
        let response = api.get("/x").send().await.unwrap();
        let body = response
            .error_for_code()
            .await
            .unwrap()
            .text()
            .await
            .unwrap();
        assert_eq!(body, "ok");
    }

    #[tokio::test]
    async fn invalid_json_is_a_parse_error() {
        let mut server = Server::new_async().await;
        server
            .mock("GET", "/ping")
            .with_body("not json")
            .create_async()
            .await;

        let api = api(&server, None);
        let err = api.ping().await.unwrap_err();
        assert!(matches!(err, Error::Parse(_)));
        assert!(!err.is_retryable());
    }

    #[tokio::test]
    async fn query_parameters_are_encoded() {
        let mut server = Server::new_async().await;
        let mock = server
            .mock("GET", "/search")
            .match_query(Matcher::UrlEncoded("q".into(), "a b&c".into()))
            .create_async()
            .await;

        let api = api(&server, None);
        api.get("/search")
            .query(&[("q", "a b&c")])
            .send()
            .await
            .unwrap();

        mock.assert_async().await;
    }

    #[tokio::test]
    async fn bytes_stream_yields_the_body() {
        let body: Vec<u8> = (0..100_000).map(|i| (i % 251) as u8).collect();
        let mut server = Server::new_async().await;
        server
            .mock("GET", "/file")
            .with_body(&body)
            .create_async()
            .await;

        let http = Http::new().unwrap();
        let response = http
            .get(&format!("{}/file", server.url()))
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap();

        let mut stream = std::pin::pin!(response.bytes_stream());
        let mut out = Vec::new();
        while let Some(chunk) = std::future::poll_fn(|cx| stream.as_mut().poll_next(cx)).await {
            out.extend_from_slice(&chunk.unwrap());
        }
        assert_eq!(out, body);
    }

    #[tokio::test]
    async fn path_cannot_change_the_host() {
        let mut server = Server::new_async().await;
        let mock = server
            .mock("GET", "/@evil.example/ping")
            .match_header("x-auth-token", "tok")
            .create_async()
            .await;

        let api = api(&server, Some(Auth::User("tok".into())));
        api.get("@evil.example/ping").send().await.unwrap();

        mock.assert_async().await;
    }

    #[tokio::test]
    async fn malformed_origin_fails_at_send() {
        let api = Api::new(Http::new().unwrap(), ApiConfig::new("not a url".into()));
        let err = api.get("/ping").send().await.unwrap_err();
        assert!(matches!(err, Error::Network(_)));
    }

    #[tokio::test]
    async fn origin_trailing_slash_is_tolerated() {
        let mut server = Server::new_async().await;
        let mock = server
            .mock("GET", "/ping")
            .with_body(r#"{"message":"pong","id":"abc"}"#)
            .create_async()
            .await;

        let api = Api::new(
            Http::new().unwrap(),
            ApiConfig::new(format!("{}/", server.url())),
        );
        api.ping().await.unwrap();

        mock.assert_async().await;
    }

    #[tokio::test]
    async fn origin_path_prefix_is_preserved() {
        let mut server = Server::new_async().await;
        let mock = server
            .mock("GET", "/ente/ping")
            .with_body(r#"{"message":"pong","id":"abc"}"#)
            .create_async()
            .await;

        let api = Api::new(
            Http::new().unwrap(),
            ApiConfig::new(format!("{}/ente", server.url())),
        );
        api.ping().await.unwrap();

        mock.assert_async().await;
    }

    #[tokio::test]
    async fn retry_retries_retryable_failures() {
        let mut server = Server::new_async().await;
        let failure = server
            .mock("GET", "/x")
            .with_status(500)
            .expect(1)
            .create_async()
            .await;
        let success = server
            .mock("GET", "/x")
            .with_body("ok")
            .expect(1)
            .create_async()
            .await;

        let api = api(&server, None);
        let body = retry_with_delays(&[Duration::ZERO; 3], || async {
            api.get("/x").send().await?.error_for_status()?.text().await
        })
        .await
        .unwrap();

        assert_eq!(body, "ok");
        failure.assert_async().await;
        success.assert_async().await;
    }

    #[tokio::test]
    async fn retry_returns_non_retryable_failures_immediately() {
        let mut server = Server::new_async().await;
        let mock = server
            .mock("GET", "/x")
            .with_status(404)
            .expect(1)
            .create_async()
            .await;

        let api = api(&server, None);
        let err = retry_with_delays(&[Duration::ZERO; 3], || async {
            api.get("/x").send().await?.error_for_status()?.text().await
        })
        .await
        .unwrap_err();

        assert_eq!(err.status_code(), Some(404));
        mock.assert_async().await;
    }

    #[tokio::test]
    async fn retry_gives_up_once_the_delays_are_exhausted() {
        let mut server = Server::new_async().await;
        let mock = server
            .mock("GET", "/x")
            .with_status(500)
            .expect(4)
            .create_async()
            .await;

        let api = api(&server, None);
        let err = retry_with_delays(&[Duration::ZERO; 3], || async {
            api.get("/x").send().await?.error_for_status()?.text().await
        })
        .await
        .unwrap_err();

        assert_eq!(err.status_code(), Some(500));
        mock.assert_async().await;
    }

    #[tokio::test]
    async fn cancel_token_interrupts_background_retry_sleep_immediately() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        use std::time::Instant;

        let mut server = Server::new_async().await;
        let mock = server
            .mock("GET", "/x")
            .with_status(500)
            .expect(1)
            .create_async()
            .await;

        let cancel = CancelToken::new();
        let api = api(&server, None).with_cancel(cancel.clone());
        let entered_sleep = Arc::new(tokio::sync::Notify::new());
        let attempts = Arc::new(AtomicUsize::new(0));

        let notify_after_attempt = Arc::clone(&entered_sleep);
        let cancel_trigger = cancel.clone();
        let trigger = tokio::spawn(async move {
            notify_after_attempt.notified().await;
            tokio::time::sleep(Duration::from_millis(25)).await;
            cancel_trigger.cancel();
        });

        let start = Instant::now();
        let api_ref = &api;
        let attempts_in_op = Arc::clone(&attempts);
        let notify_in_op = Arc::clone(&entered_sleep);
        let err = api_ref
            .retry_with_profile(RetryProfile::Background, || {
                let attempts_in_op = Arc::clone(&attempts_in_op);
                let notify_in_op = Arc::clone(&notify_in_op);
                async move {
                    attempts_in_op.fetch_add(1, Ordering::SeqCst);
                    let result = async {
                        api_ref
                            .get("/x")
                            .send()
                            .await?
                            .error_for_status()?
                            .text()
                            .await
                    }
                    .await;
                    notify_in_op.notify_one();
                    result
                }
            })
            .await
            .unwrap_err();
        trigger.await.unwrap();

        assert!(err.is_cancelled(), "expected Cancelled, got {err:?}");
        assert!(!err.is_retryable());
        assert_eq!(attempts.load(Ordering::SeqCst), 1);
        assert!(
            start.elapsed() < Duration::from_secs(2),
            "background retry sleep was not interrupted promptly: {:?}",
            start.elapsed()
        );
        mock.assert_async().await;
    }

    #[tokio::test]
    async fn cancel_token_drops_waiters_without_leaking() {
        let token = CancelToken::new();
        for _ in 0..64 {
            let result = race_cancel(Some(&token), async { 42 }).await;
            assert_eq!(result, Some(42));
        }
        let inner = token.0.inner.lock().unwrap_or_else(PoisonError::into_inner);
        assert!(inner.wakers.is_empty());
    }

    #[test]
    fn cancel_token_combine_propagates_and_isolates_siblings() {
        let a = CancelToken::new();
        let b = CancelToken::new();
        let combined = CancelToken::combine(&a, &b);
        let sibling = b.child();

        assert!(!combined.is_cancelled());
        assert!(!sibling.is_cancelled());

        a.cancel();
        assert!(combined.is_cancelled());
        assert!(!b.is_cancelled());
        assert!(!sibling.is_cancelled());

        // Combining with an already-cancelled parent yields a cancelled child immediately.
        let immediate = CancelToken::combine(&a, &b);
        assert!(immediate.is_cancelled());
    }

    #[tokio::test]
    async fn cloudflare_403_challenge_returns_typed_error_without_leaking_file_id() {
        let mut server = Server::new_async().await;
        let mock = server
            .mock("GET", "/files/thumbnail/v3/987654321")
            .with_status(403)
            .with_header("content-type", "text/html; charset=UTF-8")
            .with_header("cf-ray", "8f1234abcd-BOM")
            .with_header("cf-mitigated", "challenge")
            .with_header("retry-after", "45")
            .with_body("<!DOCTYPE html><html><title>Just a moment...</title></html>")
            .expect(1)
            .create_async()
            .await;

        let api = api(&server, Some(Auth::User("tok".into())));
        let err = api
            .get("/files/thumbnail/v3/987654321")
            .send()
            .await
            .unwrap()
            .error_for_code()
            .await
            .unwrap_err();

        let unexpected = err
            .unexpected_response()
            .expect("expected UnexpectedResponse");
        assert_eq!(unexpected.status, 403);
        assert_eq!(unexpected.kind, ResponseFailureKind::Challenge);
        assert_eq!(unexpected.path, "/files/thumbnail/v3/:id");
        assert_eq!(unexpected.content_type.as_deref(), Some("text/html"));
        assert_eq!(unexpected.cf_ray.as_deref(), Some("8f1234abcd-BOM"));
        assert_eq!(unexpected.retry_after, Some(Duration::from_secs(45)));
        assert!(unexpected.is_recoverable());
        assert!(!err.is_retryable());
        assert_eq!(err.status_code(), Some(403));
        let rendered = err.to_string();
        assert!(!rendered.contains("987654321"));
        assert!(!rendered.contains("8f1234abcd-BOM"));
        assert!(!rendered.contains("Just a moment"));
        mock.assert_async().await;
    }

    #[tokio::test]
    async fn html_200_and_malformed_json_shapes_are_classified_cleanly() {
        let mut server = Server::new_async().await;
        let html_200 = server
            .mock("GET", "/files/thumbnail/v3/42")
            .with_status(200)
            .with_header("content-type", "text/html; charset=utf-8")
            .with_header("cf-ray", "9a9b9c-LAX")
            .with_body("<html><body>Verify you are human</body></html>")
            .expect(1)
            .create_async()
            .await;
        let array_json = server
            .mock("GET", "/collections/v2")
            .with_status(200)
            .with_header("content-type", "application/json")
            .with_body("[]")
            .expect(1)
            .create_async()
            .await;
        let plain_text = server
            .mock("GET", "/ping")
            .with_status(200)
            .with_header("content-type", "text/plain")
            .with_body("ok")
            .expect(1)
            .create_async()
            .await;

        let api = api(&server, None);

        let err_html = api
            .get("/files/thumbnail/v3/42")
            .send()
            .await
            .unwrap()
            .error_for_code()
            .await
            .unwrap()
            .json_object::<serde_json::Value>()
            .await
            .unwrap_err();
        let u = err_html.unexpected_response().unwrap();
        assert_eq!(u.status, 200);
        assert_eq!(u.kind, ResponseFailureKind::Challenge);
        assert_eq!(u.path, "/files/thumbnail/v3/:id");
        assert_eq!(u.cf_ray.as_deref(), Some("9a9b9c-LAX"));
        assert!(!err_html.to_string().contains("42"));

        let err_array = api
            .get("/collections/v2")
            .send()
            .await
            .unwrap()
            .error_for_code()
            .await
            .unwrap()
            .json_object::<serde_json::Value>()
            .await
            .unwrap_err();
        assert_eq!(
            err_array.unexpected_response().unwrap().kind,
            ResponseFailureKind::MalformedJson
        );

        let err_text = api
            .get("/ping")
            .send()
            .await
            .unwrap()
            .error_for_code()
            .await
            .unwrap()
            .json_object::<serde_json::Value>()
            .await
            .unwrap_err();
        assert_eq!(
            err_text.unexpected_response().unwrap().kind,
            ResponseFailureKind::UnexpectedContentType
        );

        html_200.assert_async().await;
        array_json.assert_async().await;
        plain_text.assert_async().await;
    }
}
