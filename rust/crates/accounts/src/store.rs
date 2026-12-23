mod authentication;
mod credentials;
mod registry;
mod session;

use crate::{AccountsClient, AccountsClientConfig, DEFAULT_API_ORIGIN};
use authentication::{Checkpoint, Target};
use credentials::Credentials;
use ente_core::{b64, http, urls::normalize_api_origin};
pub use registry::{Item, PendingSignup, SavedLogin};
use registry::{Record, Registry};
use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};
use uuid::Uuid;

pub use authentication::{Authentication, AuthenticationStep, Request};
pub use session::{Reader, SessionLease, WriteCommit};

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Auth(#[from] crate::Error),
    #[error("Invalid account operation")]
    Invalid,
    #[error("The saved login belongs to a different account")]
    IdentityMismatch,
    #[error("Account operation cancelled")]
    Cancelled,
    #[error("Storage unavailable")]
    Storage,
    #[error("Storage locked")]
    Locked,
    #[error("Invalid saved account")]
    Corrupt,
}

pub type Result<T> = std::result::Result<T, Error>;

pub trait Storage: Send + Sync {
    fn read(&self, item: Item) -> Result<Option<Vec<u8>>>;
    fn write(&self, item: Item, bytes: &[u8]) -> Result<()>;
    fn remove(&self, item: Item) -> Result<()>;
}

pub struct Client {
    pub package: String,
    pub version: String,
}

impl Client {
    fn api(&self, server: &str) -> Result<AccountsClient> {
        Ok(AccountsClient::new(
            AccountsClientConfig::new(&self.package)
                .with_origin(server)
                .with_client_version(&self.version),
        )?)
    }
}

fn endpoint(server: Option<&str>) -> Result<String> {
    normalize_api_origin(server.unwrap_or(DEFAULT_API_ORIGIN)).ok_or(Error::Invalid)
}

pub struct Snapshot {
    pub logins: Vec<SavedLogin>,
    pub signup: Option<PendingSignup>,
    pub selected: Option<Uuid>,
}

pub struct Revocation(AccountsClient);

impl Revocation {
    pub async fn revoke(&self) -> Result<()> {
        Ok(self.0.logout().await?)
    }
}

#[derive(Default)]
struct Writer {
    attempt: Option<Uuid>,
    pending_pauses: HashSet<Uuid>,
    credential_cancels: HashMap<Uuid, http::CancelToken>,
    to_cancel: Vec<http::CancelToken>,
}

impl Writer {
    fn credential_cancel(&mut self, credential_id: Uuid) -> http::CancelToken {
        self.credential_cancels
            .entry(credential_id)
            .or_default()
            .clone()
    }

    fn cancel_credential(&mut self, credential_id: Uuid) {
        if let Some(cancel) = self.credential_cancels.remove(&credential_id) {
            self.to_cancel.push(cancel);
        }
    }
}

pub struct LoginStore {
    client: Client,
    passkey_redirect: String,
    storage: Box<dyn Storage>,
    writer: Mutex<Writer>,
}

impl LoginStore {
    pub fn new(client: Client, passkey_redirect: String, storage: Box<dyn Storage>) -> Arc<Self> {
        Arc::new(Self {
            client,
            passkey_redirect,
            storage,
            writer: Mutex::default(),
        })
    }

    fn access<T>(&self, f: impl FnOnce(&mut Registry, &mut Writer) -> Result<T>) -> Result<T> {
        let (result, to_cancel) = {
            let mut writer = self.writer.lock().map_err(|_| Error::Invalid)?;
            let storage = self.storage.as_ref();
            let result = (|| {
                let mut index = Registry::load(storage)?;
                if !writer.pending_pauses.is_empty() {
                    let mut changed = false;
                    for login in &mut index.logins {
                        if !login.paused && writer.pending_pauses.contains(&login.credential_id) {
                            login.paused = true;
                            changed = true;
                            writer.cancel_credential(login.credential_id);
                        }
                    }
                    if !changed || index.commit(storage).is_ok() {
                        writer.pending_pauses.clear();
                    }
                }
                index.sweep(storage);
                f(&mut index, &mut writer)
            })();
            (result, std::mem::take(&mut writer.to_cancel))
        };
        for cancel in to_cancel {
            cancel.cancel();
        }
        result
    }

    pub fn snapshot(&self) -> Result<Snapshot> {
        self.access(|index, _| {
            Ok(Snapshot {
                logins: std::mem::take(&mut index.logins),
                signup: index.signup.take(),
                selected: index.selected,
            })
        })
    }

    pub fn select(&self, id: Uuid) -> Result<()> {
        self.access(|index, writer| {
            let login = index.login(id)?;
            login.ensure_active()?;
            login.credentials(self.storage.as_ref())?.validate()?;
            if index.selected != Some(id) {
                index.selected = Some(id);
                index.commit(self.storage.as_ref())?;
            }
            writer.attempt = None;
            Ok(())
        })
    }

    fn revocation(
        &self,
        index: &Registry,
        server: &str,
        user_id: i64,
        token: &[u8],
    ) -> Option<Revocation> {
        let storage = self.storage.as_ref();
        if let Some(login) = index.account(server, user_id)
            && login.credentials(storage).ok()?.token == token
        {
            return None;
        }
        if let Some(pending) = &index.signup
            && pending.server == server
            && pending.user_id == user_id
            && pending.checkpoint(storage).ok()?.signup.token() == token
        {
            return None;
        }
        let api = self.client.api(server).ok()?;
        api.set_auth_token(Some(b64::encode_url_safe(token)));
        Some(Revocation(api))
    }

    pub fn logout(&self, id: Uuid) -> Result<Option<Revocation>> {
        self.access(|index, writer| {
            let storage = self.storage.as_ref();
            let (retired_credential, revocation) =
                if let Some(s) = index.signup.take_if(|s| s.id == id) {
                    index.cleanup.push(Item::Signup(id));
                    let revocation = s.checkpoint(storage).ok().and_then(|c| {
                        self.revocation(index, &s.server, s.user_id, c.signup.token())
                    });
                    (None, revocation)
                } else {
                    let pos = index
                        .logins
                        .iter()
                        .position(|l| l.id == id)
                        .ok_or(Error::Invalid)?;
                    let old = index.logins.remove(pos);
                    let old_credential = old.credential_id;
                    index.cleanup.push(Item::Login(old_credential));
                    if index.selected == Some(id) {
                        index.selected = None;
                    }
                    let revocation = old
                        .credentials(storage)
                        .ok()
                        .and_then(|c| self.revocation(index, &old.server, old.user_id, &c.token));
                    (Some(old_credential), revocation)
                };
            index.commit(storage)?;
            if let Some(credential_id) = retired_credential {
                writer.cancel_credential(credential_id);
            }
            writer.attempt = None;
            index.sweep(storage);
            Ok(revocation)
        })
    }

    fn publish(
        &self,
        index: &mut Registry,
        writer: &mut Writer,
        value: &Credentials,
        target: Target,
    ) -> Result<Vec<Revocation>> {
        let storage = self.storage.as_ref();
        let existing = index.account(&value.server, value.user_id);
        if existing.is_some_and(|l| l.public_key != value.public_key)
            || matches!(target, Target::Login { id, .. } if existing.map(|l| l.id) != Some(id))
        {
            return Err(Error::IdentityMismatch);
        }
        let id = existing.map_or_else(Uuid::new_v4, |l| l.id);
        let credential_id = Uuid::new_v4();
        let login = SavedLogin {
            id,
            credential_id,
            server: value.server.clone(),
            user_id: value.user_id,
            email: value.email.clone(),
            public_key: value.public_key,
            paused: false,
        };
        let mut next = index.clone();
        let (replaced_credential, old) =
            if let Some(previous) = next.logins.iter_mut().find(|l| l.id == id) {
                let previous_credential = previous.credential_id;
                next.cleanup.push(Item::Login(previous_credential));
                (
                    Some(previous_credential),
                    std::mem::replace(previous, login).credentials(storage).ok(),
                )
            } else {
                next.logins.push(login);
                (None, None)
            };
        if !matches!(target, Target::Login { .. }) {
            next.selected = Some(id);
        }
        let signup = next
            .signup
            .as_ref()
            .filter(|s| s.server == value.server && s.user_id == value.user_id)
            .map(|s| s.checkpoint(storage))
            .transpose();
        let signup = match signup {
            Err(error) if target.is_signup() => return Err(error),
            Err(_) => None,
            Ok(checkpoint) => checkpoint,
        }
        .filter(|s| s.matches(value));
        if let Some(s) = &signup {
            next.signup = None;
            next.cleanup.push(Item::Signup(s.id));
        } else if target.is_signup() {
            return Err(Error::IdentityMismatch);
        }
        let record = Record {
            id,
            credential_id,
            credentials: value,
        };
        index.publish(storage, Item::Login(credential_id), &record, next)?;
        if let Some(previous_credential) = replaced_credential {
            writer.cancel_credential(previous_credential);
        }
        let mut revoke = Vec::new();
        if let Some(old) = old {
            revoke.extend(self.revocation(index, &old.server, old.user_id, &old.token));
        }
        if let Some(s) = signup {
            revoke.extend(self.revocation(index, &s.server, s.signup.user_id, s.signup.token()));
        }
        Ok(revoke)
    }
}
