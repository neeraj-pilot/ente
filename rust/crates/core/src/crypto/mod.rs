#[cfg(feature = "full")]
mod error;
#[cfg(feature = "full")]
mod keypair;
#[cfg(feature = "full")]
mod secret;
#[cfg(feature = "full")]
mod types;

#[cfg(feature = "full")]
pub mod aead;
#[cfg(feature = "full")]
pub mod argon;
#[cfg(feature = "full")]
pub mod blob;
#[cfg(feature = "full")]
pub mod hash;
pub mod hpke;
#[cfg(feature = "full")]
pub mod kdf;
#[cfg(feature = "full")]
pub mod sealed;
#[cfg(feature = "full")]
pub mod secretbox;
#[cfg(feature = "full")]
pub mod stream;

#[cfg(feature = "full")]
pub use error::{Error, Result};
#[cfg(feature = "full")]
pub use secret::{SecretString, SecretVec};
#[cfg(feature = "full")]
pub(crate) use types::fill_random;
#[cfg(feature = "full")]
pub use types::{Header, Key, Nonce, PublicKey, Salt, SecretKey, random_bytes};
