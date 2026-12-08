//! Durable storage for one channel, done in Rust because Dart cannot sync a
//! directory: the core's records and the message history.
//!
//! Every write returns only once it would survive a power cut (file synced,
//! renamed, directory synced; `F_FULLFSYNC` on Apple platforms), so a host
//! may answer `persist_done(ok: true)` as soon as `write_record` returns.
//! The calls do blocking I/O and run on flutter_rust_bridge's worker pool.

use std::path::Path;

use flutter_rust_bridge::frb;

use crate::api::error::MkError;
use crate::api::member::RecordKey;
use crate::api::types::{MessageId, OutboxState, OutboxStateKind};
use crate::convert::{fixed, id_from, id_to};
use crate::durable::{ChannelDir, StdFs};

/// History entries kept per channel; older ones are dropped.
const HISTORY_ENTRIES_KEPT: u32 = crate::durable::HISTORY_LIMIT as u32;

fn io_err(e: std::io::Error) -> MkError {
    MkError {
        code: "Storage".into(),
        detail: format!("{:?}", e.kind()),
    }
}

/// A stored record.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StoredRecord {
    pub key: RecordKey,
    pub value: Vec<u8>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HistoryKind {
    /// A channel packet heard: `payload`, `received`. Give it back with
    /// `Member.replay_heard`.
    Heard,
    /// One of this member's messages queued: `message`, `sender_ts`, `text`.
    /// Give it back with `Member.replay_own`.
    Own,
    /// One of this member's messages changed: `message`, `state`.
    State,
}

/// One message history entry. Only the fields of `kind` are set.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HistoryEntry {
    pub kind: HistoryKind,
    pub payload: Option<Vec<u8>>,
    pub received: Option<u32>,
    pub message: Option<MessageId>,
    pub sender_ts: Option<u32>,
    pub text: Option<String>,
    pub state: Option<OutboxState>,
}

const ENTRY_VERSION: u8 = 1;

fn put_id(w: &mut Vec<u8>, id: &MessageId) -> Result<(), MkError> {
    let id = id_from(id)?;
    w.extend_from_slice(&id.sender_prefix);
    w.extend_from_slice(&id.sender_epoch.to_le_bytes());
    w.extend_from_slice(&id.sequence.to_le_bytes());
    w.extend_from_slice(&id.digest);
    Ok(())
}

fn need<T>(v: Option<T>) -> Result<T, MkError> {
    v.ok_or_else(|| MkError::argument("history entry is missing a field"))
}

fn state_code(k: OutboxStateKind) -> u8 {
    match k {
        OutboxStateKind::Queued => 0,
        OutboxStateKind::Sent => 1,
        OutboxStateKind::Waiting => 2,
        OutboxStateKind::Checking => 3,
        OutboxStateKind::Held => 4,
        OutboxStateKind::Stored => 5,
        OutboxStateKind::Retired => 6,
        OutboxStateKind::Discarded => 7,
    }
}

fn state_kind(c: u8) -> Option<OutboxStateKind> {
    Some(match c {
        0 => OutboxStateKind::Queued,
        1 => OutboxStateKind::Sent,
        2 => OutboxStateKind::Waiting,
        3 => OutboxStateKind::Checking,
        4 => OutboxStateKind::Held,
        5 => OutboxStateKind::Stored,
        6 => OutboxStateKind::Retired,
        7 => OutboxStateKind::Discarded,
        _ => return None,
    })
}

fn encode(e: &HistoryEntry) -> Result<Vec<u8>, MkError> {
    let mut w = vec![ENTRY_VERSION];
    match e.kind {
        HistoryKind::Heard => {
            let payload = need(e.payload.as_ref())?;
            w.push(1);
            w.extend_from_slice(&need(e.received)?.to_le_bytes());
            w.extend_from_slice(payload);
        }
        HistoryKind::Own => {
            w.push(2);
            put_id(&mut w, need(e.message.as_ref())?)?;
            w.extend_from_slice(&need(e.sender_ts)?.to_le_bytes());
            w.extend_from_slice(need(e.text.as_ref())?.as_bytes());
        }
        HistoryKind::State => {
            w.push(3);
            put_id(&mut w, need(e.message.as_ref())?)?;
            let s = need(e.state)?;
            w.push(state_code(s.kind));
            w.push(s.stored_depots);
            w.push(u8::from(s.expired));
        }
    }
    Ok(w)
}

fn read_id(b: &[u8]) -> Option<MessageId> {
    let b: &[u8; 18] = b.get(..18)?.try_into().ok()?;
    Some(id_to(&meshkeep_core::message::MessageId {
        sender_prefix: [b[0], b[1], b[2], b[3]],
        sender_epoch: u16::from_le_bytes([b[4], b[5]]),
        sequence: u32::from_le_bytes([b[6], b[7], b[8], b[9]]),
        digest: b[10..18].try_into().ok()?,
    }))
}

fn empty(kind: HistoryKind) -> HistoryEntry {
    HistoryEntry {
        kind,
        payload: None,
        received: None,
        message: None,
        sender_ts: None,
        text: None,
        state: None,
    }
}

/// An entry this version wrote, or none (newer or damaged entries are
/// skipped).
fn decode(b: &[u8]) -> Option<HistoryEntry> {
    if b.first() != Some(&ENTRY_VERSION) {
        return None;
    }
    let kind = *b.get(1)?;
    let body = &b[2..];
    match kind {
        1 => Some(HistoryEntry {
            received: Some(u32::from_le_bytes(body.get(..4)?.try_into().ok()?)),
            payload: Some(body.get(4..)?.to_vec()),
            ..empty(HistoryKind::Heard)
        }),
        2 => Some(HistoryEntry {
            message: Some(read_id(body)?),
            sender_ts: Some(u32::from_le_bytes(body.get(18..22)?.try_into().ok()?)),
            text: Some(String::from_utf8(body.get(22..)?.to_vec()).ok()?),
            ..empty(HistoryKind::Own)
        }),
        3 => {
            let s = body.get(18..21)?;
            Some(HistoryEntry {
                message: Some(read_id(body)?),
                state: Some(OutboxState {
                    kind: state_kind(s[0])?,
                    stored_depots: s[1],
                    expired: s[2] != 0,
                }),
                ..empty(HistoryKind::State)
            })
        }
        _ => None,
    }
}

/// One channel's storage directory, for one radio identity.
#[frb(opaque)]
pub struct ChannelStore {
    dir: ChannelDir<StdFs>,
}

impl ChannelStore {
    /// Opens the directory at `path`, creating it and its parents durably.
    pub fn open(path: String) -> Result<ChannelStore, MkError> {
        Ok(ChannelStore {
            dir: ChannelDir::open(StdFs, Path::new(&path)).map_err(io_err)?,
        })
    }

    /// Every stored record.
    pub fn load_records(&self) -> Result<Vec<StoredRecord>, MkError> {
        Ok(self
            .dir
            .load_records()
            .map_err(io_err)?
            .into_iter()
            .map(|(class, id, value)| StoredRecord {
                key: RecordKey { class, id },
                value,
            })
            .collect())
    }

    /// Stores `value` under `key`, durably, before returning; an empty value
    /// deletes the record.
    pub fn write_record(&mut self, key: RecordKey, value: Vec<u8>) -> Result<(), MkError> {
        let id: [u8; 16] = fixed(&key.id, "record key id must be 16 bytes")?;
        self.dir
            .write_record(key.class, &id, &value)
            .map_err(io_err)
    }

    /// Appends one history entry, durably, before returning.
    pub fn append_history(&mut self, entry: HistoryEntry) -> Result<(), MkError> {
        let body = encode(&entry)?;
        self.dir.append_history(&body).map_err(io_err)
    }

    /// The history, oldest first, at most `HISTORY_ENTRIES_KEPT` entries.
    pub fn load_history(&self) -> Result<Vec<HistoryEntry>, MkError> {
        Ok(self
            .dir
            .load_history()
            .map_err(io_err)?
            .iter()
            .filter_map(|b| decode(b))
            .collect())
    }
}

/// History entries kept per channel.
#[frb(sync)]
pub fn history_entries_kept() -> u32 {
    HISTORY_ENTRIES_KEPT
}

#[cfg(test)]
mod tests {
    use super::*;

    fn id() -> MessageId {
        MessageId {
            sender_prefix: vec![1, 2, 3, 4],
            sender_epoch: 0x0506,
            sequence: 7,
            digest: vec![8; 8],
        }
    }

    #[test]
    fn entries_round_trip() {
        let es = [
            HistoryEntry {
                payload: Some(vec![9; 40]),
                received: Some(1_767_300_000),
                ..empty(HistoryKind::Heard)
            },
            HistoryEntry {
                message: Some(id()),
                sender_ts: Some(1_767_300_001),
                text: Some("Water at 12".into()),
                ..empty(HistoryKind::Own)
            },
            HistoryEntry {
                message: Some(id()),
                state: Some(OutboxState {
                    kind: OutboxStateKind::Stored,
                    stored_depots: 2,
                    expired: false,
                }),
                ..empty(HistoryKind::State)
            },
        ];
        for e in es {
            assert_eq!(decode(&encode(&e).unwrap()), Some(e));
        }
        assert_eq!(decode(&[2, 1, 0, 0, 0, 0]), None, "newer version skipped");
    }
}
