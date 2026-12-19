//! The radio client: owned mirrors of meshkeep-core's format 2 commands and
//! events, the exchange builders for the companion member ops, and the
//! event push reader. A thin mapping, no state or decisions.

use flutter_rust_bridge::frb;
use meshkeep_core::api::{Command as CoreCommand, Event as CoreEvent};
use meshkeep_core::depot::DepotState as CoreDepotState;
use meshkeep_core::proto::client::{
    self as core_client, EventReader as CoreEventReader, ReadEventsReply as CoreReadEventsReply,
};

use crate::api::error::MkError;
use crate::api::member::{refusal_to, source_to, ReceiveSource, Refusal};
use crate::api::provision::ProvReadEventsReply;
use crate::api::types::{MessageId, OutboxState};
use crate::convert::{depot_id, fixed, id_from, id_to, state_to};

/// What a [`RadioCommand`] asks the radio to do.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RadioCommandKind {
    Send,
    Discard,
    TryAgain,
    FetchHistory,
    Transmitted,
    ReportState,
}

/// One command for the radio. Only the fields of `kind` are set; `channel`
/// is none for a format 1 command.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RadioCommand {
    pub kind: RadioCommandKind,
    pub channel: Option<u8>,
    /// 12 bytes, for `Send`.
    pub reference: Option<Vec<u8>>,
    pub text: Option<String>,
    pub id: Option<MessageId>,
    /// 4 bytes, for `FetchHistory`.
    pub depot: Option<Vec<u8>>,
    pub handle: Option<u32>,
    /// For `ReportState`.
    pub all: Option<bool>,
}

fn command_from(cmd: &RadioCommand) -> Result<CoreCommand<'_>, MkError> {
    Ok(match cmd.kind {
        RadioCommandKind::Send => CoreCommand::Send {
            channel: cmd.channel,
            reference: fixed(
                cmd.reference
                    .as_deref()
                    .ok_or_else(|| MkError::argument("reference is required"))?,
                "reference must be 12 bytes",
            )?,
            text: cmd
                .text
                .as_deref()
                .ok_or_else(|| MkError::argument("text is required"))?,
        },
        RadioCommandKind::Discard => CoreCommand::Discard {
            channel: cmd.channel,
            id: id_from(
                cmd.id
                    .as_ref()
                    .ok_or_else(|| MkError::argument("id is required"))?,
            )?,
        },
        RadioCommandKind::TryAgain => CoreCommand::TryAgain {
            channel: cmd.channel,
            id: id_from(
                cmd.id
                    .as_ref()
                    .ok_or_else(|| MkError::argument("id is required"))?,
            )?,
        },
        RadioCommandKind::FetchHistory => CoreCommand::FetchHistory {
            channel: cmd.channel,
            depot: depot_id(
                cmd.depot
                    .as_deref()
                    .ok_or_else(|| MkError::argument("depot is required"))?,
            )?,
        },
        RadioCommandKind::Transmitted => CoreCommand::Transmitted {
            handle: cmd
                .handle
                .ok_or_else(|| MkError::argument("handle is required"))?,
        },
        RadioCommandKind::ReportState => CoreCommand::ReportState {
            all: cmd
                .all
                .ok_or_else(|| MkError::argument("all is required"))?,
            channel: cmd.channel,
        },
    })
}

/// Encodes a command at `peer_version`: 0x81 (format 1) or 0x82 (format 2).
#[frb(sync)]
pub fn encode_command(cmd: RadioCommand, peer_version: u8) -> Result<Vec<u8>, MkError> {
    Ok(command_from(&cmd)?.encode(peer_version)?)
}

/// A depot's store state, as the `DepotState` event reports it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DepotState {
    Running,
    Full,
    Stuck,
}

fn depot_state_to(s: CoreDepotState) -> DepotState {
    match s {
        CoreDepotState::Running => DepotState::Running,
        CoreDepotState::Full => DepotState::Full,
        CoreDepotState::Stuck => DepotState::Stuck,
    }
}

/// One entry of a `References` event: a 12-byte client reference and the
/// message identity it names.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RadioReference {
    /// 12 bytes.
    pub reference: Vec<u8>,
    pub id: MessageId,
}

/// What a [`RadioEvent`] reports.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RadioEventKind {
    Queued,
    State,
    Refused,
    DepotNotStoring,
    DepotStoring,
    Heard,
    Message,
    Gap,
    InviteUpdate,
    CheckedAt,
    StorageFault,
    StorageRecovered,
    DepotState,
    EarlierOnDepot,
    Channel,
    ChannelRemoved,
    References,
    ReportDone,
}

/// One event from the radio. Only the fields of `kind` are set.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RadioEvent {
    pub kind: RadioEventKind,
    pub channel: Option<u8>,
    pub id: Option<MessageId>,
    /// 12 bytes, for `Queued` and `Refused`.
    pub reference: Option<Vec<u8>>,
    pub sender_ts: Option<u32>,
    pub text: Option<String>,
    pub state: Option<OutboxState>,
    pub reason: Option<Refusal>,
    /// 4 bytes, for the depot events.
    pub depot: Option<Vec<u8>>,
    pub received: Option<u32>,
    pub payload: Option<Vec<u8>>,
    pub source: Option<ReceiveSource>,
    /// Quarter dB, for a `Message` with receiver metadata.
    pub snr_x4: Option<i8>,
    /// dBm, for a `Message` with receiver metadata.
    pub rssi: Option<i8>,
    /// 4 bytes, for `Gap`.
    pub sender_prefix: Option<Vec<u8>>,
    pub epoch: Option<u16>,
    pub sequence: Option<u32>,
    pub invite_version: Option<u16>,
    pub valid_from: Option<u32>,
    pub valid_until: Option<u32>,
    /// 4 bytes each, for `InviteUpdate` and `Channel`.
    pub depots: Option<Vec<Vec<u8>>>,
    /// For `CheckedAt`: none when the encoded value was 0.
    pub unix: Option<u32>,
    /// For `DepotState`.
    pub depot_state: Option<DepotState>,
    pub earlier: Option<bool>,
    /// For `Channel`.
    pub name: Option<String>,
    pub references: Option<Vec<RadioReference>>,
    /// For `ReportDone`.
    pub all: Option<bool>,
}

impl RadioEvent {
    fn empty(kind: RadioEventKind) -> Self {
        RadioEvent {
            kind,
            channel: None,
            id: None,
            reference: None,
            sender_ts: None,
            text: None,
            state: None,
            reason: None,
            depot: None,
            received: None,
            payload: None,
            source: None,
            snr_x4: None,
            rssi: None,
            sender_prefix: None,
            epoch: None,
            sequence: None,
            invite_version: None,
            valid_from: None,
            valid_until: None,
            depots: None,
            unix: None,
            depot_state: None,
            earlier: None,
            name: None,
            references: None,
            all: None,
        }
    }
}

fn event_to(e: CoreEvent) -> RadioEvent {
    use RadioEventKind as K;
    match e {
        CoreEvent::Queued {
            channel,
            id,
            reference,
            sender_ts,
            text,
        } => RadioEvent {
            channel,
            id: Some(id_to(&id)),
            reference: Some(reference.to_vec()),
            sender_ts: Some(sender_ts),
            text: Some(text),
            ..RadioEvent::empty(K::Queued)
        },
        CoreEvent::State { channel, id, state } => RadioEvent {
            channel,
            id: Some(id_to(&id)),
            state: Some(state_to(state)),
            ..RadioEvent::empty(K::State)
        },
        CoreEvent::Refused {
            channel,
            reference,
            reason,
        } => RadioEvent {
            channel,
            reference: Some(reference.to_vec()),
            reason: Some(refusal_to(reason)),
            ..RadioEvent::empty(K::Refused)
        },
        CoreEvent::DepotNotStoring { channel, depot } => RadioEvent {
            channel,
            depot: Some(depot.0.to_vec()),
            ..RadioEvent::empty(K::DepotNotStoring)
        },
        CoreEvent::DepotStoring { channel, depot } => RadioEvent {
            channel,
            depot: Some(depot.0.to_vec()),
            ..RadioEvent::empty(K::DepotStoring)
        },
        CoreEvent::Heard {
            channel,
            received,
            payload,
        } => RadioEvent {
            channel,
            received: Some(received),
            payload: Some(payload),
            ..RadioEvent::empty(K::Heard)
        },
        CoreEvent::Message {
            channel,
            id,
            sender_ts,
            source,
            rx,
            text,
        } => RadioEvent {
            channel,
            id: Some(id_to(&id)),
            sender_ts: Some(sender_ts),
            source: Some(source_to(source)),
            snr_x4: rx.map(|m| m.snr_x4),
            rssi: rx.map(|m| m.rssi),
            text: Some(text),
            ..RadioEvent::empty(K::Message)
        },
        CoreEvent::Gap {
            channel,
            sender_prefix,
            epoch,
            sequence,
        } => RadioEvent {
            channel,
            sender_prefix: Some(sender_prefix.to_vec()),
            epoch: Some(epoch),
            sequence: Some(sequence),
            ..RadioEvent::empty(K::Gap)
        },
        CoreEvent::InviteUpdate {
            channel,
            version,
            valid_until,
            depots,
        } => RadioEvent {
            channel,
            invite_version: Some(version),
            valid_until: Some(valid_until),
            depots: Some(depots.iter().map(|d| d.0.to_vec()).collect()),
            ..RadioEvent::empty(K::InviteUpdate)
        },
        CoreEvent::CheckedAt {
            channel,
            depot,
            unix,
        } => RadioEvent {
            channel,
            depot: Some(depot.0.to_vec()),
            unix,
            ..RadioEvent::empty(K::CheckedAt)
        },
        CoreEvent::StorageFault => RadioEvent::empty(K::StorageFault),
        CoreEvent::StorageRecovered => RadioEvent::empty(K::StorageRecovered),
        CoreEvent::DepotState { channel, state } => RadioEvent {
            channel,
            depot_state: Some(depot_state_to(state)),
            ..RadioEvent::empty(K::DepotState)
        },
        CoreEvent::EarlierOnDepot {
            channel,
            depot,
            earlier,
        } => RadioEvent {
            channel,
            depot: Some(depot.0.to_vec()),
            earlier: Some(earlier),
            ..RadioEvent::empty(K::EarlierOnDepot)
        },
        CoreEvent::Channel {
            channel,
            invite_version,
            valid_from,
            valid_until,
            depots,
            name,
        } => RadioEvent {
            channel,
            invite_version: Some(invite_version),
            valid_from: Some(valid_from),
            valid_until: Some(valid_until),
            depots: Some(depots.iter().map(|d| d.0.to_vec()).collect()),
            name: Some(name),
            ..RadioEvent::empty(K::Channel)
        },
        CoreEvent::ChannelRemoved { channel } => RadioEvent {
            channel,
            ..RadioEvent::empty(K::ChannelRemoved)
        },
        CoreEvent::References {
            channel,
            references,
        } => RadioEvent {
            channel,
            references: Some(
                references
                    .into_iter()
                    .map(|(reference, id)| RadioReference {
                        reference: reference.to_vec(),
                        id: id_to(&id),
                    })
                    .collect(),
            ),
            ..RadioEvent::empty(K::References)
        },
        CoreEvent::ReportDone { all, channel } => RadioEvent {
            channel,
            all: Some(all),
            ..RadioEvent::empty(K::ReportDone)
        },
    }
}

/// Decodes an event in format 1 or format 2. None for a kind this version
/// does not know.
#[frb(sync)]
pub fn decode_event(bytes: Vec<u8>) -> Result<Option<RadioEvent>, MkError> {
    Ok(CoreEvent::decode(&bytes)?.map(event_to))
}

/// One complete journal event from the reader: its sequence and encoded
/// event bytes.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RadioEventRecord {
    pub sequence: u32,
    pub bytes: Vec<u8>,
}

/// Reassembles journal `EVENT` pushes from `PUSH_CODE_MESHKEEP` frames.
#[frb(opaque)]
pub struct RadioEventReader {
    inner: CoreEventReader,
}

impl RadioEventReader {
    /// `next` is the next sequence expected, matching the `READ_EVENTS`
    /// cursor. Pass 0 to read from the start of the journal.
    #[frb(sync)]
    pub fn new(next: u32) -> RadioEventReader {
        RadioEventReader {
            inner: CoreEventReader::new(next),
        }
    }

    /// The next sequence expected.
    #[frb(sync)]
    pub fn next_sequence(&self) -> u32 {
        self.inner.next_sequence()
    }

    /// A part was lost, out of order or beyond the expected sequence: send
    /// `READ_EVENTS` from `next_sequence` and call `restart` with its reply.
    #[frb(sync)]
    pub fn needs_resync(&self) -> bool {
        self.inner.needs_resync()
    }

    /// Drops a partial event and clears the resync flag.
    #[frb(sync)]
    pub fn reset(&mut self, next: u32) {
        self.inner.reset(next);
    }

    /// Applies a `READ_EVENTS` reply: drops any partial event and clears
    /// the resync flag. `GAP` restarts at the reply's first sequence.
    #[frb(sync)]
    pub fn restart(&mut self, status: u8, reply: ProvReadEventsReply) {
        let r = CoreReadEventsReply {
            first_sequence: reply.first_sequence,
            next_sequence: reply.next_sequence,
        };
        self.inner.restart(status, &r);
    }

    /// Takes one frame read from the radio. A frame that completes the next
    /// expected event yields its sequence and event bytes; anything else
    /// yields none.
    #[frb(sync)]
    pub fn on_frame(&mut self, frame: Vec<u8>) -> Option<RadioEventRecord> {
        self.inner
            .on_frame(&frame)
            .map(|(sequence, bytes)| RadioEventRecord { sequence, bytes })
    }
}

/// Whether a `Send` that got no `OK` may be resent with the same reference.
#[frb(sync)]
pub fn radio_may_resend(
    sent_to: Vec<u8>,
    connected: Vec<u8>,
    caught_up: bool,
    queued_seen: bool,
) -> Result<bool, MkError> {
    let sent_to: [u8; 32] = fixed(&sent_to, "sent_to must be 32 bytes")?;
    let connected: [u8; 32] = fixed(&connected, "connected must be 32 bytes")?;
    Ok(core_client::may_resend(
        &sent_to,
        &connected,
        caught_up,
        queued_seen,
    ))
}
