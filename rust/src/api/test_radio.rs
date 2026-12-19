//! A Meshkeep companion radio for the app's tests: meshkeep-core's
//! sub-protocol server in the member role, with a small node that holds
//! channels and an in-memory journal. Not used by the app.

use flutter_rust_bridge::frb;
use meshkeep_core::api::{Command, Event};
use meshkeep_core::invite::Invite;
use meshkeep_core::keys::channel_hash;
use meshkeep_core::proto::{
    Backend, ChannelRead, Config, DepotInfo, HelloInfo, JournalHandle, Server, StatusInfo,
    Transport, CFG_INVITE, CFG_REMOVE_CHANNEL,
};
use meshkeep_core::time::Now;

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

struct RadioNode {
    channels: Vec<HeldChannel>,
    hello: HelloConfig,
    journal: JournalHandle,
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

    fn command(&mut self, _now: Now, cmd: &[u8]) -> Result<(), i32> {
        let cmd = Command::decode(cmd).map_err(|_| -5i32)?;
        match cmd {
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
        let now = Now::new(self.mono, None);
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
