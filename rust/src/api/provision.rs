//! Depot provisioning helpers (wire format section 8): the depot channel
//! record, its digest, and the invite reissued with a depot pinned. The ops
//! themselves are framed in Dart (`lib/meshkeep/provision/`).

use flutter_rust_bridge::frb;
use meshkeep_core::depot::DepotChannelRecord;
use meshkeep_core::keys::ChannelSecret;
use zeroize::Zeroizing;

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

// The sub-protocol client: meshkeep-core's sans-IO `proto::client`. Dart
// writes each `Send` frame, feeds every frame it reads to `on_frame`, and
// calls `on_timeout` when 2 s pass without the answer.

use meshkeep_core::proto::client::{
    self as core_client, ChannelReply, Client as CoreClient, Deframer as CoreDeframer,
    DepotInfoReply, Exchange as CoreExchange, Failure, HelloOutcome, HelloReply, Mode,
    ResetOutcome, Response, Step,
};
use meshkeep_core::types::DepotId;

/// A reply frame: `RESP_CODE_MESHKEEP || op || tag || status || body`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProvResponse {
    pub op: u8,
    pub tag: u8,
    pub status: u8,
    pub body: Vec<u8>,
}

/// Why an exchange gave up.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ProvFailure {
    /// Sent the most it may and heard nothing.
    NoReply,
    /// The depot kept losing track of a chunked transfer.
    Sequence,
}

/// What an exchange asks Dart to do next.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ProvStepKind {
    /// Write [`ProvStep::frame`].
    Send,
    /// Keep waiting.
    Wait,
    /// The reply is in [`ProvStep::response`].
    Done,
    /// Gave up: [`ProvStep::failure`].
    Failed,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProvStep {
    pub kind: ProvStepKind,
    /// The frame to write, for `Send`; empty otherwise.
    pub frame: Vec<u8>,
    pub response: Option<ProvResponse>,
    pub failure: Option<ProvFailure>,
}

fn step_to(s: Step) -> ProvStep {
    let mut out = ProvStep {
        kind: ProvStepKind::Wait,
        frame: Vec::new(),
        response: None,
        failure: None,
    };
    match s {
        Step::Send(f) => {
            out.kind = ProvStepKind::Send;
            out.frame = f;
        }
        Step::Wait => {}
        Step::Done(r) => {
            out.kind = ProvStepKind::Done;
            out.response = Some(ProvResponse {
                op: r.op,
                tag: r.tag,
                status: r.status,
                body: r.body.clone(),
            });
        }
        Step::Failed(f) => {
            out.kind = ProvStepKind::Failed;
            out.failure = Some(match f {
                Failure::NoReply => ProvFailure::NoReply,
                Failure::Sequence => ProvFailure::Sequence,
            });
        }
    }
    out
}

/// One request and its reply. Dropping it wipes any password it held.
#[frb(opaque)]
pub struct ProvExchange {
    inner: CoreExchange,
}

impl ProvExchange {
    #[frb(sync)]
    pub fn start(&mut self) -> ProvStep {
        step_to(self.inner.start())
    }

    /// A frame from the depot, whatever it is.
    #[frb(sync)]
    pub fn on_frame(&mut self, frame: Vec<u8>) -> ProvStep {
        step_to(self.inner.on_frame(&frame))
    }

    /// The reply timeout passed.
    #[frb(sync)]
    pub fn on_timeout(&mut self) -> ProvStep {
        step_to(self.inner.on_timeout())
    }
}

/// Builds exchanges. Holds the session's frame budget and the next tag.
#[frb(opaque)]
pub struct ProvClient {
    inner: CoreClient,
}

impl ProvClient {
    /// `f` is clamped to 64 to 173.
    #[frb(sync)]
    pub fn new(f: u32, first_tag: u8) -> ProvClient {
        ProvClient {
            inner: CoreClient::new(f as usize, first_tag),
        }
    }

    #[frb(sync)]
    pub fn hello(&mut self, event_version: u8) -> ProvExchange {
        ProvExchange {
            inner: self.inner.hello(event_version),
        }
    }

    #[frb(sync)]
    pub fn depot_info(&mut self) -> ProvExchange {
        ProvExchange {
            inner: self.inner.depot_info(),
        }
    }

    #[frb(sync)]
    pub fn unlock(&mut self, password: Vec<u8>) -> ProvExchange {
        let password = Zeroizing::new(password);
        ProvExchange {
            inner: self.inner.unlock(&password),
        }
    }

    #[frb(sync)]
    pub fn set_password(&mut self, password: Vec<u8>) -> ProvExchange {
        let password = Zeroizing::new(password);
        ProvExchange {
            inner: self.inner.set_password(&password),
        }
    }

    #[frb(sync)]
    pub fn depot_channel(&mut self, index: u8) -> ProvExchange {
        ProvExchange {
            inner: self.inner.depot_channel(index),
        }
    }

    /// `DEPOT_ANNOUNCEMENTS` for the channel at `index`.
    #[frb(sync)]
    pub fn depot_announcements(&mut self, index: u8) -> ProvExchange {
        ProvExchange {
            inner: self.inner.depot_announcements(index),
        }
    }

    /// `DEPOT_RESET`: USB or hardware serial only.
    #[frb(sync)]
    pub fn depot_reset(&mut self) -> ProvExchange {
        ProvExchange {
            inner: self.inner.depot_reset(),
        }
    }

    /// ESP-NOW (0 off, 1 on) and, if given, its channel.
    #[frb(sync)]
    pub fn depot_settings(&mut self, espnow: u8, channel: Option<u8>) -> ProvExchange {
        ProvExchange {
            inner: self.inner.depot_settings(espnow, channel),
        }
    }

    /// `CONFIGURE` kind 1: add or replace a depot channel from its record.
    #[frb(sync)]
    pub fn configure_depot_channel(&mut self, record: Vec<u8>) -> ProvExchange {
        ProvExchange {
            inner: self.inner.configure_depot_channel(&record),
        }
    }

    /// `CONFIGURE` kind 4: remove a depot channel.
    #[frb(sync)]
    pub fn configure_depot_remove(&mut self, depot_id: Vec<u8>) -> Result<ProvExchange, MkError> {
        let d: DepotId = parse_depot_id(&depot_id)?;
        Ok(ProvExchange {
            inner: self.inner.configure_depot_remove(d),
        })
    }
}

/// `HELLO`'s reply body.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProvHelloReply {
    pub protocol: u8,
    pub abi_version: u32,
    pub core_version: Vec<u16>,
    pub capabilities: u64,
    pub command_version: u8,
    pub event_version: u8,
    pub max_transfer: u16,
    pub roles: u8,
    pub faults: u8,
    pub clock: u8,
    pub journal_id: u32,
    pub first_sequence: u32,
    pub next_sequence: u32,
    /// The radio runs the depot role.
    pub depot: bool,
}

/// `HELLO`'s reply body; null if short or the magic is wrong.
#[frb(sync)]
pub fn parse_hello_reply(body: Vec<u8>) -> Option<ProvHelloReply> {
    let h = HelloReply::parse(&body)?;
    Some(ProvHelloReply {
        protocol: h.protocol,
        abi_version: h.abi_version,
        core_version: h.core_version.to_vec(),
        capabilities: h.capabilities,
        command_version: h.command_version,
        event_version: h.event_version,
        max_transfer: h.max_transfer,
        roles: h.roles,
        faults: h.faults,
        clock: h.clock,
        journal_id: h.journal_id,
        first_sequence: h.first_sequence,
        next_sequence: h.next_sequence,
        depot: h.depot(),
    })
}

/// `DEPOT_INFO`'s reply body.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProvDepotInfo {
    pub password_set: bool,
    pub unlocked: bool,
    /// 0 USB or hardware serial, 1 BLE, 2 the depot's access point.
    pub transport: u8,
    pub channels: u8,
    pub max_channels: u8,
    pub store_state: u8,
    pub store_bytes: u32,
    pub store_used: u32,
    pub running_s: u32,
    pub faults: u8,
    /// 0 off, 1 on; both this and `espnow_channel` 0 means no ESP-NOW.
    pub espnow: u8,
    pub espnow_channel: u8,
}

#[frb(sync)]
pub fn parse_depot_info(body: Vec<u8>) -> Option<ProvDepotInfo> {
    let d = DepotInfoReply::parse(&body)?;
    Some(ProvDepotInfo {
        password_set: d.password_set,
        unlocked: d.unlocked,
        transport: d.transport,
        channels: d.channels,
        max_channels: d.max_channels,
        store_state: d.store_state,
        store_bytes: d.store_bytes,
        store_used: d.store_used,
        running_s: d.running_s,
        faults: d.faults,
        espnow: d.espnow,
        espnow_channel: d.espnow_channel,
    })
}

/// One depot channel as `DEPOT_CHANNEL` reports it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProvChannelRead {
    pub hash: u8,
    pub depot_id: Vec<u8>,
    pub epoch: u16,
    pub held: u32,
    pub oldest_s: u32,
    pub path_count: u8,
    pub digest: Vec<u8>,
}

/// `DEPOT_CHANNEL`'s reply body: how many the depot holds, and the one
/// asked for if any.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProvChannelReply {
    pub channels: u8,
    pub entry: Option<ProvChannelRead>,
}

#[frb(sync)]
pub fn parse_channel_reply(body: Vec<u8>) -> Option<ProvChannelReply> {
    let c = ChannelReply::parse(&body)?;
    Some(ProvChannelReply {
        channels: c.channels,
        entry: c.entry.map(|e| ProvChannelRead {
            hash: e.hash,
            depot_id: e.depot_id.to_vec(),
            epoch: e.epoch,
            held: e.held,
            oldest_s: e.oldest_s,
            path_count: e.path_count,
            digest: e.digest.to_vec(),
        }),
    })
}

/// Which `>` frames a [`ProvDeframer`] takes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ProvMode {
    /// Before the stock handshake is answered: only its two answers.
    Probe,
    /// A companion build: every frame.
    Companion,
    /// A repeater build: only Meshkeep and error frames, 2 to 176 bytes.
    Repeater,
}

fn mode_to(m: ProvMode) -> Mode {
    match m {
        ProvMode::Probe => Mode::Probe,
        ProvMode::Companion => Mode::Companion,
        ProvMode::Repeater => Mode::Repeater,
    }
}

/// What the stock handshake's answer showed: the build, as the deframer
/// mode to use from then on. Null if it is not an answer to the handshake.
#[frb(sync)]
pub fn build_from_handshake(frame: Vec<u8>) -> Option<ProvMode> {
    core_client::Build::from_handshake(&frame).map(|b| match b.deframer_mode() {
        Mode::Repeater => ProvMode::Repeater,
        _ => ProvMode::Companion,
    })
}

/// The stock `CMD_DEVICE_QUERY` that opens the handshake.
#[frb(sync)]
pub fn prov_device_query_frame() -> Vec<u8> {
    core_client::device_query_frame()
}

/// The stock `CMD_APP_START`, sent on a companion build after it.
#[frb(sync)]
pub fn prov_app_start_frame(app_name: String) -> Vec<u8> {
    core_client::app_start_frame(&app_name)
}

/// Takes frames off a serial byte stream.
#[frb(opaque)]
pub struct ProvDeframer {
    inner: CoreDeframer,
}

impl ProvDeframer {
    #[frb(sync)]
    pub fn new(mode: ProvMode) -> ProvDeframer {
        ProvDeframer {
            inner: CoreDeframer::new(mode_to(mode)),
        }
    }

    #[frb(sync)]
    pub fn set_mode(&mut self, mode: ProvMode) {
        self.inner.set_mode(mode_to(mode));
    }

    #[frb(sync)]
    pub fn reset(&mut self) {
        self.inner.reset();
    }

    #[frb(sync)]
    pub fn push(&mut self, bytes: Vec<u8>) {
        self.inner.push(&bytes);
    }

    /// The next whole frame, without its `>` and length.
    #[frb(sync)]
    pub fn next_frame(&mut self) -> Option<Vec<u8>> {
        self.inner.next_frame()
    }
}

// DEPOT_RESET (wire format section 8): what its answer means, what HELLO says
// about the radio, and when a reconnected depot shows the reset done. The
// rules are the core's; Dart does the link I/O and the reconnect loop.

/// What a `DEPOT_RESET` exchange ended in.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ProvResetKind {
    /// `OK`: the depot is erasing and will reboot.
    Wiped,
    /// No reply, `NO_SESSION` or a dropped link: reconnect and confirm.
    InProgress,
    /// Any other status, in [`ProvResetOutcome::status`].
    Refused,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ProvResetOutcome {
    pub kind: ProvResetKind,
    /// The refusing status; 0 otherwise.
    pub status: u8,
}

fn response_of(r: &ProvResponse) -> Response {
    Response {
        op: r.op,
        tag: r.tag,
        status: r.status,
        body: r.body.clone(),
    }
}

/// The outcome of the reset's reply; pass null when there was none (no
/// reply after the resends, or the link failed).
#[frb(sync)]
pub fn reset_outcome(reply: Option<ProvResponse>) -> ProvResetOutcome {
    let r = reply.as_ref().map(response_of);
    match ResetOutcome::from_reply(r.as_ref()) {
        ResetOutcome::Wiped => ProvResetOutcome {
            kind: ProvResetKind::Wiped,
            status: 0,
        },
        ResetOutcome::InProgress => ProvResetOutcome {
            kind: ProvResetKind::InProgress,
            status: 0,
        },
        ResetOutcome::Refused(s) => ProvResetOutcome {
            kind: ProvResetKind::Refused,
            status: s,
        },
    }
}

/// A reconnected depot's `DEPOT_INFO` shows the reset done: no password and
/// no channels.
#[frb(sync)]
pub fn reset_confirmed(info: ProvDepotInfo) -> bool {
    core_client::reset_confirmed(&DepotInfoReply {
        password_set: info.password_set,
        unlocked: info.unlocked,
        transport: info.transport,
        channels: info.channels,
        max_channels: info.max_channels,
        store_state: info.store_state,
        store_bytes: info.store_bytes,
        store_used: info.store_used,
        running_s: info.running_s,
        faults: info.faults,
        espnow: info.espnow,
        espnow_channel: info.espnow_channel,
    })
}

/// What `HELLO`'s answer says about the radio.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ProvHelloKind {
    /// A Meshkeep radio with the depot role.
    Depot,
    /// A Meshkeep radio without it.
    NoDepotRole,
    /// A repeater build answering `UNKNOWN_OP`: a depot whose store or core
    /// failed to start. It takes only `DEPOT_RESET`, sent without a session.
    StoppedDepot,
    /// Any other status, in [`ProvHelloOutcome::status`].
    Refused,
    /// `OK` with a body that does not parse.
    Unreadable,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProvHelloOutcome {
    pub kind: ProvHelloKind,
    /// The reply's status.
    pub status: u8,
}

/// Classifies `HELLO`'s reply; `repeater` is what the stock handshake showed.
#[frb(sync)]
pub fn hello_outcome(repeater: bool, reply: ProvResponse) -> ProvHelloOutcome {
    let build = if repeater {
        core_client::Build::Repeater
    } else {
        core_client::Build::Companion
    };
    let kind = match HelloOutcome::from_reply(build, &response_of(&reply)) {
        HelloOutcome::Depot(_) => ProvHelloKind::Depot,
        HelloOutcome::NoDepotRole => ProvHelloKind::NoDepotRole,
        HelloOutcome::StoppedDepot => ProvHelloKind::StoppedDepot,
        HelloOutcome::Refused(_) => ProvHelloKind::Refused,
        HelloOutcome::Unreadable => ProvHelloKind::Unreadable,
    };
    ProvHelloOutcome {
        kind,
        status: reply.status,
    }
}

/// After a reset in progress: tries at reconnecting, this far apart, about
/// [`reset_wait_ms`] in all with the handshake's own resends.
#[frb(sync)]
pub fn reset_reconnect_tries() -> u8 {
    core_client::RESET_RECONNECT_TRIES
}

#[frb(sync)]
pub fn reset_reconnect_interval_ms() -> u32 {
    core_client::RESET_RECONNECT_INTERVAL_MS as u32
}

#[frb(sync)]
pub fn reset_wait_ms() -> u32 {
    core_client::RESET_WAIT_MS as u32
}
