mod error;
#[cfg(feature = "full")]
mod keypair;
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

pub use error::{Error, Result};
pub use secret::{SecretString, SecretVec};
#[cfg(feature = "full")]
pub use types::{Header, Key, Nonce, PublicKey, Salt, SecretKey, random_bytes};

pub(crate) fn fill_random(buf: &mut [u8]) {
    #[expect(
        clippy::expect_used,
        reason = "Stop if the OS cannot supply cryptographic randomness"
    )]
    getrandom::fill(buf).expect("failed to generate random bytes");
}
