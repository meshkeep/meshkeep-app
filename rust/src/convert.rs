//! Conversions between the bridge's owned types and meshkeep-core's.

use meshkeep_core::message::{MessageId as CoreId, SenderStream as CoreStream};
use meshkeep_core::outbox::OutboxState as CoreState;
use meshkeep_core::types::{DepotId, Prefix, StoreEpoch};

use crate::api::error::MkError;
use crate::api::types::{
    DepotEpoch, MessageId, OutboxState, OutboxStateKind, SenderStream, StreamKey,
};

pub(crate) fn fixed<const N: usize>(b: &[u8], what: &str) -> Result<[u8; N], MkError> {
    b.try_into().map_err(|_| MkError::argument(what))
}

pub(crate) fn depot_id(b: &[u8]) -> Result<DepotId, MkError> {
    Ok(DepotId(fixed(b, "depot ID must be 4 bytes")?))
}

pub(crate) fn depot_ids(v: &[Vec<u8>]) -> Result<Vec<DepotId>, MkError> {
    v.iter().map(|d| depot_id(d)).collect()
}

pub(crate) fn prefix(p: Prefix) -> Vec<u8> {
    p.0.to_vec()
}

pub(crate) fn id_to(id: &CoreId) -> MessageId {
    MessageId {
        sender_prefix: id.sender_prefix.to_vec(),
        sender_epoch: id.sender_epoch,
        sequence: id.sequence,
        digest: id.digest.to_vec(),
    }
}

pub(crate) fn id_from(id: &MessageId) -> Result<CoreId, MkError> {
    Ok(CoreId {
        sender_prefix: fixed(&id.sender_prefix, "sender prefix must be 4 bytes")?,
        sender_epoch: id.sender_epoch,
        sequence: id.sequence,
        digest: fixed(&id.digest, "digest must be 8 bytes")?,
    })
}

pub(crate) fn stream_key_to(k: ([u8; 4], u16)) -> StreamKey {
    StreamKey {
        sender_prefix: k.0.to_vec(),
        sender_epoch: k.1,
    }
}

pub(crate) fn stream_key_from(k: &StreamKey) -> Result<([u8; 4], u16), MkError> {
    Ok((
        fixed(&k.sender_prefix, "sender prefix must be 4 bytes")?,
        k.sender_epoch,
    ))
}

pub(crate) fn stream_to(s: CoreStream) -> SenderStream {
    SenderStream {
        epoch: s.epoch,
        next_sequence: s.next_sequence,
    }
}

pub(crate) fn stream_from(s: SenderStream) -> CoreStream {
    CoreStream {
        epoch: s.epoch,
        next_sequence: s.next_sequence,
    }
}

pub(crate) fn epoch_to(depot: DepotId, epoch: StoreEpoch) -> DepotEpoch {
    DepotEpoch {
        depot: depot.0.to_vec(),
        epoch: epoch.0,
    }
}

pub(crate) fn state_to(s: CoreState) -> OutboxState {
    let (kind, stored_depots, expired) = match s {
        CoreState::Queued => (OutboxStateKind::Queued, 0, false),
        CoreState::Sent => (OutboxStateKind::Sent, 0, false),
        CoreState::Waiting => (OutboxStateKind::Waiting, 0, false),
        CoreState::Checking => (OutboxStateKind::Checking, 0, false),
        CoreState::Held => (OutboxStateKind::Held, 0, false),
        CoreState::Stored(n) => (OutboxStateKind::Stored, n, false),
        CoreState::Retired { expired } => (OutboxStateKind::Retired, 0, expired),
        CoreState::Discarded => (OutboxStateKind::Discarded, 0, false),
    };
    OutboxState {
        kind,
        stored_depots,
        expired,
    }
}

pub(crate) fn state_from(s: OutboxState) -> CoreState {
    match s.kind {
        OutboxStateKind::Queued => CoreState::Queued,
        OutboxStateKind::Sent => CoreState::Sent,
        OutboxStateKind::Waiting => CoreState::Waiting,
        OutboxStateKind::Checking => CoreState::Checking,
        OutboxStateKind::Held => CoreState::Held,
        OutboxStateKind::Stored => CoreState::Stored(s.stored_depots),
        OutboxStateKind::Retired => CoreState::Retired { expired: s.expired },
        OutboxStateKind::Discarded => CoreState::Discarded,
    }
}
