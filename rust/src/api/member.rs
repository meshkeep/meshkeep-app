//! The member side of one channel: meshkeep-core's member facade.
//!
//! [`Member`] wraps `meshkeep_core::member::Member`, which composes the
//! outbox, member sync per pinned depot and the channel view, routes between
//! them and owns durability ordering. Nothing is routed or reordered here.
//!
//! Call pattern (meshkeep-spec `docs/core-interface.md`, "Call pattern"):
//!
//! 1. `Member(...)`, then `restore` once per stored record, then `start`.
//! 2. Feed `on_rx`, `on_channel_record`, user actions and companion events.
//! 3. Call `tick` when the monotonic time reaches `next_deadline`.
//! 4. After each call drain `poll_output`, answering each `Persist` with
//!    `persist_done` only once the record is durable, then take packets with
//!    `poll_transmit` while the radio can send.
//!
//! Time is always an argument: `mono_ms` is monotonic milliseconds since
//! this boot, `unix_s` the wall clock if known.

use flutter_rust_bridge::frb;
use meshkeep_core::keys::{ChannelSecret, MemberKeys};
use meshkeep_core::member::{
    Member as CoreMember, MemberConfig, MemberEvent as CoreEvent, MemberOutput as CoreOutput,
    MemberTerms, ReceiveSource as CoreSource, RecordKey as CoreKey, RxMeta,
};
use meshkeep_core::observe::DepotObservation as CoreObservation;
use meshkeep_core::outbox::Refusal as CoreRefusal;
use meshkeep_core::sync::SyncState as CoreSyncState;
use meshkeep_core::time::Now;

use crate::api::error::MkError;
use crate::api::rng::MkRng;
use crate::api::types::{InviteTerms, MessageId, OutboxState, StreamKey};
use crate::api::view::{item_to, ViewItem};
use crate::convert::{
    depot_id, depot_ids, fixed, id_from, id_to, prefix_bytes, state_to, stream_key_from,
    stream_key_to,
};

/// A record's key: `class` and a 16-byte `id`. Store records under both.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct RecordKey {
    /// 1 sender stream, 2 outbox message, 3 member sync with one depot.
    pub class: u8,
    /// 16 bytes.
    pub id: Vec<u8>,
}

fn key_to(k: &CoreKey) -> RecordKey {
    RecordKey {
        class: k.class,
        id: k.id.to_vec(),
    }
}

fn key_from(k: &RecordKey) -> Result<CoreKey, MkError> {
    Ok(CoreKey {
        class: k.class,
        id: fixed(&k.id, "record key id must be 16 bytes")?,
    })
}

/// Why a send was refused.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refusal {
    /// Longer than a message can carry.
    TooLong,
    /// The outbox is full.
    Full,
    /// The sender stream has no sequence numbers left.
    StreamSpent,
}

pub(crate) fn refusal_to(r: CoreRefusal) -> Refusal {
    match r {
        CoreRefusal::TooLong => Refusal::TooLong,
        CoreRefusal::Full => Refusal::Full,
        CoreRefusal::StreamSpent => Refusal::StreamSpent,
    }
}

/// Where a message reached the member from.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ReceiveSource {
    /// The flood itself, heard on air by the radio.
    Live,
    /// A depot gave it back.
    Depot,
    /// The companion handed it over as channel data (also what its offline
    /// queue holds for the time the app was away).
    CompanionQueue,
}

pub(crate) fn source_to(s: CoreSource) -> ReceiveSource {
    match s {
        CoreSource::Live => ReceiveSource::Live,
        CoreSource::Depot => ReceiveSource::Depot,
        CoreSource::CompanionQueue => ReceiveSource::CompanionQueue,
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MemberEventKind {
    /// One of this member's messages was queued: `message`, `sender_ts`,
    /// `text`.
    Queued,
    /// One of this member's messages changed: `message`, `state`.
    State,
    /// A send was refused: `refusal`.
    Refused,
    /// Show that `depot` is not storing.
    DepotNotStoring,
    /// Withdraw the not-storing notice for `depot`.
    DepotStoring,
    /// A channel packet heard for the first time: `payload`, `received`.
    /// Keep it for history and give it back with `replay_heard`.
    Heard,
    /// A new message from another member: `message`, `sender_ts`, `text`,
    /// `source`, and for a live one `snr_x4` and `rssi` of that packet.
    Message,
    /// `sequence` of `stream` is missing.
    Gap,
    /// An invite update arrived: `invite_version`, `valid_until`, `depots`.
    InviteUpdate,
    /// Up to date with `depot`, as of `unix` when the wall clock is known.
    CheckedAt,
    /// The fourth attempt at a record write failed.
    StorageFault,
    /// Every record write that faulted has since succeeded.
    StorageRecovered,
    /// "Earlier messages on the depot" shown or withdrawn for `depot`:
    /// `earlier`. Sent again at start for a depot that still has them.
    EarlierOnDepot,
}

/// What the user interface is told. Only the fields of `kind` are set.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MemberEvent {
    pub kind: MemberEventKind,
    pub message: Option<MessageId>,
    pub sender_ts: Option<u32>,
    pub text: Option<String>,
    pub state: Option<OutboxState>,
    pub refusal: Option<Refusal>,
    /// 4 bytes.
    pub depot: Option<Vec<u8>>,
    pub payload: Option<Vec<u8>>,
    pub received: Option<u32>,
    pub stream: Option<StreamKey>,
    pub sequence: Option<u32>,
    pub invite_version: Option<u16>,
    pub valid_until: Option<u32>,
    /// 4 bytes each.
    pub depots: Option<Vec<Vec<u8>>>,
    pub unix: Option<u32>,
    pub source: Option<ReceiveSource>,
    /// Quarter dB, of the exact packet.
    pub snr_x4: Option<i8>,
    /// dBm, of the exact packet.
    pub rssi: Option<i8>,
    /// For `EarlierOnDepot`: shown (true) or withdrawn.
    pub earlier: Option<bool>,
}

impl MemberEvent {
    fn empty(kind: MemberEventKind) -> Self {
        MemberEvent {
            kind,
            message: None,
            sender_ts: None,
            text: None,
            state: None,
            refusal: None,
            depot: None,
            payload: None,
            received: None,
            stream: None,
            sequence: None,
            invite_version: None,
            valid_until: None,
            depots: None,
            unix: None,
            source: None,
            snr_x4: None,
            rssi: None,
            earlier: None,
        }
    }
}

fn event_to(e: CoreEvent) -> Option<MemberEvent> {
    use MemberEventKind as K;
    Some(match e {
        CoreEvent::Queued {
            message,
            sender_ts,
            text,
        } => MemberEvent {
            message: Some(id_to(&message)),
            sender_ts: Some(sender_ts),
            text: Some(text),
            ..MemberEvent::empty(K::Queued)
        },
        CoreEvent::State { message, state } => MemberEvent {
            message: Some(id_to(&message)),
            state: Some(state_to(state)),
            ..MemberEvent::empty(K::State)
        },
        CoreEvent::Refused { reason } => MemberEvent {
            refusal: Some(refusal_to(reason)),
            ..MemberEvent::empty(K::Refused)
        },
        CoreEvent::DepotNotStoring { depot } => MemberEvent {
            depot: Some(depot.0.to_vec()),
            ..MemberEvent::empty(K::DepotNotStoring)
        },
        CoreEvent::DepotStoring { depot } => MemberEvent {
            depot: Some(depot.0.to_vec()),
            ..MemberEvent::empty(K::DepotStoring)
        },
        CoreEvent::Heard { payload, received } => MemberEvent {
            payload: Some(payload.to_vec()),
            received: Some(received),
            ..MemberEvent::empty(K::Heard)
        },
        CoreEvent::Message {
            id,
            sender_ts,
            text,
            source,
            rx,
        } => MemberEvent {
            message: Some(id_to(&id)),
            sender_ts: Some(sender_ts),
            text: Some(text),
            source: Some(source_to(source)),
            snr_x4: rx.map(|m| m.snr_x4),
            rssi: rx.map(|m| m.rssi),
            ..MemberEvent::empty(K::Message)
        },
        CoreEvent::Gap { stream, sequence } => MemberEvent {
            stream: Some(stream_key_to(stream)),
            sequence: Some(sequence),
            ..MemberEvent::empty(K::Gap)
        },
        CoreEvent::InviteUpdate(u) => MemberEvent {
            invite_version: Some(u.invite_version),
            valid_until: Some(u.valid_until),
            depots: Some(u.depots.iter().map(|d| d.0.to_vec()).collect()),
            ..MemberEvent::empty(K::InviteUpdate)
        },
        CoreEvent::CheckedAt { depot, unix } => MemberEvent {
            depot: Some(depot.0.to_vec()),
            unix,
            ..MemberEvent::empty(K::CheckedAt)
        },
        CoreEvent::StorageFault => MemberEvent::empty(K::StorageFault),
        CoreEvent::StorageRecovered => MemberEvent::empty(K::StorageRecovered),
        CoreEvent::EarlierOnDepot { depot, earlier } => MemberEvent {
            depot: Some(depot.0.to_vec()),
            earlier: Some(earlier),
            ..MemberEvent::empty(K::EarlierOnDepot)
        },
    })
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MemberOutputKind {
    /// Store `value` under `key`; an empty value deletes the record. Answer
    /// with `persist_done`.
    Persist,
    /// Tell the user interface `event`.
    Event,
}

/// What the host is asked to do, in order. Only the fields of `kind` are
/// set.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MemberOutput {
    pub kind: MemberOutputKind,
    pub key: Option<RecordKey>,
    pub value: Option<Vec<u8>>,
    pub event: Option<MemberEvent>,
}

fn output_to(o: CoreOutput) -> Option<MemberOutput> {
    Some(match o {
        CoreOutput::Persist { key, value } => MemberOutput {
            kind: MemberOutputKind::Persist,
            key: Some(key_to(&key)),
            value: Some(value),
            event: None,
        },
        CoreOutput::Event(e) => MemberOutput {
            kind: MemberOutputKind::Event,
            key: None,
            value: None,
            event: Some(event_to(e)?),
        },
    })
}

/// A packet for the radio.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MemberTx {
    /// The raw packet, as `CMD_SEND_RAW_PACKET` takes it.
    pub raw: Vec<u8>,
    /// For outbox packets on Meshkeep firmware, answered by `transmitted`.
    pub handle: Option<u32>,
}

/// Counters and flags.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MemberStatus {
    pub started: bool,
    pub storage_fault: bool,
    pub outputs_waiting: u32,
    pub tx_waiting: u32,
    /// Record writes not yet durable: queued, in flight or failed.
    pub unsaved: u32,
    pub outbox_messages: u32,
    pub tx_dropped: u32,
    pub events_dropped: u32,
}

/// Member sync's state with one depot, as in the spec's table.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SyncState {
    Unknown,
    Idle,
    Reconnecting,
    Listing,
    Fetching,
    Pushing,
    Backoff,
}

fn sync_state(s: CoreSyncState) -> SyncState {
    match s {
        CoreSyncState::Unknown => SyncState::Unknown,
        CoreSyncState::Idle => SyncState::Idle,
        CoreSyncState::Reconnecting => SyncState::Reconnecting,
        CoreSyncState::Listing => SyncState::Listing,
        CoreSyncState::Fetching => SyncState::Fetching,
        CoreSyncState::Pushing => SyncState::Pushing,
        CoreSyncState::Backoff => SyncState::Backoff,
    }
}

/// What this member has heard from one pinned depot, in RAM only. Each
/// `*_unix` is the receive time by the caller's clock (none if it had none
/// then); each `*_mono_ms` the same moment on the monotonic clock.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DepotObservation {
    pub last_announce_unix: Option<u32>,
    pub last_announce_mono_ms: Option<u64>,
    /// Store epoch the last announce carried.
    pub epoch: Option<u16>,
    /// Age of the oldest packet held as of the last announce, in seconds.
    pub oldest_held_s: Option<u32>,
    pub heard_zero_hop: bool,
    /// A path to the depot is confirmed by a reply.
    pub path_known: bool,
    pub last_reply_unix: Option<u32>,
    pub last_reply_mono_ms: Option<u64>,
}

fn observation(o: CoreObservation) -> DepotObservation {
    DepotObservation {
        last_announce_unix: o.last_announce_unix,
        last_announce_mono_ms: o.last_announce_mono_ms,
        epoch: o.epoch.map(|e| e.0),
        oldest_held_s: o.oldest_held_s,
        heard_zero_hop: o.heard_zero_hop,
        path_known: o.path_known,
        last_reply_unix: o.last_reply_unix,
        last_reply_mono_ms: o.last_reply_mono_ms,
    }
}

fn now(mono_ms: u64, unix_s: Option<u32>) -> Now {
    Now::new(mono_ms, unix_s)
}

pub(crate) fn terms_from(terms: &InviteTerms) -> Result<MemberTerms, MkError> {
    Ok(MemberTerms {
        depots: depot_ids(&terms.depots)?,
        valid_from: terms.valid_from,
        valid_until: terms.valid_until,
        region: terms
            .region_key
            .as_ref()
            .map(|k| fixed(k, "region key must be 16 bytes"))
            .transpose()?,
    })
}

/// The member side of one channel.
#[frb(opaque)]
pub struct Member {
    inner: CoreMember,
    rng: MkRng,
}

impl Member {
    /// A member of the channel with this 16-byte secret, sending as
    /// `sender_prefix` (the first 4 bytes of its MeshCore public key), under
    /// `terms`. Not started: `restore` each stored record, then `start`.
    /// `rng` is the random source for the life of this member: `MkRng.os()`
    /// in the app, `MkRng.seeded` in tests. It is consumed.
    #[frb(sync)]
    pub fn new(
        secret: Vec<u8>,
        sender_prefix: Vec<u8>,
        terms: InviteTerms,
        rng: MkRng,
    ) -> Result<Member, MkError> {
        let keys = MemberKeys::derive(&ChannelSecret(fixed(&secret, "secret must be 16 bytes")?));
        let prefix: [u8; 4] = fixed(&sender_prefix, "sender prefix must be 4 bytes")?;
        let cfg = MemberConfig::new(keys, prefix, terms_from(&terms)?);
        Ok(Member {
            inner: CoreMember::new(cfg),
            rng,
        })
    }

    /// Gives back one stored record, before `start`. A record of a newer
    /// format throws `UnknownVersion`: keep it, and `start` then refuses. A
    /// damaged record throws and the member starts without it.
    #[frb(sync)]
    pub fn restore(&mut self, key: RecordKey, value: Vec<u8>) -> Result<(), MkError> {
        Ok(self.inner.restore(&key_from(&key)?, &value)?)
    }

    /// Starts from the restored records and arms every timer. Throws
    /// `UnknownVersion`, writing nothing, if a restored record was of a newer
    /// format.
    #[frb(sync)]
    pub fn start(&mut self, mono_ms: u64, unix_s: Option<u32>) -> Result<(), MkError> {
        Ok(self.inner.start(now(mono_ms, unix_s), &mut self.rng)?)
    }

    /// Queues a text. Returns its id, or none when refused (a `Refused`
    /// event says why).
    #[frb(sync)]
    pub fn send(
        &mut self,
        mono_ms: u64,
        unix_s: Option<u32>,
        text: String,
    ) -> Result<Option<MessageId>, MkError> {
        Ok(self
            .inner
            .send(now(mono_ms, unix_s), &text, &mut self.rng)?
            .map(|id| id_to(&id)))
    }

    /// The user discards a message that is not Stored.
    #[frb(sync)]
    pub fn discard(
        &mut self,
        mono_ms: u64,
        unix_s: Option<u32>,
        message: MessageId,
    ) -> Result<(), MkError> {
        let id = id_from(&message)?;
        Ok(self
            .inner
            .discard(now(mono_ms, unix_s), id, &mut self.rng)?)
    }

    /// The user taps "Try again" on a held message.
    #[frb(sync)]
    pub fn retry(
        &mut self,
        mono_ms: u64,
        unix_s: Option<u32>,
        message: MessageId,
    ) -> Result<(), MkError> {
        let id = id_from(&message)?;
        Ok(self.inner.retry(now(mono_ms, unix_s), id, &mut self.rng)?)
    }

    /// The user asks for older history from a depot.
    #[frb(sync)]
    pub fn fetch_older(
        &mut self,
        mono_ms: u64,
        unix_s: Option<u32>,
        depot: Vec<u8>,
    ) -> Result<(), MkError> {
        let d = depot_id(&depot)?;
        Ok(self
            .inner
            .fetch_older(now(mono_ms, unix_s), d, &mut self.rng)?)
    }

    /// Every raw packet the radio decoded (`PUSH_CODE_LOG_RX_DATA`). Never
    /// throws; true when it decoded as a raw packet.
    #[frb(sync)]
    pub fn on_rx(&mut self, mono_ms: u64, unix_s: Option<u32>, raw: Vec<u8>) -> bool {
        self.inner.on_rx(now(mono_ms, unix_s), &raw, &mut self.rng)
    }

    /// [`Member::on_rx`] with the SNR (quarter dB) and RSSI (dBm) the radio
    /// reported for this exact packet. Pass both or neither.
    #[frb(sync)]
    pub fn on_rx_with_meta(
        &mut self,
        mono_ms: u64,
        unix_s: Option<u32>,
        raw: Vec<u8>,
        snr_x4: i8,
        rssi: i8,
    ) -> bool {
        self.inner.on_rx_with(
            now(mono_ms, unix_s),
            &raw,
            Some(RxMeta { snr_x4, rssi }),
            &mut self.rng,
        )
    }

    /// A channel record a stock companion decrypted and queued
    /// (`RESP_CODE_CHANNEL_DATA_RECV` data of this channel's data type).
    #[frb(sync)]
    pub fn on_channel_record(&mut self, mono_ms: u64, unix_s: Option<u32>, record: Vec<u8>) {
        self.inner
            .on_channel_record(now(mono_ms, unix_s), &record, &mut self.rng);
    }

    /// The companion connected or rebooted.
    #[frb(sync)]
    pub fn companion_connected(&mut self, mono_ms: u64, unix_s: Option<u32>) {
        self.inner
            .companion_connected(now(mono_ms, unix_s), &mut self.rng);
    }

    /// Meshkeep firmware reports an outbox packet sent. A stock companion
    /// never does: the own flood heard repeated confirms it instead.
    #[frb(sync)]
    pub fn transmitted(&mut self, mono_ms: u64, unix_s: Option<u32>, handle: u32) {
        self.inner
            .transmitted(now(mono_ms, unix_s), handle, &mut self.rng);
    }

    /// A new invite version is held.
    #[frb(sync)]
    pub fn invite_changed(
        &mut self,
        mono_ms: u64,
        unix_s: Option<u32>,
        terms: InviteTerms,
    ) -> Result<(), MkError> {
        let t = terms_from(&terms)?;
        Ok(self
            .inner
            .invite_changed(now(mono_ms, unix_s), t, &mut self.rng)?)
    }

    /// Runs every timer that is due, record retries included.
    #[frb(sync)]
    pub fn tick(&mut self, mono_ms: u64, unix_s: Option<u32>) {
        self.inner.tick(now(mono_ms, unix_s), &mut self.rng);
    }

    /// The earliest monotonic time a call is needed, if ever.
    #[frb(sync)]
    pub fn next_deadline(&self) -> Option<u64> {
        self.inner.next_deadline()
    }

    /// The next output, in order. After a `Persist` nothing more comes until
    /// `persist_done`.
    #[frb(sync)]
    pub fn poll_output(&mut self) -> Option<MemberOutput> {
        while let Some(o) = self.inner.poll_output() {
            if let Some(out) = output_to(o) {
                return Some(out);
            }
        }
        None
    }

    /// Answers the last `Persist`: `ok` only once the record is durable.
    #[frb(sync)]
    pub fn persist_done(&mut self, mono_ms: u64, unix_s: Option<u32>, ok: bool) {
        self.inner.persist_done(now(mono_ms, unix_s), ok);
    }

    /// The next packet for the radio, if one may go now.
    #[frb(sync)]
    pub fn poll_transmit(&mut self, mono_ms: u64, unix_s: Option<u32>) -> Option<MemberTx> {
        self.inner
            .poll_transmit(now(mono_ms, unix_s))
            .map(|t| MemberTx {
                raw: t.raw.to_vec(),
                handle: t.handle,
            })
    }

    #[frb(sync)]
    pub fn status(&self) -> MemberStatus {
        let s = self.inner.status();
        MemberStatus {
            started: s.started,
            storage_fault: s.storage_fault,
            outputs_waiting: s.outputs_waiting,
            tx_waiting: s.tx_waiting,
            unsaved: s.unsaved,
            outbox_messages: s.outbox_messages,
            tx_dropped: s.tx_dropped,
            events_dropped: s.events_dropped,
        }
    }

    /// The channel in display order.
    #[frb(sync)]
    pub fn view_items(&self) -> Vec<ViewItem> {
        self.inner.view().items().iter().map(item_to).collect()
    }

    /// Marks gaps of `stream` at or below `through` as expired.
    #[frb(sync)]
    pub fn mark_expired(&mut self, stream: StreamKey, through: u32) -> Result<(), MkError> {
        self.inner.mark_expired(stream_key_from(&stream)?, through);
        Ok(())
    }

    /// The outbox state of one of this member's messages.
    #[frb(sync)]
    pub fn outbox_state(&self, message: MessageId) -> Result<Option<OutboxState>, MkError> {
        Ok(self.inner.outbox_state(&id_from(&message)?).map(state_to))
    }

    /// Pinned depots, in invite order, 4 bytes each.
    #[frb(sync)]
    pub fn depots(&self) -> Vec<Vec<u8>> {
        self.inner.depots().iter().map(|d| d.0.to_vec()).collect()
    }

    #[frb(sync)]
    pub fn sync_state(&self, depot: Vec<u8>) -> Result<Option<SyncState>, MkError> {
        Ok(self.inner.sync_state(depot_id(&depot)?).map(sync_state))
    }

    /// What this member has heard from a pinned depot; none if the depot is
    /// not pinned.
    #[frb(sync)]
    pub fn depot_observation(&self, depot: Vec<u8>) -> Result<Option<DepotObservation>, MkError> {
        Ok(self
            .inner
            .depot_observation(depot_id(&depot)?)
            .map(observation))
    }

    /// Epochs confirmed for a depot, current last.
    #[frb(sync)]
    pub fn epochs(&self, depot: Vec<u8>) -> Result<Vec<u16>, MkError> {
        Ok(self
            .inner
            .epochs(depot_id(&depot)?)
            .iter()
            .map(|e| e.0)
            .collect())
    }

    /// This member's sender prefix, 4 bytes.
    #[frb(sync)]
    pub fn own_prefix(&self) -> Vec<u8> {
        prefix_bytes(self.inner.own_prefix())
    }

    /// Gives back a channel packet kept from a `Heard` event. Fills the view
    /// only.
    #[frb(sync)]
    pub fn replay_heard(&mut self, payload: Vec<u8>, received: u32) {
        self.inner.replay_heard(&payload, received);
    }

    /// Gives back one of this member's messages kept from a `Queued` event.
    /// Fills the view only.
    #[frb(sync)]
    pub fn replay_own(
        &mut self,
        message: MessageId,
        sender_ts: u32,
        text: String,
        received: u32,
    ) -> Result<(), MkError> {
        self.inner
            .replay_own(&id_from(&message)?, sender_ts, &text, received);
        Ok(())
    }
}
