uniffi::setup_scaffolding!("photos_lab_unstable");
accounts::uniffi_reexport_scaffolding!();
local_media_unstable::uniffi_reexport_scaffolding!();

use std::sync::{Arc, Once};

static PANIC_HOOK: Once = Once::new();

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum PhotosLabError {
    #[error("Account store error")]
    AccountStore,
}

/// Installs an app-local panic hook that aborts directly on the panicking thread
/// so native crash handlers capture symbolicated Rust frames with zero panic text
/// crossing the UniFFI boundary.
#[uniffi::export]
pub fn install_abort_panic_hook() {
    PANIC_HOOK.call_once(|| {
        std::panic::set_hook(Box::new(|_| {
            std::process::abort();
        }));
    });
}

/// Cross-component binding entry proving `accounts::RustLoginStore` can be shared
/// in-process inside the single Photos Lab native binary.
#[uniffi::export]
pub fn selected_login_id(
    store: Arc<accounts::RustLoginStore>,
) -> Result<Option<String>, PhotosLabError> {
    let snapshot = store
        .inner()
        .snapshot()
        .map_err(|_| PhotosLabError::AccountStore)?;
    Ok(snapshot.selected.map(|id| id.to_string()))
}
