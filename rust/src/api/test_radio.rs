//! A Meshkeep companion radio for the app's tests: meshkeep-core's
//! sub-protocol server in the member role, with a small node that holds
//! channels and an in-memory journal. Not used by the app.

use flutter_rust_bridge::frb;
use meshkeep_core::api::{Command, Event};
use meshkeep_core::invite::Invite;
use meshkeep_core::keys::channel_hash;
use meshkeep_core::outbox::{OutboxState, Refusal};
use meshkeep_core::proto::{
    Backend, ChannelRead, Config, DepotInfo, HelloInfo, JournalHandle, Server, StatusInfo,
    Transport, CFG_INVITE, CFG_REMOVE_CHANNEL,
};
use meshkeep_core::time::Now;
use meshkeep_core::MessageId;

use crate::api::error::MkError;
use crate::api::rng::MkRng;
use crate::test_journal::MemJournal;

/// The journal size the test radio uses: enough for a record and one
/// rotation.
const JOURNAL_SIZE: u32 = 4096;

#[derive(Clone)]
struct HeldChannel {
    hash: u8,
    name: String,
    version: u16,
    valid_from: u32,
    valid_until: u32,
}

#[derive(Clone, Copy)]
struct HelloConfig {
    capabilities: u64,
    event_version: u8,
    command_version: u8,
}

#[derive(Clone)]
struct TestMessage {
    channel: u8,
    id: MessageId,
    sender_ts: u32,
    text: String,
    state: OutboxState,
}

#[derive(Clone)]
struct TestRef {
    channel: u8,
    reference: [u8; 12],
    id: MessageId,
    state: Option<OutboxState>,
}

struct RadioNode {
    channels: Vec<HeldChannel>,
    hello: HelloConfig,
    journal: JournalHandle,
    messages: Vec<TestMessage>,
    refs: Vec<TestRef>,
    next_sequence: u32,
}

impl RadioNode {
    fn channel_event(c: &HeldChannel) -> Vec<u8> {
        Event::Channel {
            channel: Some(c.hash),
            invite_version: c.version,
            valid_from: c.valid_from,
            valid_until: c.valid_until,
            depots: Vec::new(),
            name: c.name.clone(),
        }
        .encode()
    }

    fn append(&self, event: &[u8]) -> Result<u32, ()> {
        self.journal.append(event)
    }

    fn emit(&self, event: &Event) -> Result<(), i32> {
        self.append(&event.encode()).map(|_| ()).map_err(|()| -7)
    }

    fn held_channel(&self, channel: Option<u8>) -> Option<u8> {
        match channel {
            Some(ch) if self.channels.iter().any(|c| c.hash == ch) => Some(ch),
            None if self.channels.len() == 1 => Some(self.channels[0].hash),
            _ => None,
        }
    }

    fn new_id(&mut self, reference: [u8; 12], text: &str) -> MessageId {
        self.next_sequence = self.next_sequence.wrapping_add(1);
        let seq = self.next_sequence;
        let mut digest = [0u8; 8];
        let mut h = 0x811c_9dc5u32;
        for b in reference
            .iter()
            .chain(text.as_bytes())
            .chain(seq.to_le_bytes().iter())
        {
            h ^= u32::from(*b);
            h = h.wrapping_mul(0x0100_0193);
        }
        digest[0..4].copy_from_slice(&h.to_le_bytes());
        digest[4..8].copy_from_slice(&seq.to_le_bytes());
        MessageId {
            sender_prefix: [0x60, 0x61, 0x62, 0x63],
            sender_epoch: 0x0102,
            sequence: seq,
            digest,
        }
    }

    fn add_ref(&mut self, channel: u8, reference: [u8; 12], id: MessageId, state: OutboxState) {
        if reference == [0; 12] {
            return;
        }
        if let Some(r) = self
            .refs
            .iter_mut()
            .find(|r| r.channel == channel && r.reference == reference)
        {
            r.id = id;
            r.state = Some(state);
            return;
        }
        let count = self.refs.iter().filter(|r| r.channel == channel).count();
        if count >= 32 {
            if let Some(i) = self.refs.iter().position(|r| r.channel == channel) {
                self.refs.remove(i);
            }
        }
        self.refs.push(TestRef {
            channel,
            reference,
            id,
            state: Some(state),
        });
    }

    fn update_ref_state(&mut self, channel: u8, id: MessageId, state: OutboxState) {
        for r in &mut self.refs {
            if r.channel == channel && r.id == id {
                r.state = Some(state);
            }
        }
    }

    fn reference_for(&self, channel: u8, id: MessageId) -> [u8; 12] {
        self.refs
            .iter()
            .find(|r| r.channel == channel && r.id == id)
            .map_or([0; 12], |r| r.reference)
    }
}

impl Backend for RadioNode {
    fn hello(&self) -> HelloInfo {
        HelloInfo {
            abi_version: 9,
            capabilities: self.hello.capabilities,
            command_version: self.hello.command_version,
            event_version: self.hello.event_version,
            roles: 1,
            faults: 0,
            clock: 0,
            journal_id: 0,
            first_sequence: 0,
            next_sequence: 0,
        }
    }

    fn status(&self) -> StatusInfo {
        StatusInfo::default()
    }

    fn depot_info(&self) -> DepotInfo {
        DepotInfo::default()
    }

    fn configure(&mut self, _now: Now, _kind: u8, _bytes: &[u8]) -> Result<(), i32> {
        Err(-5)
    }

    fn configure_member(&mut self, _now: Now, kind: u8, bytes: &[u8]) -> Result<(), i32> {
        match kind {
            CFG_INVITE => {
                let text = core::str::from_utf8(bytes).map_err(|_| -5i32)?;
                let inv = Invite::from_text(text).map_err(|_| -5i32)?;
                let c = HeldChannel {
                    hash: channel_hash(&inv.secret),
                    name: inv.event_name.to_string(),
                    version: inv.version,
                    valid_from: inv.valid_from,
                    valid_until: inv.valid_until,
                };
                let event = RadioNode::channel_event(&c);
                self.channels.retain(|h| h.hash != c.hash);
                self.channels.push(c);
                self.append(&event).map_err(|_| -7i32)?;
                Ok(())
            }
            CFG_REMOVE_CHANNEL if bytes.len() == 1 => {
                let hash = bytes[0];
                self.channels.retain(|h| h.hash != hash);
                let event = Event::ChannelRemoved {
                    channel: Some(hash),
                }
                .encode();
                self.append(&event).map_err(|_| -7i32)?;
                Ok(())
            }
            _ => Err(-5),
        }
    }

    fn command(&mut self, now: Now, cmd: &[u8]) -> Result<(), i32> {
        let cmd = Command::decode(cmd).map_err(|_| -5i32)?;
        match cmd {
            Command::Send {
                channel,
                reference,
                text,
            } => {
                let hash = self.held_channel(channel).ok_or(-5i32)?;
                if text.len() > 101 {
                    self.emit(&Event::Refused {
                        channel: Some(hash),
                        reference,
                        reason: Refusal::TooLong,
                    })?;
                    return Ok(());
                }
                if reference != [0; 12] {
                    if let Some(entry) = self
                        .refs
                        .iter()
                        .find(|r| r.channel == hash && r.reference == reference)
                        .cloned()
                    {
                        if let Some(m) = self
                            .messages
                            .iter()
                            .find(|m| m.channel == hash && m.id == entry.id)
                            .cloned()
                        {
                            if !matches!(
                                m.state,
                                OutboxState::Discarded | OutboxState::Retired { .. }
                            ) {
                                self.update_ref_state(hash, m.id, m.state);
                                self.emit(&Event::Queued {
                                    channel: Some(hash),
                                    id: m.id,
                                    reference,
                                    sender_ts: m.sender_ts,
                                    text: m.text,
                                })?;
                                return Ok(());
                            }
                            self.emit(&Event::State {
                                channel: Some(hash),
                                id: m.id,
                                state: m.state,
                            })?;
                            return Ok(());
                        }
                        let state = entry.state.unwrap_or(OutboxState::Discarded);
                        self.emit(&Event::State {
                            channel: Some(hash),
                            id: entry.id,
                            state,
                        })?;
                        return Ok(());
                    }
                }
                let sender_ts = if now.wall() == 0 {
                    (now.mono / 1000) as u32
                } else {
                    now.wall()
                };
                let id = self.new_id(reference, text);
                let message = TestMessage {
                    channel: hash,
                    id,
                    sender_ts,
                    text: text.to_string(),
                    state: OutboxState::Queued,
                };
                self.messages.push(message.clone());
                self.add_ref(hash, reference, id, OutboxState::Queued);
                self.emit(&Event::Queued {
                    channel: Some(hash),
                    id,
                    reference,
                    sender_ts: message.sender_ts,
                    text: message.text,
                })?;
                Ok(())
            }
            Command::TryAgain { channel, id } => {
                let hash = self.held_channel(channel).ok_or(-5i32)?;
                if let Some(m) = self
                    .messages
                    .iter_mut()
                    .find(|m| m.channel == hash && m.id == id)
                {
                    if m.state == OutboxState::Held {
                        m.state = OutboxState::Waiting;
                        let state = m.state;
                        self.update_ref_state(hash, id, state);
                        self.emit(&Event::State {
                            channel: Some(hash),
                            id,
                            state,
                        })?;
                    }
                }
                Ok(())
            }
            Command::Discard { channel, id } => {
                let hash = self.held_channel(channel).ok_or(-5i32)?;
                if let Some(m) = self
                    .messages
                    .iter_mut()
                    .find(|m| m.channel == hash && m.id == id)
                {
                    if !matches!(
                        m.state,
                        OutboxState::Discarded
                            | OutboxState::Stored(_)
                            | OutboxState::Retired { .. }
                    ) {
                        m.state = OutboxState::Discarded;
                        self.update_ref_state(hash, id, OutboxState::Discarded);
                        self.emit(&Event::State {
                            channel: Some(hash),
                            id,
                            state: OutboxState::Discarded,
                        })?;
                    }
                }
                Ok(())
            }
            Command::ReportState { all, channel } => {
                let chosen: Vec<HeldChannel> = if all {
                    self.channels.clone()
                } else {
                    self.channels
                        .iter()
                        .filter(|c| Some(c.hash) == channel)
                        .cloned()
                        .collect()
                };
                for c in &chosen {
                    let ev = RadioNode::channel_event(c);
                    self.append(&ev).map_err(|_| -7i32)?;
                    let messages: Vec<TestMessage> = self
                        .messages
                        .iter()
                        .filter(|m| m.channel == c.hash)
                        .cloned()
                        .collect();
                    for m in messages {
                        self.emit(&Event::Queued {
                            channel: Some(c.hash),
                            id: m.id,
                            reference: self.reference_for(c.hash, m.id),
                            sender_ts: m.sender_ts,
                            text: m.text,
                        })?;
                        self.emit(&Event::State {
                            channel: Some(c.hash),
                            id: m.id,
                            state: m.state,
                        })?;
                    }
                    let references: Vec<([u8; 12], MessageId)> = self
                        .refs
                        .iter()
                        .filter(|r| r.channel == c.hash)
                        .map(|r| (r.reference, r.id))
                        .collect();
                    self.emit(&Event::References {
                        channel: Some(c.hash),
                        references,
                    })?;
                }
                let done = Event::ReportDone {
                    all,
                    channel: if all { Some(0) } else { channel },
                }
                .encode();
                self.append(&done).map_err(|_| -7i32)?;
                Ok(())
            }
            _ => Ok(()),
        }
    }

    fn depot_channel(&self, _index: u8) -> Option<ChannelRead> {
        None
    }

    fn depot_announcements(&self, _index: u8, _out: &mut Vec<u8>) {}
}

/// A Meshkeep radio for the app's tests.
#[frb(opaque)]
pub struct TestRadio {
    server: Server,
    node: RadioNode,
    rng: MkRng,
    mono: u64,
}

// SAFETY: TestRadio is only reached through flutter_rust_bridge's lock,
// which serializes every call. The core Server holds an Rc through the
// journal handle, which stays on one thread under that lock.
unsafe impl Send for TestRadio {}
unsafe impl Sync for TestRadio {}

fn storage_error() -> MkError {
    MkError {
        code: "Storage".into(),
        detail: "test radio journal".into(),
    }
}

fn new_journal(rng: &mut MkRng) -> Result<JournalHandle, MkError> {
    JournalHandle::open(Box::new(MemJournal::default()), JOURNAL_SIZE, rng)
        .map_err(|()| storage_error())
}

impl TestRadio {
    /// A companion radio with outbox and member sync capabilities and
    /// format 2 commands and events. `seed` fixes its journal ID.
    #[frb(sync)]
    pub fn new(seed: u64) -> Result<TestRadio, MkError> {
        Self::with_config(seed, 3, 0x82, 0x82)
    }

    /// A radio with the given `HELLO` capabilities, event version and
    /// command version.
    #[frb(sync)]
    pub fn with_config(
        seed: u64,
        capabilities: u64,
        event_version: u8,
        command_version: u8,
    ) -> Result<TestRadio, MkError> {
        let mut rng = MkRng::seeded(seed);
        let journal = new_journal(&mut rng)?;
        let mut server = Server::new(Config {
            depot: false,
            espnow: false,
            member: true,
        });
        server.set_journal(journal.clone());
        server.start(Now::new(0, None));
        let node = RadioNode {
            channels: Vec::new(),
            hello: HelloConfig {
                capabilities,
                event_version,
                command_version,
            },
            journal: journal.clone(),
            messages: Vec::new(),
            refs: Vec::new(),
            next_sequence: 0,
        };
        Ok(TestRadio {
            server,
            node,
            rng,
            mono: 0,
        })
    }

    /// Changes what `HELLO` advertises.
    #[frb(sync)]
    pub fn set_config(&mut self, capabilities: u64, event_version: u8, command_version: u8) {
        self.node.hello = HelloConfig {
            capabilities,
            event_version,
            command_version,
        };
    }

    /// Moves the radio's monotonic clock to `mono_ms`.
    #[frb(sync)]
    pub fn set_time(&mut self, mono_ms: u64) {
        self.mono = mono_ms;
        self.server.tick(Now::new(mono_ms, None));
    }

    /// One frame from the client over `transport` (0 serial, 1 BLE, 2 own
    /// access point, 3 station network). Returns the frames the radio sends
    /// back, replies and event pushes in order.
    #[frb(sync)]
    pub fn rx(&mut self, transport: u8, frame: Vec<u8>) -> Result<Vec<Vec<u8>>, MkError> {
        let tr = Transport::from_u8(transport).ok_or_else(|| MkError::argument("transport"))?;
        let base = Now::new(self.mono, None);
        let unix = self.server.unix(base);
        let now = Now::new(self.mono, unix);
        self.server
            .rx(now, tr, 0, &frame, &mut self.node, &mut self.rng);
        loop {
            let offered = match self.server.poll_output() {
                Some((_key, value)) => {
                    let _ = value.len();
                    true
                }
                None => false,
            };
            if !offered {
                break;
            }
            self.server.persist_done(now, true);
        }
        let mut out = Vec::new();
        while let Some(r) = self.server.poll() {
            out.push(r.frame);
        }
        Ok(out)
    }

    /// The radio grows to hold channel `hash` with `name`, with no journal
    /// event (the join has rotated out).
    #[frb(sync)]
    pub fn add_channel(&mut self, hash: u8, name: String) {
        self.node.channels.retain(|c| c.hash != hash);
        self.node.channels.push(HeldChannel {
            hash,
            name,
            version: 1,
            valid_from: 0,
            valid_until: u32::MAX,
        });
    }

    /// The radio joins channel `hash` with `name` and journals its `Channel`
    /// event.
    #[frb(sync)]
    pub fn join_channel(&mut self, hash: u8, name: String) -> Result<(), MkError> {
        let c = HeldChannel {
            hash,
            name,
            version: 1,
            valid_from: 0,
            valid_until: u32::MAX,
        };
        let event = RadioNode::channel_event(&c);
        self.node.append(&event).map_err(|()| storage_error())?;
        self.node.channels.retain(|h| h.hash != hash);
        self.node.channels.push(c);
        Ok(())
    }

    /// The radio leaves channel `hash` and journals its `ChannelRemoved`
    /// event.
    #[frb(sync)]
    pub fn leave_channel(&mut self, hash: u8) -> Result<(), MkError> {
        let event = Event::ChannelRemoved {
            channel: Some(hash),
        }
        .encode();
        self.node.append(&event).map_err(|()| storage_error())?;
        self.node.channels.retain(|h| h.hash != hash);
        Ok(())
    }

    /// Replaces the journal with a fresh one: a new ID and no events, as
    /// after recovery from damage or a long rotation.
    #[frb(sync)]
    pub fn reset_journal(&mut self) -> Result<(), MkError> {
        let old_id = self.node.journal.info().id;
        for _ in 0..8 {
            let journal = new_journal(&mut self.rng)?;
            if journal.info().id != old_id {
                self.node.journal = journal.clone();
                self.server.set_journal(journal);
                return Ok(());
            }
        }
        Err(storage_error())
    }

    /// Appends one encoded event to the journal.
    #[frb(sync)]
    pub fn append_event(&mut self, event: Vec<u8>) -> Result<u32, MkError> {
        if let Ok(Some(Event::State { channel, id, state })) = Event::decode(&event) {
            if let Some(m) = self
                .node
                .messages
                .iter_mut()
                .find(|m| m.id == id && channel.is_none_or(|ch| ch == m.channel))
            {
                m.state = state;
                let hash = m.channel;
                self.node.update_ref_state(hash, id, state);
            }
        }
        self.node.append(&event).map_err(|()| storage_error())
    }

    #[frb(sync)]
    pub fn journal_id(&self) -> u32 {
        self.node.journal.info().id
    }

    #[frb(sync)]
    pub fn first_sequence(&self) -> u32 {
        self.node.journal.info().first
    }

    #[frb(sync)]
    pub fn next_sequence(&self) -> u32 {
        self.node.journal.info().next
    }

    /// The Meshkeep wall clock at the radio's current monotonic time, once
    /// `SET_CLOCK` has set it.
    #[frb(sync)]
    pub fn unix_now(&self) -> Option<u32> {
        self.server.unix(Now::new(self.mono, None))
    }
}
