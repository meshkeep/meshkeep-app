//! Invites (wire format section 9) and region names.

use flutter_rust_bridge::frb;
use meshkeep_core::invite::Invite as CoreInvite;
use meshkeep_core::keys::ChannelSecret;

use crate::api::error::MkError;
use crate::api::rng::MkRng;
use crate::api::types::InviteTerms;
use crate::convert::{depot_ids, fixed};

/// An invite to an event channel. It carries the channel secret: anyone
/// holding it is a member.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Invite {
    pub version: u16,
    /// 16 bytes.
    pub secret: Vec<u8>,
    /// Validity window, Unix seconds, both ends included.
    pub valid_from: u32,
    pub valid_until: u32,
    /// Depot IDs, 4 bytes each, at most 8.
    pub depots: Vec<Vec<u8>>,
    /// Empty, or `#` and 1 to 29 of `a-z`, `0-9`, `-`.
    pub region: String,
    pub event_name: String,
    /// The depots' ESP-NOW channel, 1 to 13. Null or 1 means the default.
    pub espnow_channel: Option<u8>,
}

pub(crate) fn to_core(i: &Invite) -> Result<CoreInvite, MkError> {
    let mut depots = heapless::Vec::new();
    for d in depot_ids(&i.depots)? {
        depots
            .push(d)
            .map_err(|_| MkError::argument("at most 8 depots"))?;
    }
    let mut region = heapless::String::new();
    region
        .push_str(&i.region)
        .map_err(|_| MkError::from(meshkeep_core::Error::TooLong))?;
    let mut event_name = heapless::String::new();
    event_name
        .push_str(&i.event_name)
        .map_err(|_| MkError::from(meshkeep_core::Error::TooLong))?;
    Ok(CoreInvite {
        version: i.version,
        secret: ChannelSecret(fixed(&i.secret, "secret must be 16 bytes")?),
        valid_from: i.valid_from,
        valid_until: i.valid_until,
        depots,
        region,
        event_name,
        espnow_channel: i.espnow_channel,
    })
}

pub(crate) fn from_core(i: &CoreInvite) -> Invite {
    Invite {
        version: i.version,
        secret: i.secret.0.to_vec(),
        valid_from: i.valid_from,
        valid_until: i.valid_until,
        depots: i.depots.iter().map(|d| d.0.to_vec()).collect(),
        region: i.region.as_str().into(),
        event_name: i.event_name.as_str().into(),
        espnow_channel: i.espnow_channel,
    }
}

/// Parses the text form (`MESHKEEP:` and base32). Trims whitespace and
/// accepts either case.
#[frb(sync)]
pub fn parse_invite(text: String) -> Result<Invite, MkError> {
    Ok(from_core(&CoreInvite::from_text(&text)?))
}

/// The text form of an invite. Fails if a field breaks the rules.
#[frb(sync)]
pub fn build_invite(invite: Invite) -> Result<String, MkError> {
    let core = to_core(&invite)?;
    // to_bytes checks the region; to_text does not.
    core.to_bytes()?;
    Ok(core.to_text())
}

/// Decodes the binary form.
#[frb(sync)]
pub fn invite_from_bytes(bytes: Vec<u8>) -> Result<Invite, MkError> {
    Ok(from_core(&CoreInvite::from_bytes(&bytes)?))
}

/// Encodes the binary form, as carried in a QR code or a depot channel.
#[frb(sync)]
pub fn invite_to_bytes(invite: Invite) -> Result<Vec<u8>, MkError> {
    Ok(to_core(&invite)?.to_bytes()?)
}

/// True if `unix_s` is inside the validity window.
#[frb(sync)]
pub fn invite_is_valid_at(invite: Invite, unix_s: u32) -> Result<bool, MkError> {
    Ok(to_core(&invite)?.is_valid_at(unix_s))
}

/// True if `newer` is a later version of `older` for the same secret.
#[frb(sync)]
pub fn invite_replaces(newer: Invite, older: Invite) -> Result<bool, MkError> {
    Ok(to_core(&newer)?.replaces(&to_core(&older)?))
}

/// What the outbox takes from an invite: its depots, window and region key.
#[frb(sync)]
pub fn invite_terms(invite: Invite) -> Result<InviteTerms, MkError> {
    let core = to_core(&invite)?;
    let region_key = if core.region.is_empty() {
        None
    } else {
        Some(meshkeep_core::region_key(&core.region)?.to_vec())
    };
    Ok(InviteTerms {
        depots: invite.depots,
        valid_from: core.valid_from,
        valid_until: core.valid_until,
        region_key,
    })
}

/// Checks a region name.
#[frb(sync)]
pub fn validate_region(name: String) -> Result<(), MkError> {
    Ok(meshkeep_core::validate_region(&name)?)
}

/// Makes a region name from an event name, with a random suffix.
#[frb(sync)]
pub fn generate_region(event_name: String, rng: &mut MkRng) -> String {
    meshkeep_core::generate_region(&event_name, rng)
        .as_str()
        .into()
}

/// A new random 16-byte channel secret for an organiser's invite.
#[frb(sync)]
pub fn new_channel_secret(rng: &mut MkRng) -> Vec<u8> {
    use rand_core::RngCore;
    let mut s = [0u8; 16];
    rng.fill_bytes(&mut s);
    s.to_vec()
}
