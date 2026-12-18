//! Packets and records other stations would produce, for the app's tests.
//!
//! The app never calls these. They let a Dart test play the mesh around a
//! [`crate::api::member::Member`] (a repeater passing a flood back, a depot
//! announcing what it holds) without a depot of its own.

use flutter_rust_bridge::frb;
use meshkeep_core::depot::store::MemStore;
use meshkeep_core::depot::{Depot, DepotOutput};
use meshkeep_core::identity::content_hash;
use meshkeep_core::keys::{ChannelSecret, DepotChannelKeys, MemberKeys};
use meshkeep_core::link::{self, Announce, LinkHeader, LinkKind};
use meshkeep_core::raw::{RawPacket, Route, PT_RAW_CUSTOM};
use meshkeep_core::sync::{MemberSync, SyncTimers};
use meshkeep_core::types::{Path, StoreEpoch};

use crate::api::error::MkError;
use crate::api::rng::MkRng;
use crate::convert::{depot_id, fixed};

fn keys(secret: &[u8]) -> Result<MemberKeys, MkError> {
    Ok(MemberKeys::derive(&ChannelSecret(fixed(
        secret,
        "secret must be 16 bytes",
    )?)))
}

fn decode(raw: &[u8]) -> Result<RawPacket, MkError> {
    Ok(RawPacket::decode(raw)?)
}

/// The payload of the raw packet `raw`: what the companion decrypts and
/// queues as channel data when it holds the channel in a slot.
#[frb(sync)]
pub fn testkit_payload(raw: Vec<u8>) -> Result<Vec<u8>, MkError> {
    Ok(decode(&raw)?.payload.to_vec())
}

/// `raw` as heard after two repeaters passed it on: a flood with the same
/// payload and a two-hop path.
#[frb(sync)]
pub fn testkit_echo(raw: Vec<u8>) -> Result<Vec<u8>, MkError> {
    let p = decode(&raw)?;
    let echo = RawPacket {
        route: Route::Flood,
        payload_type: p.payload_type,
        path: Path::from_wire(0x02, &[0x12, 0x34])?,
        payload: p.payload,
    };
    Ok(echo.encode()?.to_vec())
}

/// A zero-hop announcement from `depot` in `epoch` with send counter
/// `counter`, listing the content-hash prefixes of the raw packets in
/// `listed`, in that order.
#[frb(sync)]
pub fn testkit_announcement(
    secret: Vec<u8>,
    depot: Vec<u8>,
    epoch: u16,
    counter: u32,
    depot_time: u32,
    listed: Vec<Vec<u8>>,
) -> Result<Vec<u8>, MkError> {
    let keys = keys(&secret)?;
    let depot = depot_id(&depot)?;
    let mut prefixes = heapless::Vec::new();
    for raw in &listed {
        let p = decode(raw)?;
        prefixes
            .push(content_hash(&p.payload).prefix())
            .map_err(|_| MkError::argument("too many packets listed"))?;
    }
    let ann = Announce {
        depot_time,
        oldest_age: 0,
        held: listed.len() as u16,
        newest_index: listed.len() as u32,
        fingerprint: 0,
        via: Path::from_wire(0, &[])?,
        prefixes,
    };
    let hdr = LinkHeader {
        kind: LinkKind::Announce,
        depot,
        epoch: StoreEpoch(epoch),
        n: counter.to_le_bytes(),
    };
    let payload = link::seal(&keys.link(depot), &hdr, 0, &ann.encode_body(), true, 0)?;
    let raw = RawPacket {
        route: Route::Direct,
        payload_type: PT_RAW_CUSTOM,
        path: Path::from_wire(0, &[])?,
        payload: payload.iter().copied().collect(),
    };
    Ok(raw.encode()?.to_vec())
}

/// A member sync record for `depot` with `epoch` confirmed, as member sync
/// writes it once it has confirmed that epoch.
#[frb(sync)]
pub fn testkit_sync_record(
    secret: Vec<u8>,
    depot: Vec<u8>,
    epoch: u16,
) -> Result<Vec<u8>, MkError> {
    sync_record(&secret, &depot, epoch, false)
}

/// As [`testkit_sync_record`], with "earlier messages on the depot" set, as
/// after a catch-up that left older history on the depot.
#[frb(sync)]
pub fn testkit_sync_record_earlier(
    secret: Vec<u8>,
    depot: Vec<u8>,
    epoch: u16,
) -> Result<Vec<u8>, MkError> {
    sync_record(&secret, &depot, epoch, true)
}

fn sync_record(secret: &[u8], depot: &[u8], epoch: u16, earlier: bool) -> Result<Vec<u8>, MkError> {
    let keys = keys(secret)?;
    let d = depot_id(depot)?;
    let mut rec = vec![2u8];
    rec.extend_from_slice(&d.0);
    rec.push(1);
    rec.extend_from_slice(&epoch.to_le_bytes());
    rec.extend_from_slice(&0u32.to_le_bytes());
    rec.push(0);
    rec.extend_from_slice(&0u32.to_le_bytes());
    rec.push(u8::from(earlier));
    // Checked against the core, so a format change shows here.
    let s = MemberSync::restore(keys, d, SyncTimers::default(), &rec)?;
    if s.epochs() != [StoreEpoch(epoch)] || s.earlier_on_depot() != earlier || s.record() != rec {
        return Err(MkError::argument("sync record format changed"));
    }
    Ok(rec)
}

/// A real depot with an in-memory store, for end-to-end tests. Persist
/// requests are answered at once as durable.
#[frb(opaque)]
pub struct TestkitDepot {
    inner: Depot<MemStore>,
    rng: MkRng,
}

impl TestkitDepot {
    fn settle(&mut self, now: u64, first: Vec<DepotOutput>) -> Vec<Vec<u8>> {
        let mut sent = Vec::new();
        let mut pending = first;
        loop {
            let mut again = Vec::new();
            for o in pending {
                match o {
                    DepotOutput::Transmit { raw, .. } => sent.push(raw.to_vec()),
                    DepotOutput::Persist => {
                        again.extend(self.inner.persist_done(now, true, &mut self.rng));
                    }
                    _ => {}
                }
            }
            if again.is_empty() {
                return sent;
            }
            pending = again;
        }
    }
}

/// A started depot for the channel with this 16-byte `secret` and 4-byte
/// `depot` ID, in a fresh in-memory store, first called at `mono_ms`. `seed`
/// fixes its random choices (its store epoch among them).
#[frb(sync)]
pub fn testkit_depot_new(
    secret: Vec<u8>,
    depot: Vec<u8>,
    seed: u64,
    mono_ms: u64,
) -> Result<TestkitDepot, MkError> {
    let keys = DepotChannelKeys::for_depot(
        &MemberKeys::derive(&ChannelSecret(fixed(&secret, "secret must be 16 bytes")?)),
        depot_id(&depot)?,
    );
    let store = MemStore::new(40, 4096).map_err(|_| MkError::argument("store geometry"))?;
    let mut d = TestkitDepot {
        inner: Depot::with_slot(keys, Vec::new(), store, 0),
        rng: MkRng::seeded(seed),
    };
    let out = d.inner.on_tick(mono_ms, &mut d.rng);
    d.settle(mono_ms, out);
    Ok(d)
}

/// The depot heard `raw` at `mono_ms`. Returns the raw packets it sends in
/// reply, in transmit order.
#[frb(sync)]
pub fn testkit_depot_on_raw(
    depot: &mut TestkitDepot,
    mono_ms: u64,
    raw: Vec<u8>,
) -> Result<Vec<Vec<u8>>, MkError> {
    let p = decode(&raw)?;
    let out = depot.inner.on_raw(mono_ms, &p, &mut depot.rng);
    Ok(depot.settle(mono_ms, out))
}

/// Runs the depot's timers at `mono_ms`. Returns the raw packets it sends.
#[frb(sync)]
pub fn testkit_depot_tick(depot: &mut TestkitDepot, mono_ms: u64) -> Vec<Vec<u8>> {
    let out = depot.inner.on_tick(mono_ms, &mut depot.rng);
    depot.settle(mono_ms, out)
}

/// The earliest monotonic time the depot needs a tick, if any.
#[frb(sync)]
pub fn testkit_depot_next_deadline(depot: &TestkitDepot) -> Option<u64> {
    depot.inner.next_deadline()
}

/// The depot's current store epoch, once it has one.
#[frb(sync)]
pub fn testkit_depot_epoch(depot: &TestkitDepot) -> Option<u16> {
    depot.inner.epoch().map(|e| e.0)
}

/// `seal_plan` at a lowered iteration count (100000 at least), so tests
/// run fast. The app never calls this.
#[frb(sync)]
pub fn testkit_seal_plan(
    plaintext: Vec<u8>,
    passphrase: String,
    iterations: u32,
    rng: &mut MkRng,
) -> Result<Vec<u8>, MkError> {
    crate::api::seal::seal_with(plaintext, passphrase, iterations, rng)
}
