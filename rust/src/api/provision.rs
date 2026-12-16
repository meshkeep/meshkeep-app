//! Depot provisioning helpers (wire format section 8): the depot channel
//! record, its digest, and the invite reissued with a depot pinned. The ops
//! themselves are framed in Dart (`lib/meshkeep/provision/`).

use flutter_rust_bridge::frb;
use meshkeep_core::depot::DepotChannelRecord;
use meshkeep_core::keys::ChannelSecret;

use crate::api::error::MkError;
use crate::api::invite::{from_core, to_core, Invite};
use crate::convert::{depot_id as parse_depot_id, fixed};

/// The record for depot `depot_id` of the channel with this 16-byte secret.
/// Each area path is `path_len || path`; at most 8, each path at most 32
/// bytes.
#[frb(sync)]
pub fn depot_record(
    secret: Vec<u8>,
    depot_id: Vec<u8>,
    area_paths: Vec<Vec<u8>>,
) -> Result<Vec<u8>, MkError> {
    let secret = ChannelSecret(fixed(&secret, "secret must be 16 bytes")?);
    let d = parse_depot_id(&depot_id)?;
    let refs: Vec<&[u8]> = area_paths.iter().map(|p| p.as_slice()).collect();
    Ok(meshkeep_core::depot::depot_record(&secret, d, &refs)?)
}

/// The 4-byte area paths digest of a record, as `DEPOT_CHANNEL` reports it.
#[frb(sync)]
pub fn depot_record_digest(record: Vec<u8>) -> Result<Vec<u8>, MkError> {
    Ok(DepotChannelRecord::from_bytes(&record)?
        .paths_digest()
        .to_vec())
}

/// The invite reissued with `depot_id` pinned: one version higher, the rest
/// kept. Fails if the depot is already listed or 8 are.
#[frb(sync)]
pub fn invite_with_depot(invite: Invite, depot_id: Vec<u8>) -> Result<Invite, MkError> {
    let d = parse_depot_id(&depot_id)?;
    Ok(from_core(&to_core(&invite)?.with_depot(d)?))
}
