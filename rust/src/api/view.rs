//! The channel view model: one ordered list per channel that every UI
//! renders the same way. Holds no clock: receive times are passed in.

use flutter_rust_bridge::frb;
use meshkeep_core::view::{ChannelView as CoreView, ViewItem as CoreItem};

use crate::api::error::MkError;
use crate::api::record::OpenedRecord;
use crate::api::record::{opened_from, RecordHeaderFields};
use crate::api::types::{MessageId, OutboxState, StreamKey};
use crate::convert::{fixed, id_from, id_to, state_from, state_to, stream_key_from, stream_key_to};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ViewItemKind {
    Message,
    /// Two messages claim one slot; both follow.
    Conflict,
    /// Sequences `gap_from` to `gap_to` have not arrived.
    Gap,
    /// More than 32 sequences are missing.
    UnknownMissing,
    /// A record of a version or kind this code cannot read.
    Unreadable,
    /// Older history was not pulled at catch-up.
    EarlierOnDepot,
}

/// One line of a channel, in display order. Only the fields of `kind` are
/// set.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ViewItem {
    pub kind: ViewItemKind,
    /// The fixed text a UI shows for this item, if it has one.
    pub label: Option<String>,
    /// Message.
    pub id: Option<MessageId>,
    pub text: Option<String>,
    pub sender_ts: Option<u32>,
    /// When this member first received it, Unix seconds.
    pub received: Option<u32>,
    /// For this member's own messages.
    pub state: Option<OutboxState>,
    /// Conflict: the two messages.
    pub conflict_a: Option<MessageId>,
    pub conflict_b: Option<MessageId>,
    /// Gap, UnknownMissing, Unreadable.
    pub stream: Option<StreamKey>,
    pub gap_from: Option<u32>,
    pub gap_to: Option<u32>,
    pub expired: Option<bool>,
    /// Unreadable.
    pub sequence: Option<u32>,
}

pub(crate) fn item_to(i: &CoreItem) -> ViewItem {
    let mut out = ViewItem {
        kind: ViewItemKind::EarlierOnDepot,
        label: i.label().map(String::from),
        id: None,
        text: None,
        sender_ts: None,
        received: None,
        state: None,
        conflict_a: None,
        conflict_b: None,
        stream: None,
        gap_from: None,
        gap_to: None,
        expired: None,
        sequence: None,
    };
    match i {
        CoreItem::Message {
            id,
            text,
            sender_ts,
            received,
            state,
        } => {
            out.kind = ViewItemKind::Message;
            out.id = Some(id_to(id));
            out.text = Some(text.clone());
            out.sender_ts = Some(*sender_ts);
            out.received = Some(*received);
            out.state = state.map(state_to);
        }
        CoreItem::Conflict { a, b } => {
            out.kind = ViewItemKind::Conflict;
            out.conflict_a = Some(id_to(a));
            out.conflict_b = Some(id_to(b));
        }
        CoreItem::Gap {
            stream,
            from,
            to,
            expired,
        } => {
            out.kind = ViewItemKind::Gap;
            out.stream = Some(stream_key_to(*stream));
            out.gap_from = Some(*from);
            out.gap_to = Some(*to);
            out.expired = Some(*expired);
        }
        CoreItem::UnknownMissing { stream } => {
            out.kind = ViewItemKind::UnknownMissing;
            out.stream = Some(stream_key_to(*stream));
        }
        CoreItem::Unreadable { stream, sequence } => {
            out.kind = ViewItemKind::Unreadable;
            out.stream = Some(stream_key_to(*stream));
            out.sequence = Some(*sequence);
        }
        CoreItem::EarlierOnDepot => {}
    }
    out
}

/// One channel's view.
#[frb(opaque)]
pub struct ChannelView {
    view: CoreView,
}

impl ChannelView {
    #[frb(sync)]
    pub fn new() -> ChannelView {
        ChannelView {
            view: CoreView::new(),
        }
    }

    /// A view that keeps at most `limit` sequences instead of the default.
    #[frb(sync)]
    pub fn with_limit(limit: u32) -> ChannelView {
        ChannelView {
            view: CoreView::with_limit(limit as usize),
        }
    }

    /// Adds an opened record, first received at `received_unix_s`.
    #[frb(sync)]
    pub fn insert_record(
        &mut self,
        opened: OpenedRecord,
        received_unix_s: u32,
    ) -> Result<(), MkError> {
        self.view
            .insert_record(&opened_from(&opened)?, received_unix_s);
        Ok(())
    }

    /// Adds a long message once decoded and its digest checked. `header` is
    /// that of any of its pieces.
    #[frb(sync)]
    pub fn insert_decoded(
        &mut self,
        header: RecordHeaderFields,
        digest: Vec<u8>,
        text: String,
        received_unix_s: u32,
    ) -> Result<(), MkError> {
        let hdr = meshkeep_core::record::RecordHeader {
            version: header.version,
            kind: header.kind,
            attempt: header.attempt,
            sender_prefix: fixed(&header.sender_prefix, "sender prefix must be 4 bytes")?,
            sender_epoch: header.sender_epoch,
            sequence: header.sequence,
            timestamp: header.timestamp,
        };
        self.view.insert_decoded(
            &hdr,
            fixed(&digest, "digest must be 8 bytes")?,
            &text,
            received_unix_s,
        );
        Ok(())
    }

    /// Adds one of this member's own messages when it is queued.
    #[frb(sync)]
    pub fn insert_own(
        &mut self,
        id: MessageId,
        sender_ts: u32,
        text: String,
        received_unix_s: u32,
    ) -> Result<(), MkError> {
        self.view
            .insert_own(&id_from(&id)?, sender_ts, &text, received_unix_s);
        Ok(())
    }

    /// Sets the outbox state shown for one of this member's messages, as
    /// reported by the outbox's `State` outputs.
    #[frb(sync)]
    pub fn set_state(&mut self, id: MessageId, state: Option<OutboxState>) -> Result<(), MkError> {
        self.view.set_state(&id_from(&id)?, state.map(state_from));
        Ok(())
    }

    /// Marks gaps of `stream` that end at or below `through` as expired.
    #[frb(sync)]
    pub fn mark_expired(&mut self, stream: StreamKey, through: u32) -> Result<(), MkError> {
        self.view.mark_expired(stream_key_from(&stream)?, through);
        Ok(())
    }

    /// Shows or hides the "earlier messages on the depot" line.
    #[frb(sync)]
    pub fn set_earlier_on_depot(&mut self, earlier: bool) {
        self.view.set_earlier_on_depot(earlier);
    }

    /// The channel in display order.
    #[frb(sync)]
    pub fn items(&self) -> Vec<ViewItem> {
        self.view.items().iter().map(item_to).collect()
    }
}
