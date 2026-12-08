//! Channel keys, derived from the channel secret.

use flutter_rust_bridge::frb;
use meshkeep_core::keys::{ChannelSecret, MemberKeys};

use crate::api::error::MkError;
use crate::convert::fixed;

/// A member's keys for one channel. The keys stay on the Rust side.
#[frb(opaque)]
pub struct ChannelKeys {
    pub(crate) keys: MemberKeys,
}

impl ChannelKeys {
    /// Derives the keys from a 16-byte channel secret.
    #[frb(sync)]
    pub fn from_secret(secret: Vec<u8>) -> Result<ChannelKeys, MkError> {
        let s = ChannelSecret(fixed(&secret, "secret must be 16 bytes")?);
        Ok(ChannelKeys {
            keys: MemberKeys::derive(&s),
        })
    }

    /// The channel hash: the first byte of every channel packet.
    #[frb(sync, getter)]
    pub fn channel_hash(&self) -> u8 {
        self.keys.channel_hash
    }
}

/// The channel hash of a 16-byte secret.
#[frb(sync)]
pub fn channel_hash(secret: Vec<u8>) -> Result<u8, MkError> {
    let s = ChannelSecret(fixed(&secret, "secret must be 16 bytes")?);
    Ok(meshkeep_core::channel_hash(&s))
}
