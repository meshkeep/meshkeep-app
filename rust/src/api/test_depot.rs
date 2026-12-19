//! A depot for the app's tests: meshkeep-core's sub-protocol server over a
//! small node that holds depot channel records by the provisioning rules
//! (wire format section 8). Not used by the app.

use flutter_rust_bridge::frb;
use meshkeep_core::depot::DepotChannelRecord;
use meshkeep_core::proto::{
    Backend, ChannelRead, Config, DepotInfo, HelloInfo, Server, StatusInfo, Transport, CAP_DEPOT,
    CFG_DEPOT_CHANNEL, CFG_DEPOT_REMOVE,
};
use meshkeep_core::time::Now;

use crate::api::error::MkError;
use crate::api::rng::MkRng;

const ERR_INPUT: i32 = -5;
const ERR_FULL: i32 = -8;

struct Held {
    record: Vec<u8>,
    epoch: u16,
}

struct Node {
    held: Vec<Held>,
    next_epoch: u16,
}

impl Backend for Node {
    fn hello(&self) -> HelloInfo {
        HelloInfo {
            abi_version: 3,
            capabilities: CAP_DEPOT,
            command_version: 0x81,
            event_version: 0x81,
            roles: 0,
            faults: 0,
            clock: 0,
            journal_id: 1,
            first_sequence: 0,
            next_sequence: 0,
        }
    }

    fn status(&self) -> StatusInfo {
        StatusInfo::default()
    }

    fn depot_info(&self) -> DepotInfo {
        DepotInfo {
            channels: self.held.len() as u8,
            store_state: 0,
            store_bytes: 65536,
            store_used: 0,
            running_s: 1,
            faults: 0,
        }
    }

    fn configure(&mut self, _now: Now, kind: u8, bytes: &[u8]) -> Result<(), i32> {
        match kind {
            CFG_DEPOT_CHANNEL => {
                let new = DepotChannelRecord::from_bytes(bytes).map_err(|_| ERR_INPUT)?;
                for h in &mut self.held {
                    let old = DepotChannelRecord::from_bytes(&h.record).map_err(|_| ERR_INPUT)?;
                    if old.keys.depot_id == new.keys.depot_id {
                        if !new.same_keys(&old.keys) {
                            return Err(ERR_INPUT);
                        }
                        h.record = bytes.to_vec();
                        return Ok(());
                    }
                    if old.keys.channel_hash == new.keys.channel_hash
                        && old.keys.depot == new.keys.depot
                    {
                        return Err(ERR_INPUT);
                    }
                }
                if self.held.len() >= 9 {
                    return Err(ERR_FULL);
                }
                self.next_epoch = self.next_epoch.wrapping_add(1);
                self.held.push(Held {
                    record: bytes.to_vec(),
                    epoch: self.next_epoch,
                });
                Ok(())
            }
            CFG_DEPOT_REMOVE if bytes.len() == 4 => {
                self.held.retain(|h| h.record[1..5] != *bytes);
                Ok(())
            }
            _ => Err(ERR_INPUT),
        }
    }

    fn depot_channel(&self, index: u8) -> Option<ChannelRead> {
        let h = self.held.get(usize::from(index))?;
        let rec = DepotChannelRecord::from_bytes(&h.record).ok()?;
        Some(ChannelRead {
            hash: rec.keys.channel_hash,
            depot_id: rec.keys.depot_id.0,
            epoch: h.epoch,
            held: 0,
            oldest_s: 0,
            path_count: rec.area_paths.len() as u8,
            digest: rec.paths_digest(),
        })
    }

    /// Two entries for a held channel, newest first: an idle zero-hop one and
    /// one with 3 new prefixes along area path 1.
    fn depot_announcements(&self, index: u8, out: &mut Vec<u8>) {
        if usize::from(index) < self.held.len() {
            out.push(2);
            out.extend_from_slice(&[0x5A, 0, 0, 0, 1, 1, 3]);
            out.extend_from_slice(&[0x1E, 0, 0, 0, 0, 0, 0]);
        }
    }
}

/// A depot the app can provision, for tests.
#[frb(opaque)]
pub struct TestDepot {
    server: Server,
    node: Node,
    rng: MkRng,
    mono: u64,
}

// SAFETY: TestDepot is only reached through flutter_rust_bridge's lock,
// which serializes every call. The core Server holds an Rc for its optional
// journal, which TestDepot never attaches.
unsafe impl Send for TestDepot {}
unsafe impl Sync for TestDepot {}

impl TestDepot {
    /// An empty depot with no password. `espnow` says whether it has ESP-NOW.
    #[frb(sync)]
    pub fn new(espnow: bool, seed: u64) -> TestDepot {
        let mut server = Server::new(Config {
            depot: true,
            espnow,
            member: false,
        });
        server.start(Now::new(0, None));
        TestDepot {
            server,
            node: Node {
                held: Vec::new(),
                next_epoch: 0x100,
            },
            rng: MkRng::seeded(seed),
            mono: 0,
        }
    }

    /// Moves the depot's monotonic clock to `mono_ms`.
    #[frb(sync)]
    pub fn set_time(&mut self, mono_ms: u64) {
        self.mono = mono_ms;
        self.server.tick(Now::new(mono_ms, None));
    }

    /// One frame from the client over `transport` (0 serial, 1 BLE, 2 own
    /// access point, 3 station network). Returns the frames the depot sends
    /// back: one for a Meshkeep frame, none for a stock one.
    #[frb(sync)]
    pub fn rx(&mut self, transport: u8, frame: Vec<u8>) -> Result<Vec<Vec<u8>>, MkError> {
        let tr = Transport::from_u8(transport).ok_or_else(|| MkError::argument("transport"))?;
        let now = Now::new(self.mono, None);
        self.server
            .rx(now, tr, 0, &frame, &mut self.node, &mut self.rng);
        while self.server.poll_output().is_some() {
            self.server.persist_done(now, true);
        }
        let mut out = Vec::new();
        while let Some(r) = self.server.poll() {
            out.push(r.frame);
        }
        Ok(out)
    }

    /// Depot channels held.
    #[frb(sync)]
    pub fn channels(&self) -> u8 {
        self.node.held.len() as u8
    }

    /// The store epoch of the channel under `depot_id`, if held.
    #[frb(sync)]
    pub fn epoch_of(&self, depot_id: Vec<u8>) -> Option<u16> {
        self.node
            .held
            .iter()
            .find(|h| h.record[1..5] == depot_id[..])
            .map(|h| h.epoch)
    }

    /// Wipes the depot as `DEPOT_RESET` does: channels, password, settings.
    #[frb(sync)]
    pub fn reboot_after_wipe(&mut self, espnow: bool) {
        self.server = Server::new(Config {
            depot: true,
            espnow,
            member: false,
        });
        self.server.start(Now::new(self.mono, None));
        self.node.held.clear();
    }
}
