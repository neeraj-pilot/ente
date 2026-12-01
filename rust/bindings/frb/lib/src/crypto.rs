use ente_core::crypto::Key;
use flutter_rust_bridge::frb;

#[frb(sync)]
pub fn generate_key() -> Vec<u8> {
    Key::generate().as_bytes().to_vec()
}
