use super::{Client, Error, LoginStore, Registry, Result, SavedLogin, Storage, credentials};
use crate::sessions::{self, ActiveSession};
use ente_core::{Session, http};
use uuid::Uuid;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SessionLease {
    login_id: Uuid,
    credential_id: Uuid,
}

impl SessionLease {
    pub fn login_id(&self) -> Uuid {
        self.login_id
    }

    pub fn credential_id(&self) -> Uuid {
        self.credential_id
    }
}

#[must_use = "handle OutcomeUnknown by reconciling with the server"]
#[derive(Debug, PartialEq, Eq)]
pub enum WriteCommit<T> {
    Committed(T),
    OutcomeUnknown,
}

pub struct Reader {
    client: Client,
    storage: Box<dyn Storage>,
}

impl Registry {
    fn open(&self, id: Uuid, client: &Client, storage: &dyn Storage) -> Result<(Uuid, Session)> {
        let login = self.login(id)?;
        login.ensure_active()?;
        Ok((
            login.credential_id,
            login.credentials(storage)?.open(client)?,
        ))
    }
}

impl Reader {
    pub fn new(client: Client, storage: Box<dyn Storage>) -> Self {
        Self { client, storage }
    }

    pub async fn devices(&self, id: Uuid) -> Result<Vec<ActiveSession>> {
        let storage = self.storage.as_ref();
        let (revision, session) = Registry::load(storage)?.open(id, &self.client, storage)?;
        let result = sessions::list(&session).await;
        Registry::load(storage)?
            .current(id, revision)?
            .ensure_active()?;
        devices(result)
    }
}

impl LoginStore {
    pub fn open_session(
        &self,
        id: Uuid,
        cancel: &http::CancelToken,
    ) -> Result<(Session, SessionLease)> {
        let storage = self.storage.as_ref();
        self.access(|index, writer| {
            if cancel.is_cancelled() {
                return Err(Error::Cancelled);
            }
            let (credential_id, session) = index.open(id, &self.client, storage)?;
            let session_cancel =
                http::CancelToken::combine(cancel, &writer.credential_cancel(credential_id));
            Ok((
                session.with_cancel(session_cancel),
                SessionLease {
                    login_id: id,
                    credential_id,
                },
            ))
        })
    }

    pub fn record_confirmed_auth_rejection(
        &self,
        lease: &SessionLease,
        error: &impl http::AsHttpError,
    ) -> Result<bool> {
        let Some(http_error) = error.as_http_error() else {
            return Ok(false);
        };
        if !http_error.is_auth_token_invalid() {
            return Ok(false);
        }
        let cancel = {
            let mut writer = self.writer.lock().map_err(|_| Error::Invalid)?;
            writer.pending_pauses.insert(lease.credential_id);
            writer.credential_cancels.remove(&lease.credential_id)
        };
        if let Some(cancel) = cancel {
            cancel.cancel();
        }
        let _ = self.access(|_, _| Ok(()));
        Ok(true)
    }

    pub fn commit_if_live<T>(&self, lease: &SessionLease, commit: impl FnOnce() -> T) -> Result<T> {
        self.access(|index, _| {
            index
                .current(lease.login_id, lease.credential_id)?
                .ensure_active()?;
            Ok(commit())
        })
    }

    pub fn commit_write_if_live<T>(
        &self,
        lease: &SessionLease,
        commit: impl FnOnce() -> T,
    ) -> Result<WriteCommit<T>> {
        self.access(|index, _| {
            match index
                .current(lease.login_id, lease.credential_id)
                .and_then(SavedLogin::ensure_active)
            {
                Ok(()) => Ok(WriteCommit::Committed(commit())),
                Err(Error::Cancelled | Error::Auth(crate::Error::SessionInvalid)) => {
                    Ok(WriteCommit::OutcomeUnknown)
                }
                Err(other) => Err(other),
            }
        })
    }

    pub async fn devices(&self, id: Uuid) -> Result<Vec<ActiveSession>> {
        let (session, lease) = self.open_session(id, &http::CancelToken::new())?;
        let result = sessions::list(&session).await;
        if let Err(error) = &result {
            let _ = self.record_confirmed_auth_rejection(&lease, error);
        }
        self.commit_if_live(&lease, || devices(result))?
    }

    pub fn recovery_words(&self, id: Uuid) -> Result<String> {
        self.access(|index, _| {
            if index.selected != Some(id) {
                return Err(Error::Invalid);
            }
            let (_, session) = index.open(id, &self.client, self.storage.as_ref())?;
            credentials::recovery_words(&session)
        })
    }
}

fn devices(result: crate::Result<Vec<ActiveSession>>) -> Result<Vec<ActiveSession>> {
    let mut devices = result.map_err(|error| match error {
        crate::Error::Http(e) if e.status_code() == Some(401) => crate::Error::SessionInvalid,
        other => other,
    })?;
    devices.sort_by_key(|s| std::cmp::Reverse((s.is_current, s.last_used_at)));
    Ok(devices)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        AccountSecrets, AuthenticatedAccount, KeyAttributes,
        store::{Credentials, Item, Target},
    };
    use ente_core::{
        b64,
        crypto::{Key, SecretKey},
    };
    use mockito::Server;
    use std::{
        collections::HashMap,
        sync::{
            Arc, Mutex,
            atomic::{AtomicBool, AtomicUsize, Ordering},
        },
        time::{Duration, Instant},
    };

    #[derive(Clone, Default)]
    struct MemoryStorage(Arc<Mutex<HashMap<Item, Vec<u8>>>>);

    impl Storage for MemoryStorage {
        fn read(&self, item: Item) -> Result<Option<Vec<u8>>> {
            Ok(self
                .0
                .lock()
                .map_err(|_| Error::Storage)?
                .get(&item)
                .cloned())
        }

        fn write(&self, item: Item, bytes: &[u8]) -> Result<()> {
            self.0
                .lock()
                .map_err(|_| Error::Storage)?
                .insert(item, bytes.to_vec());
            Ok(())
        }

        fn remove(&self, item: Item) -> Result<()> {
            self.0.lock().map_err(|_| Error::Storage)?.remove(&item);
            Ok(())
        }
    }

    fn test_client() -> Client {
        Client {
            package: "io.ente.photos".into(),
            version: "test".into(),
        }
    }

    fn make_credentials(
        server: &str,
        user_id: i64,
        email: &str,
        secret_key: &SecretKey,
        token: &[u8],
    ) -> Credentials {
        let public_key = secret_key.public_key().as_bytes().to_vec();
        let master_key = Key::generate().as_bytes().to_vec();
        let recovery_key = hex::encode(Key::generate().as_bytes());
        let account = AuthenticatedAccount {
            user_id,
            key_attributes: KeyAttributes {
                kek_salt: String::new(),
                encrypted_key: String::new(),
                key_decryption_nonce: String::new(),
                public_key: b64::encode(&public_key),
                encrypted_secret_key: String::new(),
                secret_key_decryption_nonce: String::new(),
                mem_limit: 0,
                ops_limit: 0,
                master_key_encrypted_with_recovery_key: None,
                master_key_decryption_nonce: None,
                recovery_key_encrypted_with_master_key: None,
                recovery_key_decryption_nonce: None,
                pq_key_attributes: None,
            },
            secrets: AccountSecrets {
                token: token.to_vec(),
                master_key,
                secret_key: secret_key.as_bytes().to_vec(),
                public_key,
            },
            recovery_key,
        };
        Credentials::new(server.to_owned(), email.to_owned(), account).unwrap()
    }

    fn seed_login(
        store: &LoginStore,
        server: &str,
        user_id: i64,
        email: &str,
        secret_key: &SecretKey,
        token: &[u8],
    ) -> Uuid {
        let creds = make_credentials(server, user_id, email, secret_key, token);
        store
            .access(|index, writer| {
                let _ = store.publish(index, writer, &creds, Target::Add)?;
                Ok(index.account(server, user_id).unwrap().id)
            })
            .unwrap()
    }

    #[derive(Debug)]
    enum ProductError {
        Http(http::Error),
        Domain,
    }

    impl http::AsHttpError for ProductError {
        fn as_http_error(&self) -> Option<&http::Error> {
            match self {
                Self::Http(error) => Some(error),
                Self::Domain => None,
            }
        }
    }

    #[tokio::test]
    async fn retired_login_response_after_switch_is_dropped_and_isolated() {
        let mut server = Server::new_async().await;
        let mock = server
            .mock("GET", "/collections/v2")
            .with_status(200)
            .with_body(r#"{"collections":[]}"#)
            .expect(1)
            .create_async()
            .await;

        let storage = MemoryStorage::default();
        let store = LoginStore::new(
            test_client(),
            "ente://passkey".into(),
            Box::new(storage.clone()),
        );
        let key_a = SecretKey::generate();
        let key_b = SecretKey::generate();
        let login_a = seed_login(
            &store,
            &server.url(),
            101,
            "a@example.org",
            &key_a,
            b"tok-a",
        );
        let login_b = seed_login(
            &store,
            &server.url(),
            202,
            "b@example.org",
            &key_b,
            b"tok-b",
        );
        store.select(login_a).unwrap();

        let (session_a, lease_a) = store
            .open_session(login_a, &http::CancelToken::new())
            .unwrap();
        let fetched_notify = Arc::new(tokio::sync::Notify::new());
        let release_notify = Arc::new(tokio::sync::Notify::new());

        let store_bg = Arc::clone(&store);
        let fetched_bg = Arc::clone(&fetched_notify);
        let release_bg = Arc::clone(&release_notify);
        let a_commits = Arc::new(Mutex::new(Vec::<String>::new()));
        let b_commits = Arc::new(Mutex::new(Vec::<String>::new()));
        let a_commits_bg = Arc::clone(&a_commits);

        let task_a = tokio::spawn(async move {
            let body = session_a
                .api
                .get("/collections/v2")
                .send()
                .await
                .unwrap()
                .error_for_code()
                .await
                .unwrap()
                .text()
                .await
                .unwrap();
            fetched_bg.notify_one();
            release_bg.notified().await;
            store_bg.commit_if_live(&lease_a, || {
                a_commits_bg.lock().unwrap().push(body);
            })
        });

        fetched_notify.notified().await;
        // Retire A and switch to B while A's response is paused before commit.
        store.logout(login_a).unwrap();
        store.select(login_b).unwrap();
        release_notify.notify_one();

        let result = task_a.await.unwrap();
        assert!(matches!(result, Err(Error::Cancelled)));
        assert!(a_commits.lock().unwrap().is_empty());
        assert!(b_commits.lock().unwrap().is_empty());

        let snapshot = store.snapshot().unwrap();
        assert_eq!(snapshot.selected, Some(login_b));
        assert_eq!(snapshot.logins.len(), 1);
        assert_eq!(snapshot.logins[0].id, login_b);
        mock.assert_async().await;
    }

    #[tokio::test]
    async fn active_unselected_login_commits_while_another_is_selected() {
        let mut server = Server::new_async().await;
        let mock = server
            .mock("GET", "/collections/v2")
            .with_status(200)
            .with_body("payload-a")
            .expect(1)
            .create_async()
            .await;

        let storage = MemoryStorage::default();
        let store = LoginStore::new(test_client(), "ente://passkey".into(), Box::new(storage));
        let key_a = SecretKey::generate();
        let key_b = SecretKey::generate();
        let login_a = seed_login(
            &store,
            &server.url(),
            101,
            "a@example.org",
            &key_a,
            b"tok-a",
        );
        let login_b = seed_login(
            &store,
            &server.url(),
            202,
            "b@example.org",
            &key_b,
            b"tok-b",
        );
        assert_eq!(store.snapshot().unwrap().selected, Some(login_b));

        // Login A is active but NOT selected; B is selected.
        let (session_a, lease_a) = store
            .open_session(login_a, &http::CancelToken::new())
            .unwrap();
        assert_eq!(lease_a.login_id(), login_a);
        let body = session_a
            .api
            .get("/collections/v2")
            .send()
            .await
            .unwrap()
            .error_for_code()
            .await
            .unwrap()
            .text()
            .await
            .unwrap();

        let committed = store
            .commit_if_live(&lease_a, || format!("committed:{body}"))
            .unwrap();
        assert_eq!(committed, "committed:payload-a");
        assert_eq!(store.snapshot().unwrap().selected, Some(login_b));
        mock.assert_async().await;
    }

    #[tokio::test]
    async fn non_accounts_product_401_pauses_matching_credential_and_reader_stays_readonly() {
        let mut server = Server::new_async().await;
        let uncoded_401 = server
            .mock("GET", "/collections/v2")
            .with_status(401)
            .with_body("<html>proxy unauthorized</html>")
            .expect(1)
            .create_async()
            .await;
        let coded_401 = server
            .mock("GET", "/collections/v2/diff")
            .with_status(401)
            .with_body(r#"{"code":"AUTH_TOKEN_INVALID","message":"invalid token"}"#)
            .expect(1)
            .create_async()
            .await;
        let reader_401 = server
            .mock("GET", "/users/sessions")
            .with_status(401)
            .with_body(r#"{"code":"AUTH_TOKEN_INVALID","message":"invalid token"}"#)
            .expect(1)
            .create_async()
            .await;

        let storage = MemoryStorage::default();
        let store = LoginStore::new(
            test_client(),
            "ente://passkey".into(),
            Box::new(storage.clone()),
        );
        let key_a = SecretKey::generate();
        let key_b = SecretKey::generate();
        let login_a = seed_login(
            &store,
            &server.url(),
            101,
            "a@example.org",
            &key_a,
            b"tok-a",
        );
        let login_b = seed_login(
            &store,
            &server.url(),
            202,
            "b@example.org",
            &key_b,
            b"tok-b",
        );

        // Reader hitting 401 AUTH_TOKEN_INVALID must remain strictly read-only.
        let reader = Reader::new(test_client(), Box::new(storage.clone()));
        assert!(matches!(
            reader.devices(login_b).await,
            Err(Error::Auth(crate::Error::SessionInvalid))
        ));
        assert!(
            !store
                .snapshot()
                .unwrap()
                .logins
                .iter()
                .find(|l| l.id == login_b)
                .unwrap()
                .paused
        );

        let (session_a, lease_a) = store
            .open_session(login_a, &http::CancelToken::new())
            .unwrap();

        // Domain error and uncoded HTTP 401 must NOT pause login A.
        assert!(
            !store
                .record_confirmed_auth_rejection(&lease_a, &ProductError::Domain)
                .unwrap()
        );
        let plain_err = ProductError::Http(
            session_a
                .api
                .get("/collections/v2")
                .send()
                .await
                .unwrap()
                .error_for_code()
                .await
                .unwrap_err(),
        );
        assert!(
            !store
                .record_confirmed_auth_rejection(&lease_a, &plain_err)
                .unwrap()
        );
        assert!(
            !store
                .snapshot()
                .unwrap()
                .logins
                .iter()
                .find(|l| l.id == login_a)
                .unwrap()
                .paused
        );

        // Confirmed product 401 AUTH_TOKEN_INVALID MUST pause login A and block commits.
        let coded_err = ProductError::Http(
            session_a
                .api
                .get("/collections/v2/diff")
                .send()
                .await
                .unwrap()
                .error_for_code()
                .await
                .unwrap_err(),
        );
        assert!(
            store
                .record_confirmed_auth_rejection(&lease_a, &coded_err)
                .unwrap()
        );

        let snapshot = store.snapshot().unwrap();
        assert!(
            snapshot
                .logins
                .iter()
                .find(|l| l.id == login_a)
                .unwrap()
                .paused
        );
        assert!(
            !snapshot
                .logins
                .iter()
                .find(|l| l.id == login_b)
                .unwrap()
                .paused
        );
        assert!(matches!(
            store.commit_if_live(&lease_a, || ()),
            Err(Error::Auth(crate::Error::SessionInvalid))
        ));
        assert!(matches!(
            store.open_session(login_a, &http::CancelToken::new()),
            Err(Error::Auth(crate::Error::SessionInvalid))
        ));

        uncoded_401.assert_async().await;
        coded_401.assert_async().await;
        reader_401.assert_async().await;
    }

    #[tokio::test]
    async fn reauthentication_mid_write_returns_outcome_unknown() {
        let mut server = Server::new_async().await;
        let mock = server
            .mock("POST", "/files")
            .with_status(200)
            .with_body(r#"{"id":999}"#)
            .expect(1)
            .create_async()
            .await;

        let storage = MemoryStorage::default();
        let store = LoginStore::new(test_client(), "ente://passkey".into(), Box::new(storage));
        let key_a = SecretKey::generate();
        let login_a = seed_login(
            &store,
            &server.url(),
            101,
            "a@example.org",
            &key_a,
            b"tok-1",
        );

        let (session_a, lease_a) = store
            .open_session(login_a, &http::CancelToken::new())
            .unwrap();
        let old_credential_id = lease_a.credential_id();

        // Simulate remote write succeeding on server.
        session_a
            .api
            .post("/files")
            .send()
            .await
            .unwrap()
            .error_for_code()
            .await
            .unwrap();

        // Re-authenticate login A mid-write, minting a new credential_id.
        let refreshed = make_credentials(&server.url(), 101, "a@example.org", &key_a, b"tok-2");
        store
            .access(|index, writer| {
                let _ = store.publish(
                    index,
                    writer,
                    &refreshed,
                    Target::Login {
                        id: login_a,
                        credential_id: old_credential_id,
                    },
                )?;
                Ok(())
            })
            .unwrap();

        // Post-check MUST return OutcomeUnknown rather than Cancelled and NOT run commit.
        let ran = AtomicBool::new(false);
        let outcome = store
            .commit_write_if_live(&lease_a, || {
                ran.store(true, Ordering::SeqCst);
                999_i64
            })
            .unwrap();
        assert_eq!(outcome, WriteCommit::OutcomeUnknown);
        assert!(!ran.load(Ordering::SeqCst));

        // Fresh lease after re-auth commits normally, and retiring mid-write also yields OutcomeUnknown.
        let (_session_new, lease_new) = store
            .open_session(login_a, &http::CancelToken::new())
            .unwrap();
        assert_ne!(lease_new.credential_id(), old_credential_id);
        let committed = store.commit_write_if_live(&lease_new, || 42_i64).unwrap();
        assert_eq!(committed, WriteCommit::Committed(42));

        store.logout(login_a).unwrap();
        let after_logout = store.commit_write_if_live(&lease_new, || 42_i64).unwrap();
        assert_eq!(after_logout, WriteCommit::OutcomeUnknown);
        mock.assert_async().await;
    }

    #[tokio::test]
    async fn cancellation_and_logout_interrupt_background_retry_sleep_immediately() {
        let mut server = Server::new_async().await;
        let mock = server
            .mock("GET", "/files/download/v3/1")
            .with_status(500)
            .expect(2)
            .create_async()
            .await;

        let storage = MemoryStorage::default();
        let store = LoginStore::new(test_client(), "ente://passkey".into(), Box::new(storage));
        let key_a = SecretKey::generate();
        let key_b = SecretKey::generate();
        let login_a = seed_login(
            &store,
            &server.url(),
            101,
            "a@example.org",
            &key_a,
            b"tok-a",
        );
        let login_b = seed_login(
            &store,
            &server.url(),
            202,
            "b@example.org",
            &key_b,
            b"tok-b",
        );

        // 1. Caller cancellation interrupts RetryProfile::Background (10s initial delay) immediately.
        let caller_cancel = http::CancelToken::new();
        let (session_a, _lease_a) = store.open_session(login_a, &caller_cancel).unwrap();
        let entered = Arc::new(tokio::sync::Notify::new());
        let entered_trigger = Arc::clone(&entered);
        let cancel_trigger = caller_cancel.clone();
        let trigger = tokio::spawn(async move {
            entered_trigger.notified().await;
            tokio::time::sleep(Duration::from_millis(25)).await;
            cancel_trigger.cancel();
        });

        let attempts = Arc::new(AtomicUsize::new(0));
        let start = Instant::now();
        let api_a = &session_a.api;
        let err = api_a
            .retry_with_profile(http::RetryProfile::Background, || {
                let attempts = Arc::clone(&attempts);
                let entered = Arc::clone(&entered);
                async move {
                    attempts.fetch_add(1, Ordering::SeqCst);
                    let result = async {
                        api_a
                            .get("/files/download/v3/1")
                            .send()
                            .await?
                            .error_for_status()?
                            .text()
                            .await
                    }
                    .await;
                    entered.notify_one();
                    result
                }
            })
            .await
            .unwrap_err();
        trigger.await.unwrap();
        assert!(err.is_cancelled());
        assert_eq!(attempts.load(Ordering::SeqCst), 1);
        assert!(start.elapsed() < Duration::from_secs(2));

        // 2. Logout of login A interrupts A's background retry sleep without cancelling B.
        let shared_caller_cancel = http::CancelToken::new();
        let (session_a2, _) = store.open_session(login_a, &shared_caller_cancel).unwrap();
        let (session_b, _) = store.open_session(login_b, &shared_caller_cancel).unwrap();
        let entered2 = Arc::new(tokio::sync::Notify::new());
        let entered2_trigger = Arc::clone(&entered2);
        let store_logout = Arc::clone(&store);
        let logout_trigger = tokio::spawn(async move {
            entered2_trigger.notified().await;
            tokio::time::sleep(Duration::from_millis(25)).await;
            store_logout.logout(login_a).unwrap();
        });

        let start2 = Instant::now();
        let api_a2 = &session_a2.api;
        let err2 = api_a2
            .retry_with_profile(http::RetryProfile::Background, || {
                let entered2 = Arc::clone(&entered2);
                async move {
                    let result = async {
                        api_a2
                            .get("/files/download/v3/1")
                            .send()
                            .await?
                            .error_for_status()?
                            .text()
                            .await
                    }
                    .await;
                    entered2.notify_one();
                    result
                }
            })
            .await
            .unwrap_err();
        logout_trigger.await.unwrap();
        assert!(err2.is_cancelled());
        assert!(start2.elapsed() < Duration::from_secs(2));
        assert!(!shared_caller_cancel.is_cancelled());
        assert!(
            !session_b
                .api
                .cancel_token()
                .is_some_and(http::CancelToken::is_cancelled)
        );
        mock.assert_async().await;
    }
}
