//! Durable storage for one channel, done in Rust because Dart cannot sync a
//! directory: the core's records and the message history.
//!
//! Every write returns only once it would survive a power cut (file synced,
//! renamed, directory synced; `F_FULLFSYNC` on Apple platforms), so a host
//! may answer `persist_done(ok: true)` as soon as `write_record` returns.
//! The calls do blocking I/O and run on flutter_rust_bridge's worker pool.

use std::collections::{BTreeMap, BTreeSet};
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
    /// A message received from the radio's journal: `message`, `sender_ts`,
    /// `text`, `received`.
    Message,
}

/// One channel the radio holds, as the stored cursor records it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RadioChannelRecord {
    pub hash: u8,
    pub name: String,
}

/// One radio's durable journal cursor and cached channel list, stored beside
/// the radio channel's history.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RadioCursorRecord {
    pub journal_id: u32,
    pub next_sequence: u32,
    pub list_known: bool,
    pub channels: Vec<RadioChannelRecord>,
}

/// A cursor and the channel history committed up to it, read atomically.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RadioSnapshotRecord {
    pub cursor: Option<RadioCursorRecord>,
    pub history: Vec<HistoryEntry>,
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
    /// For a radio `Queued` message: its 12-byte client reference, so own
    /// sends stay recognisable after a restart.
    pub reference: Option<Vec<u8>>,
}

const ENTRY_VERSION: u8 = 2;
const ENTRY_VERSION_OLD: u8 = 1;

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
            let reference = e.reference.as_deref().unwrap_or(&[]);
            if reference.len() > u8::MAX as usize {
                return Err(MkError::argument("reference too long"));
            }
            w.push(reference.len() as u8);
            w.extend_from_slice(reference);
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
        HistoryKind::Message => {
            w.push(4);
            put_id(&mut w, need(e.message.as_ref())?)?;
            w.extend_from_slice(&need(e.sender_ts)?.to_le_bytes());
            w.extend_from_slice(&need(e.received)?.to_le_bytes());
            w.extend_from_slice(need(e.text.as_ref())?.as_bytes());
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
        reference: None,
    }
}

/// An entry this version wrote (or version 1 wrote), or none when newer or
/// damaged.
fn decode(b: &[u8]) -> Option<HistoryEntry> {
    let version = *b.first()?;
    if version != ENTRY_VERSION && version != ENTRY_VERSION_OLD {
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
        2 => {
            let sender_ts = u32::from_le_bytes(body.get(18..22)?.try_into().ok()?);
            if version == ENTRY_VERSION_OLD {
                return Some(HistoryEntry {
                    message: Some(read_id(body)?),
                    sender_ts: Some(sender_ts),
                    text: Some(String::from_utf8(body.get(22..)?.to_vec()).ok()?),
                    ..empty(HistoryKind::Own)
                });
            }
            let n = usize::from(*body.get(22)?);
            let reference = body.get(23..23 + n)?.to_vec();
            let text = body.get(23 + n..)?.to_vec();
            Some(HistoryEntry {
                message: Some(read_id(body)?),
                sender_ts: Some(sender_ts),
                reference: (!reference.is_empty()).then_some(reference),
                text: Some(String::from_utf8(text).ok()?),
                ..empty(HistoryKind::Own)
            })
        }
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
        4 => Some(HistoryEntry {
            message: Some(read_id(body)?),
            sender_ts: Some(u32::from_le_bytes(body.get(18..22)?.try_into().ok()?)),
            received: Some(u32::from_le_bytes(body.get(22..26)?.try_into().ok()?)),
            text: Some(String::from_utf8(body.get(26..)?.to_vec()).ok()?),
            ..empty(HistoryKind::Message)
        }),
        _ => None,
    }
}

const COMMIT_VERSION: u8 = 2;
const COMMIT_KIND: u8 = 0x80;

pub(crate) fn encode_radio_commit(
    cursor: &RadioCursorRecord,
    channel: Option<u8>,
    effects: &[HistoryEntry],
) -> Result<Vec<u8>, MkError> {
    let mut w = vec![COMMIT_VERSION, COMMIT_KIND];
    w.extend_from_slice(&cursor.journal_id.to_le_bytes());
    w.extend_from_slice(&cursor.next_sequence.to_le_bytes());
    w.push(u8::from(cursor.list_known));
    let n = cursor.channels.len().min(u16::MAX as usize);
    w.extend_from_slice(&(n as u16).to_le_bytes());
    for c in &cursor.channels[..n] {
        w.push(c.hash);
        let name = c.name.as_bytes();
        let name = &name[..name.len().min(u16::MAX as usize)];
        w.extend_from_slice(&(name.len() as u16).to_le_bytes());
        w.extend_from_slice(name);
    }
    match channel {
        Some(ch) => {
            w.push(1);
            w.push(ch);
        }
        None => w.push(0),
    }
    let ne = effects.len().min(u16::MAX as usize);
    w.extend_from_slice(&(ne as u16).to_le_bytes());
    for e in &effects[..ne] {
        let b = encode(e)?;
        let n = b.len().min(u16::MAX as usize);
        w.extend_from_slice(&(n as u16).to_le_bytes());
        w.extend_from_slice(&b[..n]);
    }
    Ok(w)
}

type DecodedCommit = (RadioCursorRecord, Option<u8>, Vec<HistoryEntry>);

fn decode_radio_commit(b: &[u8]) -> Option<DecodedCommit> {
    if b.first() != Some(&COMMIT_VERSION) || b.get(1) != Some(&COMMIT_KIND) {
        return None;
    }
    let mut at = 2;
    let take = |at: &mut usize, n: usize| -> Option<&[u8]> {
        let s = b.get(*at..*at + n)?;
        *at += n;
        Some(s)
    };
    let journal_id = u32::from_le_bytes(take(&mut at, 4)?.try_into().ok()?);
    let next_sequence = u32::from_le_bytes(take(&mut at, 4)?.try_into().ok()?);
    let list_known = *take(&mut at, 1)?.first()? != 0;
    let nc = usize::from(u16::from_le_bytes(take(&mut at, 2)?.try_into().ok()?));
    let mut channels = Vec::with_capacity(nc);
    for _ in 0..nc {
        let hash = *take(&mut at, 1)?.first()?;
        let len = usize::from(u16::from_le_bytes(take(&mut at, 2)?.try_into().ok()?));
        let name = String::from_utf8(take(&mut at, len)?.to_vec()).ok()?;
        channels.push(RadioChannelRecord { hash, name });
    }
    let has_channel = *take(&mut at, 1)?.first()? != 0;
    let channel = if has_channel {
        Some(*take(&mut at, 1)?.first()?)
    } else {
        None
    };
    let ne = usize::from(u16::from_le_bytes(take(&mut at, 2)?.try_into().ok()?));
    let mut effects = Vec::with_capacity(ne);
    for _ in 0..ne {
        let len = usize::from(u16::from_le_bytes(take(&mut at, 2)?.try_into().ok()?));
        let raw = take(&mut at, len)?;
        effects.push(decode(raw)?);
    }
    if at != b.len() {
        return None;
    }
    Some((
        RadioCursorRecord {
            journal_id,
            next_sequence,
            list_known,
            channels,
        },
        channel,
        effects,
    ))
}

/// Compacts a radio log: newest `HISTORY_ENTRIES_KEPT` history effects per
/// channel, and only the latest effect-free cursor commit. Every commit's
/// cursor stays with the effects it came with.
pub(crate) fn compact_radio_entries(entries: Vec<Vec<u8>>) -> Vec<Vec<u8>> {
    let decoded: Vec<Option<DecodedCommit>> =
        entries.iter().map(|b| decode_radio_commit(b)).collect();
    let mut keep = vec![true; entries.len()];
    let mut last_no_effects: Option<usize> = None;
    for (i, d) in decoded.iter().enumerate() {
        if let Some((_, _, effects)) = d {
            if effects.is_empty() {
                if let Some(prev) = last_no_effects {
                    keep[prev] = false;
                }
                last_no_effects = Some(i);
            }
        }
    }
    // Channels the latest cursor no longer lists are gone from the radio.
    let live: Option<BTreeSet<u8>> = decoded
        .iter()
        .rev()
        .find_map(|d| d.as_ref().map(|(c, _, _)| c))
        .and_then(|c| {
            c.list_known
                .then(|| c.channels.iter().map(|x| x.hash).collect())
        });
    if let Some(live) = live {
        for (i, d) in decoded.iter().enumerate() {
            if let Some((_, Some(ch), effects)) = d {
                if !effects.is_empty() && !live.contains(ch) {
                    keep[i] = false;
                }
            }
        }
    }
    let limit = HISTORY_ENTRIES_KEPT as usize;
    let mut counts: BTreeMap<u8, usize> = BTreeMap::new();
    for i in (0..entries.len()).rev() {
        if !keep[i] {
            continue;
        }
        let Some(Some((_, channel, effects))) = decoded.get(i) else {
            continue;
        };
        if effects.is_empty() {
            continue;
        }
        let Some(ch) = channel else {
            continue;
        };
        let n = counts.entry(*ch).or_default();
        if *n != 0 && *n + effects.len() > limit {
            keep[i] = false;
        } else {
            *n += effects.len();
        }
    }
    entries
        .into_iter()
        .enumerate()
        .filter_map(|(i, b)| keep[i].then_some(b))
        .collect()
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

    /// The latest stored radio cursor, if any.
    pub fn load_radio_cursor(&self) -> Result<Option<RadioCursorRecord>, MkError> {
        let log = self.dir.load_log().map_err(io_err)?;
        for body in log.iter().rev() {
            if let Some((cursor, _, _)) = decode_radio_commit(body) {
                return Ok(Some(cursor));
            }
        }
        Ok(None)
    }

    /// The channel's history from radio commits, oldest first.
    pub fn load_radio_history(&self, channel: u8) -> Result<Vec<HistoryEntry>, MkError> {
        let log = self.dir.load_log().map_err(io_err)?;
        let mut out = Vec::new();
        for body in &log {
            if let Some((_, Some(ch), effects)) = decode_radio_commit(body) {
                if ch == channel {
                    out.extend(effects);
                }
            }
        }
        let drop = out.len().saturating_sub(HISTORY_ENTRIES_KEPT as usize);
        out.drain(..drop);
        Ok(out)
    }

    /// The cursor and the channel's history read from one log snapshot.
    pub fn load_radio_snapshot(&self, channel: u8) -> Result<RadioSnapshotRecord, MkError> {
        let log = self.dir.load_log().map_err(io_err)?;
        let mut cursor = None;
        let mut history = Vec::new();
        for body in &log {
            if let Some((c, ch, effects)) = decode_radio_commit(body) {
                cursor = Some(c);
                if let Some(ch) = ch {
                    if ch == channel {
                        history.extend(effects);
                    }
                }
            }
        }
        let drop = history.len().saturating_sub(HISTORY_ENTRIES_KEPT as usize);
        history.drain(..drop);
        Ok(RadioSnapshotRecord { cursor, history })
    }

    /// Stores `cursor` and the channel's `effects` in one durable log entry:
    /// a crash leaves both or neither.
    pub fn commit_radio(
        &mut self,
        cursor: RadioCursorRecord,
        channel: Option<u8>,
        effects: Vec<HistoryEntry>,
    ) -> Result<(), MkError> {
        let body = encode_radio_commit(&cursor, channel, &effects)?;
        let compact_at = 4 * HISTORY_ENTRIES_KEPT as usize;
        self.dir
            .append_entry_with(&body, compact_at, true, compact_radio_entries)
            .map_err(io_err)
    }

    /// Drops every stored history effect of [channel], keeping the cursor
    /// and the other channels' history.
    pub fn prune_radio_channel(&mut self, channel: u8) -> Result<(), MkError> {
        let log = self.dir.load_log().map_err(io_err)?;
        let mut keep = Vec::with_capacity(log.len());
        let mut changed = false;
        for body in log {
            if let Some((_, Some(ch), effects)) = decode_radio_commit(&body) {
                if ch == channel && !effects.is_empty() {
                    changed = true;
                    continue;
                }
            }
            keep.push(body);
        }
        if changed {
            self.dir.rewrite_log(keep).map_err(io_err)?;
        }
        Ok(())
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
        let with_ref = HistoryEntry {
            message: Some(id()),
            sender_ts: Some(1_767_300_001),
            reference: Some(vec![7; 12]),
            text: Some("Water at 12".into()),
            ..empty(HistoryKind::Own)
        };
        assert_eq!(decode(&encode(&with_ref).unwrap()), Some(with_ref));
        let mut old = vec![1u8, 2];
        old.extend_from_slice(&[
            1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18,
        ]);
        old.extend_from_slice(&10u32.to_le_bytes());
        old.extend_from_slice(b"old");
        let decoded = decode(&old).unwrap();
        assert_eq!(decoded.reference, None);
        assert_eq!(decoded.text.as_deref(), Some("old"));
        assert_eq!(decode(&[3, 1, 0, 0, 0, 0]), None, "newer version skipped");
    }

    #[test]
    fn radio_commits_round_trip_and_are_skipped_by_history() {
        let cursor = RadioCursorRecord {
            journal_id: 0x1234_5678,
            next_sequence: 9,
            list_known: true,
            channels: vec![RadioChannelRecord {
                hash: 0xa3,
                name: "Reading Half".into(),
            }],
        };
        let effects = vec![HistoryEntry {
            message: Some(id()),
            sender_ts: Some(10),
            received: Some(11),
            text: Some("Water at 12".into()),
            ..empty(HistoryKind::Message)
        }];
        let body = encode_radio_commit(&cursor, Some(0xa3), &effects).unwrap();
        let (c, ch, es) = decode_radio_commit(&body).unwrap();
        assert_eq!(c, cursor);
        assert_eq!(ch, Some(0xa3));
        assert_eq!(es, effects);
        assert_eq!(decode(&body), None);
    }

    #[test]
    fn radio_commit_round_trips_on_disk() {
        let dir = std::env::temp_dir().join(format!("mk-radio-store-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let path = dir.to_string_lossy().to_string();
        let cursor = RadioCursorRecord {
            journal_id: 0x0bad_f00du32,
            next_sequence: 12,
            list_known: true,
            channels: vec![RadioChannelRecord {
                hash: 0xa3,
                name: "Reading Half".into(),
            }],
        };
        let effect = HistoryEntry {
            message: Some(id()),
            sender_ts: Some(100),
            received: Some(101),
            text: Some("Water at 12".into()),
            ..empty(HistoryKind::Message)
        };
        {
            let mut s = ChannelStore::open(path.clone()).unwrap();
            s.commit_radio(cursor.clone(), Some(0xa3), vec![effect.clone()])
                .unwrap();
        }
        let s = ChannelStore::open(path).unwrap();
        assert_eq!(s.load_radio_cursor().unwrap(), Some(cursor.clone()));
        assert_eq!(s.load_radio_history(0xa3).unwrap(), vec![effect.clone()]);
        let snapshot = s.load_radio_snapshot(0xa3).unwrap();
        assert_eq!(snapshot.cursor, Some(cursor));
        assert_eq!(snapshot.history, vec![effect]);
        assert!(s.load_history().unwrap().is_empty());
        let _ = std::fs::remove_dir_all(&dir);
    }

    fn message_entry(n: u32) -> HistoryEntry {
        HistoryEntry {
            message: Some(id()),
            sender_ts: Some(n),
            received: Some(n),
            text: Some(format!("message {n}")),
            ..empty(HistoryKind::Message)
        }
    }

    fn commit_bodies() -> (Vec<u8>, Vec<u8>) {
        let quiet = 0xa3u8;
        let busy = 0xb4u8;
        let cursor = |next: u32| RadioCursorRecord {
            journal_id: 7,
            next_sequence: next,
            list_known: true,
            channels: vec![
                RadioChannelRecord {
                    hash: quiet,
                    name: "Quiet".into(),
                },
                RadioChannelRecord {
                    hash: busy,
                    name: "Busy".into(),
                },
            ],
        };
        let mut entries = Vec::new();
        entries.push(encode_radio_commit(&cursor(1), Some(quiet), &[message_entry(0)]).unwrap());
        for n in 0..1500u32 {
            entries.push(
                encode_radio_commit(&cursor(n + 2), Some(busy), &[message_entry(n + 1)]).unwrap(),
            );
        }
        for n in 0..500u32 {
            entries.push(encode_radio_commit(&cursor(2000 + n), None, &[]).unwrap());
        }
        let kept = compact_radio_entries(entries);
        let decoded: Vec<DecodedCommit> = kept
            .iter()
            .map(|b| decode_radio_commit(b).unwrap())
            .collect();
        let mut quiet_count = 0usize;
        let mut busy_count = 0usize;
        let mut cursor_only = 0usize;
        for (_c, ch, effects) in &decoded {
            match ch {
                Some(x) if *x == quiet => quiet_count += effects.len(),
                Some(x) if *x == busy => busy_count += effects.len(),
                _ => {
                    if effects.is_empty() {
                        cursor_only += 1;
                    }
                }
            }
        }
        assert_eq!(quiet_count, 1);
        assert_eq!(busy_count, HISTORY_ENTRIES_KEPT as usize);
        assert_eq!(cursor_only, 1);
        let last = decoded.last().unwrap();
        assert_eq!(last.0.next_sequence, 2499);
        (vec![quiet], vec![busy])
    }

    #[test]
    fn radio_compaction_keeps_history_per_channel() {
        let (quiet, busy) = commit_bodies();
        assert_eq!(quiet, vec![0xa3]);
        assert_eq!(busy, vec![0xb4]);
    }

    #[test]
    fn radio_compaction_drops_channels_not_in_latest_cursor() {
        let cursor = |channels: &[u8], next: u32| RadioCursorRecord {
            journal_id: 1,
            next_sequence: next,
            list_known: true,
            channels: channels
                .iter()
                .map(|h| RadioChannelRecord {
                    hash: *h,
                    name: format!("c{h}"),
                })
                .collect(),
        };
        let entries = vec![
            encode_radio_commit(&cursor(&[1, 2], 1), Some(1), &[message_entry(0)]).unwrap(),
            encode_radio_commit(&cursor(&[1, 2], 2), Some(2), &[message_entry(1)]).unwrap(),
            encode_radio_commit(&cursor(&[1], 3), None, &[]).unwrap(),
        ];
        let kept = compact_radio_entries(entries);
        let decoded: Vec<DecodedCommit> = kept
            .iter()
            .map(|b| decode_radio_commit(b).unwrap())
            .collect();
        assert_eq!(decoded.len(), 2);
        assert_eq!(decoded[0].1, Some(1));
        assert_eq!(decoded[1].0.channels.len(), 1);
        assert_eq!(decoded[1].0.channels[0].hash, 1);
    }

    #[test]
    fn pruning_a_channel_keeps_the_cursor_and_other_history() {
        let dir = std::env::temp_dir().join(format!("mk-radio-prune-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let path = dir.to_string_lossy().to_string();
        let cursor = |next: u32| RadioCursorRecord {
            journal_id: 3,
            next_sequence: next,
            list_known: true,
            channels: vec![
                RadioChannelRecord {
                    hash: 1,
                    name: "one".into(),
                },
                RadioChannelRecord {
                    hash: 2,
                    name: "two".into(),
                },
            ],
        };
        let mut s = ChannelStore::open(path.clone()).unwrap();
        s.commit_radio(cursor(1), Some(1), vec![message_entry(1)])
            .unwrap();
        s.commit_radio(cursor(2), Some(2), vec![message_entry(2)])
            .unwrap();
        s.prune_radio_channel(1).unwrap();
        assert!(s.load_radio_history(1).unwrap().is_empty());
        assert_eq!(s.load_radio_history(2).unwrap(), vec![message_entry(2)]);
        let again = ChannelStore::open(path).unwrap();
        assert_eq!(again.load_radio_cursor().unwrap(), Some(cursor(2)));
        assert!(again.load_radio_history(1).unwrap().is_empty());
        assert_eq!(again.load_radio_history(2).unwrap(), vec![message_entry(2)]);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn quiet_channel_survives_a_busy_stream_across_reopen() {
        let dir = std::env::temp_dir().join(format!("mk-radio-quiet-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let path = dir.to_string_lossy().to_string();
        {
            let mut s = ChannelStore::open(path.clone()).unwrap();
            s.commit_radio(
                RadioCursorRecord {
                    journal_id: 9,
                    next_sequence: 1,
                    list_known: true,
                    channels: Vec::new(),
                },
                Some(0xa3),
                vec![message_entry(0)],
            )
            .unwrap();
            for n in 1..2200u32 {
                s.commit_radio(
                    RadioCursorRecord {
                        journal_id: 9,
                        next_sequence: n + 1,
                        list_known: true,
                        channels: Vec::new(),
                    },
                    Some(0xb4),
                    vec![message_entry(n)],
                )
                .unwrap();
            }
        }
        let s = ChannelStore::open(path).unwrap();
        assert_eq!(s.load_radio_history(0xa3).unwrap(), vec![message_entry(0)]);
        assert_eq!(
            s.load_radio_history(0xb4).unwrap().len(),
            HISTORY_ENTRIES_KEPT as usize
        );
        assert_eq!(s.load_radio_cursor().unwrap().unwrap().next_sequence, 2200);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
