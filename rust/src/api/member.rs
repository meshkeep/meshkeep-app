//! A member's outbox and member sync for one channel.
//!
//! [`Member`] owns the pieces the core's state machines share: the path
//! book, the member keys and the random source. Each method is one call into
//! the outbox or one depot's member sync, with the outputs mapped to owned
//! types. Nothing is routed between the machines here: the host passes an
//! outbox `EpochConfirmed` to member sync, a sync `Deliver` to the view, and
//! so on, until the core's `Node` facade does that itself.
//!
//! Time is always an argument: `mono_ms` is monotonic milliseconds since
//! this boot, `unix_s` the wall clock if known.

use flutter_rust_bridge::frb;
use meshkeep_core::keys::{ChannelSecret, MemberKeys};
use meshkeep_core::outbox::{
    InviteTerms as CoreTerms, Outbox, OutboxInput, OutboxOutput as CoreOut, OutboxTimers,
    Refusal as CoreRefusal,
};
use meshkeep_core::paths::PathBook;
use meshkeep_core::raw::RawPacket;
use meshkeep_core::sync::{
    MemberSync, SyncInput, SyncOutput as CoreSyncOut, SyncState as CoreSyncState, SyncTimers,
};
use meshkeep_core::types::{DepotId, PacketHash, StoreEpoch};

use crate::api::error::MkError;
use crate::api::rng::MkRng;
use crate::api::types::{DepotEpoch, InviteTerms, MessageId, OutboxState, SenderStream, StreamKey};
use crate::convert::{
    depot_id, depot_ids, epoch_to, fixed, id_from, id_to, prefix, state_to, stream_from,
    stream_key_from, stream_to,
};

/// Why a send was refused.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refusal {
    /// Longer than a message can carry.
    TooLong,
    /// The outbox is full.
    Full,
    /// The sender stream has no sequence numbers left; make a new stream.
    StreamSpent,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OutboxOutputKind {
    /// Put `raw` on air. Meshkeep firmware answers `transmitted(handle)`.
    Transmit,
    /// `message` changed to `state`.
    State,
    /// Show that `depot` is not storing.
    DepotNotStoring,
    /// Store `value` for `message` durably before the transmits after it;
    /// an empty value deletes the record.
    Persist,
    /// A send was refused for `refusal`.
    Refused,
    /// Store `stream` durably before the transmits after it.
    PersistStream,
    /// A new `epoch` of `depot` is confirmed, with `depot_time`: pass it to
    /// that depot's member sync.
    EpochConfirmed,
}

/// What the outbox asks of its host, in order. Only the fields of `kind`
/// are set.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OutboxOutput {
    pub kind: OutboxOutputKind,
    pub handle: Option<u32>,
    pub raw: Option<Vec<u8>>,
    pub message: Option<MessageId>,
    pub state: Option<OutboxState>,
    pub depot: Option<Vec<u8>>,
    pub value: Option<Vec<u8>>,
    pub refusal: Option<Refusal>,
    pub stream: Option<SenderStream>,
    pub epoch: Option<u16>,
    pub depot_time: Option<u32>,
}

impl OutboxOutput {
    fn empty(kind: OutboxOutputKind) -> Self {
        OutboxOutput {
            kind,
            handle: None,
            raw: None,
            message: None,
            state: None,
            depot: None,
            value: None,
            refusal: None,
            stream: None,
            epoch: None,
            depot_time: None,
        }
    }
}

fn outbox_out(o: CoreOut) -> OutboxOutput {
    use OutboxOutputKind as K;
    match o {
        CoreOut::Transmit { handle, raw } => OutboxOutput {
            handle: Some(handle),
            raw: Some(raw.to_vec()),
            ..OutboxOutput::empty(K::Transmit)
        },
        CoreOut::State { message, state } => OutboxOutput {
            message: Some(id_to(&message)),
            state: Some(state_to(state)),
            ..OutboxOutput::empty(K::State)
        },
        CoreOut::DepotNotStoring { depot } => OutboxOutput {
            depot: Some(depot.0.to_vec()),
            ..OutboxOutput::empty(K::DepotNotStoring)
        },
        CoreOut::Persist { message, value } => OutboxOutput {
            message: Some(id_to(&message)),
            value: Some(value),
            ..OutboxOutput::empty(K::Persist)
        },
        CoreOut::Refused { reason } => OutboxOutput {
            refusal: Some(match reason {
                CoreRefusal::TooLong => Refusal::TooLong,
                CoreRefusal::Full => Refusal::Full,
                CoreRefusal::StreamSpent => Refusal::StreamSpent,
            }),
            ..OutboxOutput::empty(K::Refused)
        },
        CoreOut::PersistStream { stream } => OutboxOutput {
            stream: Some(stream_to(stream)),
            ..OutboxOutput::empty(K::PersistStream)
        },
        CoreOut::EpochConfirmed {
            depot,
            epoch,
            depot_time,
        } => OutboxOutput {
            depot: Some(depot.0.to_vec()),
            epoch: Some(epoch.0),
            depot_time: Some(depot_time),
            ..OutboxOutput::empty(K::EpochConfirmed)
        },
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SyncOutputKind {
    /// Put `raw` on air.
    Transmit,
    /// A channel packet `payload` recovered from a replay or push, checked.
    /// Handle it as a received packet.
    Deliver,
    /// A new `epoch` is confirmed for the depot: tell the outbox.
    EpochConfirmed,
    /// Up to date with the depot as of `checked_at_ms`.
    CheckedAt,
    /// An accepted announcement and the `prefixes` it lists.
    Announcement,
    /// Store `value` durably for this depot, replacing the last.
    Persist,
}

/// What member sync asks of its host, in order. `depot` is always set;
/// otherwise only the fields of `kind` are.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SyncOutput {
    pub kind: SyncOutputKind,
    pub depot: Vec<u8>,
    pub raw: Option<Vec<u8>>,
    pub payload: Option<Vec<u8>>,
    pub epoch: Option<u16>,
    pub checked_at_ms: Option<u64>,
    /// 4 bytes each.
    pub prefixes: Option<Vec<Vec<u8>>>,
    pub value: Option<Vec<u8>>,
}

fn sync_out(own: DepotId, o: CoreSyncOut) -> SyncOutput {
    use SyncOutputKind as K;
    let mut out = SyncOutput {
        kind: K::Transmit,
        depot: own.0.to_vec(),
        raw: None,
        payload: None,
        epoch: None,
        checked_at_ms: None,
        prefixes: None,
        value: None,
    };
    match o {
        CoreSyncOut::Transmit { raw } => out.raw = Some(raw.to_vec()),
        CoreSyncOut::Deliver { payload } => {
            out.kind = K::Deliver;
            out.payload = Some(payload.to_vec());
        }
        CoreSyncOut::EpochConfirmed { depot, epoch } => {
            out.kind = K::EpochConfirmed;
            out.depot = depot.0.to_vec();
            out.epoch = Some(epoch.0);
        }
        CoreSyncOut::CheckedAt { depot, now } => {
            out.kind = K::CheckedAt;
            out.depot = depot.0.to_vec();
            out.checked_at_ms = Some(now);
        }
        CoreSyncOut::Announcement { depot, prefixes } => {
            out.kind = K::Announcement;
            out.depot = depot.0.to_vec();
            out.prefixes = Some(prefixes.into_iter().map(prefix).collect());
        }
        CoreSyncOut::Persist { value } => {
            out.kind = K::Persist;
            out.value = Some(value);
        }
    }
    out
}

/// Member sync's state, as in the spec's table.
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

fn wall(unix_s: Option<u32>) -> u32 {
    unix_s.unwrap_or(0)
}

fn region(terms: &InviteTerms) -> Result<Option<[u8; 16]>, MkError> {
    terms
        .region_key
        .as_ref()
        .map(|k| fixed(k, "region key must be 16 bytes"))
        .transpose()
}

/// One member's outbox and per-depot member sync for one channel.
#[frb(opaque)]
pub struct Member {
    keys: MemberKeys,
    paths: PathBook,
    outbox: Outbox,
    syncs: Vec<MemberSync>,
    rng: MkRng,
}

impl Member {
    /// A member of the channel with this 16-byte secret, sending as
    /// `sender_prefix` (the first 4 bytes of its MeshCore public key).
    ///
    /// `stream` is the sender stream last persisted; with none a new one is
    /// made with an epoch not in `avoid_epochs`. A member sync starts for
    /// each depot in `terms`. `rng` is the random source for the life of
    /// this member: `MkRng.os()` in the app, `MkRng.seeded` in tests. It
    /// is consumed.
    #[frb(sync)]
    pub fn new(
        secret: Vec<u8>,
        sender_prefix: Vec<u8>,
        stream: Option<SenderStream>,
        avoid_epochs: Vec<u16>,
        terms: InviteTerms,
        rng: MkRng,
    ) -> Result<Member, MkError> {
        let mut rng = rng;
        let keys = MemberKeys::derive(&ChannelSecret(fixed(&secret, "secret must be 16 bytes")?));
        let prefix: [u8; 4] = fixed(&sender_prefix, "sender prefix must be 4 bytes")?;
        let stream = match stream {
            Some(s) => stream_from(s),
            None => meshkeep_core::message::SenderStream::new(&mut rng, &avoid_epochs),
        };
        let depots = depot_ids(&terms.depots)?;
        let core_terms = CoreTerms {
            depots: &depots,
            valid_from: terms.valid_from,
            valid_until: terms.valid_until,
            region: region(&terms)?,
        };
        let outbox = Outbox::new(
            keys.clone(),
            prefix,
            stream,
            core_terms,
            OutboxTimers::default(),
        );
        let mut m = Member {
            keys,
            paths: PathBook::new(),
            outbox,
            syncs: Vec::new(),
            rng,
        };
        for d in depots {
            m.add_depot_id(d);
        }
        Ok(m)
    }

    fn add_depot_id(&mut self, d: DepotId) {
        if !self.syncs.iter().any(|s| s.depot() == d) {
            self.syncs
                .push(MemberSync::new(self.keys.clone(), d, SyncTimers::default()));
        }
    }

    fn sync_index(&self, depot: &[u8]) -> Result<usize, MkError> {
        let d = depot_id(depot)?;
        self.syncs
            .iter()
            .position(|s| s.depot() == d)
            .ok_or_else(|| MkError::argument("no member sync for that depot"))
    }

    fn outbox_input(
        &mut self,
        mono_ms: u64,
        unix_s: Option<u32>,
        input: OutboxInput,
    ) -> Vec<OutboxOutput> {
        self.outbox
            .handle(mono_ms, wall(unix_s), input, &mut self.paths, &mut self.rng)
            .into_iter()
            .map(outbox_out)
            .collect()
    }

    fn sync_input(
        &mut self,
        depot: &[u8],
        mono_ms: u64,
        input: SyncInput,
    ) -> Result<Vec<SyncOutput>, MkError> {
        let i = self.sync_index(depot)?;
        let s = &mut self.syncs[i];
        let own = s.depot();
        Ok(s.handle(mono_ms, input, &mut self.paths, &mut self.rng)
            .into_iter()
            .map(|o| sync_out(own, o))
            .collect())
    }

    // ---- outbox ----

    /// Rebuilds a message from a record an outbox `Persist` carried. Call
    /// for every stored record before `outbox_start`.
    #[frb(sync)]
    pub fn outbox_restore(&mut self, value: Vec<u8>) -> Result<MessageId, MkError> {
        Ok(id_to(&self.outbox.restore(&value)?))
    }

    /// Arms the timers of restored messages. `epochs` are those member sync
    /// has confirmed (see `confirmed_epochs`).
    #[frb(sync)]
    pub fn outbox_start(
        &mut self,
        mono_ms: u64,
        unix_s: Option<u32>,
        epochs: Vec<DepotEpoch>,
    ) -> Result<Vec<OutboxOutput>, MkError> {
        let mut e = Vec::with_capacity(epochs.len());
        for x in &epochs {
            e.push((depot_id(&x.depot)?, StoreEpoch(x.epoch)));
        }
        Ok(self
            .outbox
            .start(mono_ms, wall(unix_s), &e, &mut self.paths, &mut self.rng)
            .into_iter()
            .map(outbox_out)
            .collect())
    }

    /// The user sends a text.
    #[frb(sync)]
    pub fn send(&mut self, mono_ms: u64, unix_s: Option<u32>, text: String) -> Vec<OutboxOutput> {
        self.outbox_input(mono_ms, unix_s, OutboxInput::Send { text: &text })
    }

    /// Any raw packet the radio decoded. A packet that does not decode is
    /// ignored and gives no outputs.
    #[frb(sync)]
    pub fn outbox_raw_heard(
        &mut self,
        mono_ms: u64,
        unix_s: Option<u32>,
        raw: Vec<u8>,
    ) -> Vec<OutboxOutput> {
        match RawPacket::decode(&raw) {
            Ok(p) => self.outbox_input(mono_ms, unix_s, OutboxInput::RawHeard { raw: &p }),
            Err(_) => Vec::new(),
        }
    }

    /// Meshkeep firmware reports that a `Transmit` went on air.
    #[frb(sync)]
    pub fn transmitted(
        &mut self,
        mono_ms: u64,
        unix_s: Option<u32>,
        handle: u32,
    ) -> Vec<OutboxOutput> {
        self.outbox_input(mono_ms, unix_s, OutboxInput::Transmitted { handle })
    }

    /// The companion connected or rebooted.
    #[frb(sync)]
    pub fn outbox_companion_connected(
        &mut self,
        mono_ms: u64,
        unix_s: Option<u32>,
    ) -> Vec<OutboxOutput> {
        self.outbox_input(mono_ms, unix_s, OutboxInput::CompanionConnected)
    }

    /// The user taps "Try again" on a held message.
    #[frb(sync)]
    pub fn retry(
        &mut self,
        mono_ms: u64,
        unix_s: Option<u32>,
        message: MessageId,
    ) -> Result<Vec<OutboxOutput>, MkError> {
        let message = id_from(&message)?;
        Ok(self.outbox_input(mono_ms, unix_s, OutboxInput::UserRetry { message }))
    }

    /// The user discards a message that is not Stored.
    #[frb(sync)]
    pub fn discard(
        &mut self,
        mono_ms: u64,
        unix_s: Option<u32>,
        message: MessageId,
    ) -> Result<Vec<OutboxOutput>, MkError> {
        let message = id_from(&message)?;
        Ok(self.outbox_input(mono_ms, unix_s, OutboxInput::Discard { message }))
    }

    /// A new invite version for the outbox. Member sync for added or removed
    /// depots is the host's call: `add_depot`, `remove_depot`.
    #[frb(sync)]
    pub fn invite_changed(
        &mut self,
        mono_ms: u64,
        unix_s: Option<u32>,
        terms: InviteTerms,
    ) -> Result<Vec<OutboxOutput>, MkError> {
        let depots = depot_ids(&terms.depots)?;
        let terms = CoreTerms {
            depots: &depots,
            valid_from: terms.valid_from,
            valid_until: terms.valid_until,
            region: region(&terms)?,
        };
        Ok(self.outbox_input(mono_ms, unix_s, OutboxInput::InviteChanged { terms }))
    }

    /// Member sync confirmed an epoch for a depot.
    #[frb(sync)]
    pub fn outbox_epoch_confirmed(
        &mut self,
        mono_ms: u64,
        unix_s: Option<u32>,
        depot: Vec<u8>,
        epoch: u16,
    ) -> Result<Vec<OutboxOutput>, MkError> {
        let depot = depot_id(&depot)?;
        Ok(self.outbox_input(
            mono_ms,
            unix_s,
            OutboxInput::EpochConfirmed {
                depot,
                epoch: StoreEpoch(epoch),
            },
        ))
    }

    /// Runs the outbox's due timers.
    #[frb(sync)]
    pub fn outbox_tick(&mut self, mono_ms: u64, unix_s: Option<u32>) -> Vec<OutboxOutput> {
        self.outbox_input(mono_ms, unix_s, OutboxInput::Tick)
    }

    /// When the outbox next needs a call, if ever.
    #[frb(sync)]
    pub fn outbox_next_deadline(&self) -> Option<u64> {
        self.outbox.next_deadline()
    }

    /// The state of a message the outbox holds.
    #[frb(sync)]
    pub fn outbox_state(&self, message: MessageId) -> Result<Option<OutboxState>, MkError> {
        Ok(self.outbox.state(&id_from(&message)?).map(state_to))
    }

    /// Messages held.
    #[frb(sync)]
    pub fn outbox_len(&self) -> u32 {
        self.outbox.len() as u32
    }

    /// The sender stream, for the host to persist.
    #[frb(sync)]
    pub fn stream(&self) -> SenderStream {
        stream_to(self.outbox.stream())
    }

    /// The outbox's whole in-memory state, timers included. Restore with
    /// `outbox_restore_snapshot` in the same boot.
    #[frb(sync)]
    pub fn outbox_snapshot(&self) -> Vec<u8> {
        self.outbox.snapshot()
    }

    /// Replaces the outbox with one rebuilt from `outbox_snapshot`.
    #[frb(sync)]
    pub fn outbox_restore_snapshot(&mut self, snapshot: Vec<u8>) -> Result<(), MkError> {
        self.outbox = Outbox::from_snapshot(self.keys.clone(), OutboxTimers::default(), &snapshot)?;
        Ok(())
    }

    // ---- member sync ----

    /// Starts member sync with a depot, if not already running.
    #[frb(sync)]
    pub fn add_depot(&mut self, depot: Vec<u8>) -> Result<(), MkError> {
        let d = depot_id(&depot)?;
        self.add_depot_id(d);
        Ok(())
    }

    /// Stops member sync with a depot.
    #[frb(sync)]
    pub fn remove_depot(&mut self, depot: Vec<u8>) -> Result<(), MkError> {
        let d = depot_id(&depot)?;
        self.syncs.retain(|s| s.depot() != d);
        Ok(())
    }

    /// Depots with member sync running, 4 bytes each.
    #[frb(sync)]
    pub fn depots(&self) -> Vec<Vec<u8>> {
        self.syncs.iter().map(|s| s.depot().0.to_vec()).collect()
    }

    /// Restarts a depot's member sync from the record its last `Persist`
    /// carried.
    #[frb(sync)]
    pub fn sync_restore(&mut self, depot: Vec<u8>, record: Vec<u8>) -> Result<(), MkError> {
        let d = depot_id(&depot)?;
        let s = MemberSync::restore(self.keys.clone(), d, SyncTimers::default(), &record)?;
        match self.syncs.iter().position(|x| x.depot() == d) {
            Some(i) => self.syncs[i] = s,
            None => self.syncs.push(s),
        }
        Ok(())
    }

    /// The record for a depot's member sync.
    #[frb(sync)]
    pub fn sync_record(&self, depot: Vec<u8>) -> Result<Vec<u8>, MkError> {
        Ok(self.syncs[self.sync_index(&depot)?].record())
    }

    /// Epochs member sync has confirmed, per depot, oldest first: what
    /// `outbox_start` takes.
    #[frb(sync)]
    pub fn confirmed_epochs(&self) -> Vec<DepotEpoch> {
        let mut out = Vec::new();
        for s in &self.syncs {
            for e in s.epochs() {
                out.push(epoch_to(s.depot(), *e));
            }
        }
        out
    }

    #[frb(sync)]
    pub fn sync_state(&self, depot: Vec<u8>) -> Result<SyncState, MkError> {
        Ok(sync_state(self.syncs[self.sync_index(&depot)?].state()))
    }

    /// Prefixes still lacking from a depot, 4 bytes each.
    #[frb(sync)]
    pub fn sync_lacking(&self, depot: Vec<u8>) -> Result<Vec<Vec<u8>>, MkError> {
        Ok(self.syncs[self.sync_index(&depot)?]
            .lacking()
            .map(prefix)
            .collect())
    }

    /// Any raw packet the radio decoded, for one depot's member sync. A
    /// packet that does not decode is ignored.
    #[frb(sync)]
    pub fn sync_raw_heard(
        &mut self,
        depot: Vec<u8>,
        mono_ms: u64,
        raw: Vec<u8>,
    ) -> Result<Vec<SyncOutput>, MkError> {
        match RawPacket::decode(&raw) {
            Ok(p) => self.sync_input(&depot, mono_ms, SyncInput::RawHeard { raw: &p }),
            Err(_) => {
                self.sync_index(&depot)?;
                Ok(Vec::new())
            }
        }
    }

    /// The companion connected or rebooted.
    #[frb(sync)]
    pub fn sync_companion_connected(
        &mut self,
        depot: Vec<u8>,
        mono_ms: u64,
    ) -> Result<Vec<SyncOutput>, MkError> {
        self.sync_input(&depot, mono_ms, SyncInput::CompanionConnected)
    }

    /// The member holds the packet with this 8-byte content hash.
    #[frb(sync)]
    pub fn sync_packet_held(
        &mut self,
        depot: Vec<u8>,
        mono_ms: u64,
        hash: Vec<u8>,
    ) -> Result<Vec<SyncOutput>, MkError> {
        let hash = PacketHash(fixed(&hash, "content hash must be 8 bytes")?);
        self.sync_input(&depot, mono_ms, SyncInput::PacketHeld { hash })
    }

    /// A sequence gap within 32 in a stream.
    #[frb(sync)]
    pub fn sync_sequence_gap(
        &mut self,
        depot: Vec<u8>,
        mono_ms: u64,
        stream: StreamKey,
    ) -> Result<Vec<SyncOutput>, MkError> {
        let stream = stream_key_from(&stream)?;
        self.sync_input(&depot, mono_ms, SyncInput::SequenceGap { stream })
    }

    /// The user asks for older history from this depot.
    #[frb(sync)]
    pub fn sync_fetch_older(
        &mut self,
        depot: Vec<u8>,
        mono_ms: u64,
    ) -> Result<Vec<SyncOutput>, MkError> {
        let d = depot_id(&depot)?;
        self.sync_input(&depot, mono_ms, SyncInput::FetchOlder { depot: d })
    }

    /// The outbox confirmed an epoch of this depot, with its depot time.
    #[frb(sync)]
    pub fn sync_epoch_confirmed(
        &mut self,
        depot: Vec<u8>,
        mono_ms: u64,
        epoch: u16,
        depot_time: u32,
    ) -> Result<Vec<SyncOutput>, MkError> {
        self.sync_input(
            &depot,
            mono_ms,
            SyncInput::EpochConfirmed {
                epoch: StoreEpoch(epoch),
                depot_time,
            },
        )
    }

    /// Runs a depot's due timers.
    #[frb(sync)]
    pub fn sync_tick(&mut self, depot: Vec<u8>, mono_ms: u64) -> Result<Vec<SyncOutput>, MkError> {
        self.sync_input(&depot, mono_ms, SyncInput::Tick)
    }

    /// When a depot's member sync next needs a call, if ever.
    #[frb(sync)]
    pub fn sync_next_deadline(&self, depot: Vec<u8>) -> Result<Option<u64>, MkError> {
        Ok(self.syncs[self.sync_index(&depot)?].next_deadline())
    }

    /// The earliest deadline of the outbox and every member sync.
    #[frb(sync)]
    pub fn next_deadline(&self) -> Option<u64> {
        self.syncs
            .iter()
            .filter_map(|s| s.next_deadline())
            .chain(self.outbox.next_deadline())
            .min()
    }
}
