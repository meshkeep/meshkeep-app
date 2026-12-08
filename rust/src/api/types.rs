//! Plain value types shared by the other modules.
//!
//! Byte strings of fixed size (depot IDs, prefixes, digests) are `Vec<u8>`
//! of that size; a wrong size is an `Argument` error. Rust enums that carry
//! data are mapped to a plain kind enum plus fields, so the Dart side needs
//! no code generation beyond flutter_rust_bridge's own.

/// Identity of a message: sender prefix (4 bytes), sender epoch, sequence
/// and digest (8 bytes).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MessageId {
    pub sender_prefix: Vec<u8>,
    pub sender_epoch: u16,
    pub sequence: u32,
    pub digest: Vec<u8>,
}

/// A stream: sender prefix (4 bytes) and sender epoch.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StreamKey {
    pub sender_prefix: Vec<u8>,
    pub sender_epoch: u16,
}

/// A sender's counter for one channel. Persist it whenever the outbox
/// reports `PersistStream`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SenderStream {
    pub epoch: u16,
    pub next_sequence: u32,
}

/// A depot's store epoch, as confirmed by member sync.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DepotEpoch {
    /// 4 bytes.
    pub depot: Vec<u8>,
    pub epoch: u16,
}

/// What the outbox takes from the invite.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct InviteTerms {
    /// Pinned depots, 4 bytes each; at most 8 are kept.
    pub depots: Vec<Vec<u8>>,
    /// Validity window, Unix seconds, both ends included.
    pub valid_from: u32,
    pub valid_until: u32,
    /// Region key (16 bytes) for scoped floods; none floods unscoped.
    pub region_key: Option<Vec<u8>>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OutboxStateKind {
    Queued,
    Sent,
    Waiting,
    Checking,
    Held,
    Stored,
    Retired,
    Discarded,
}

/// A message's state as the user sees it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct OutboxState {
    pub kind: OutboxStateKind,
    /// For `Stored`: the fewest pinned depots holding any piece.
    pub stored_depots: u8,
    /// For `Retired`: every recorded depot evicted it first.
    pub expired: bool,
}
