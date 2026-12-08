//! Packets and records other stations would produce, for the app's tests.
//!
//! The app never calls these. They let a Dart test play the mesh around a
//! [`crate::api::member::Member`] (a repeater passing a flood back, a depot
//! announcing what it holds) without a depot of its own.

use flutter_rust_bridge::frb;
use meshkeep_core::identity::content_hash;
use meshkeep_core::keys::{ChannelSecret, MemberKeys};
use meshkeep_core::link::{self, Announce, LinkHeader, LinkKind};
use meshkeep_core::raw::{RawPacket, Route, PT_RAW_CUSTOM};
use meshkeep_core::sync::{MemberSync, SyncTimers};
use meshkeep_core::types::{Path, StoreEpoch};

use crate::api::error::MkError;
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
    let keys = keys(&secret)?;
    let d = depot_id(&depot)?;
    let mut rec = vec![1u8];
    rec.extend_from_slice(&d.0);
    rec.push(1);
    rec.extend_from_slice(&epoch.to_le_bytes());
    rec.extend_from_slice(&0u32.to_le_bytes());
    rec.push(0);
    rec.extend_from_slice(&0u32.to_le_bytes());
    // Checked against the core, so a format change shows here.
    let s = MemberSync::restore(keys, d, SyncTimers::default(), &rec)?;
    if s.epochs() != [StoreEpoch(epoch)] || s.record() != rec {
        return Err(MkError::argument("sync record format changed"));
    }
    Ok(rec)
}
