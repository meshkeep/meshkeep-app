//! The bridge API in Rust: the same calls the Dart test makes, with the same
//! fixed values, plus a member's outbox run on a fake clock.

use meshkeep_bridge::api::invite::{build_invite, invite_terms, parse_invite, Invite};
use meshkeep_bridge::api::keys::{channel_hash, ChannelKeys};
use meshkeep_bridge::api::member::{Member, OutboxOutputKind};
use meshkeep_bridge::api::record::{ContentKind, RecordContent, RecordHeaderFields};
use meshkeep_bridge::api::rng::MkRng;
use meshkeep_bridge::api::types::OutboxStateKind;
use meshkeep_bridge::api::view::{ChannelView, ViewItemKind};

const SECRET: [u8; 16] = [
    0x10, 0x21, 0x32, 0x43, 0x54, 0x65, 0x76, 0x87, 0x98, 0xa9, 0xba, 0xcb, 0xdc, 0xed, 0xfe, 0x0f,
];

pub const INVITE_TEXT: &str = include_str!("vectors/invite.txt");
pub const PAYLOAD_HEX: &str = include_str!("vectors/payload.hex");

fn invite() -> Invite {
    Invite {
        version: 3,
        secret: SECRET.to_vec(),
        valid_from: 1_767_225_600,
        valid_until: 1_767_830_400,
        depots: vec![vec![0xd0, 0xd1, 0xd2, 0xd3], vec![0xe0, 0xe1, 0xe2, 0xe3]],
        region: "#reading-half-k3f9".into(),
        event_name: "Reading Half".into(),
    }
}

fn header() -> RecordHeaderFields {
    RecordHeaderFields {
        version: 1,
        kind: 1,
        attempt: 0,
        sender_prefix: vec![0xa1, 0xb2, 0xc3, 0xd4],
        sender_epoch: 0x1234,
        sequence: 7,
        timestamp: 1_767_300_000,
    }
}

fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

#[test]
fn invite_round_trip_matches_vector() {
    let text = build_invite(invite()).unwrap();
    assert_eq!(text, INVITE_TEXT.trim());
    assert_eq!(parse_invite(text).unwrap(), invite());
}

#[test]
fn invite_errors_carry_the_core_code() {
    let e = parse_invite("MESHKEEP:AAAA".into()).unwrap_err();
    assert!(!e.code.is_empty());
    let e = ChannelKeys::from_secret(vec![1, 2, 3]).err().unwrap();
    assert_eq!(e.code, "Argument");
}

#[test]
fn seal_and_open_match_vector() {
    let keys = ChannelKeys::from_secret(SECRET.to_vec()).unwrap();
    assert_eq!(keys.channel_hash(), channel_hash(SECRET.to_vec()).unwrap());
    let rec = keys
        .build_record(
            header(),
            RecordContent::of_text("Checkpoint 4 clear".into()),
        )
        .unwrap();
    let payload = keys.seal(rec.clone()).unwrap();
    assert_eq!(hex(&payload), PAYLOAD_HEX.trim());
    assert_eq!(payload[0], keys.channel_hash());
    assert_eq!(keys.unseal(payload.clone()).unwrap(), rec);
    let opened = keys.open_payload(payload).unwrap();
    assert!(opened.readable);
    assert_eq!(opened.header, header());
    let content = opened.content.unwrap();
    assert_eq!(content.kind, ContentKind::Text);
    assert_eq!(content.text, "Checkpoint 4 clear");
}

#[test]
fn tampered_payload_is_refused() {
    let keys = ChannelKeys::from_secret(SECRET.to_vec()).unwrap();
    let rec = keys
        .build_record(header(), RecordContent::of_text("x".into()))
        .unwrap();
    let mut payload = keys.seal(rec).unwrap();
    let last = payload.len() - 1;
    payload[last] ^= 1;
    assert!(keys.open_payload(payload).is_err());
}

#[test]
fn view_shows_an_opened_record() {
    let keys = ChannelKeys::from_secret(SECRET.to_vec()).unwrap();
    let rec = keys
        .build_record(header(), RecordContent::of_text("hello".into()))
        .unwrap();
    let opened = keys.open_record(rec).unwrap();
    let mut view = ChannelView::new();
    view.insert_record(opened, 1_767_300_005).unwrap();
    let items = view.items();
    // Sequences 0 to 6 of the stream have not arrived: a gap, then the message.
    assert_eq!(items.len(), 2);
    assert_eq!(items[0].kind, ViewItemKind::Gap);
    assert_eq!(items[1].kind, ViewItemKind::Message);
    assert_eq!(items[1].text.as_deref(), Some("hello"));
}

#[test]
fn member_send_persists_before_transmit() {
    let terms = invite_terms(invite()).unwrap();
    let mut m = Member::new(
        SECRET.to_vec(),
        vec![0xa1, 0xb2, 0xc3, 0xd4],
        None,
        vec![],
        terms,
        MkRng::seeded(0x5eed_0001),
    )
    .unwrap();
    assert_eq!(m.depots().len(), 2);
    let now = 1_000;
    let unix = Some(1_767_300_000);
    let start = m.outbox_start(now, unix, m.confirmed_epochs()).unwrap();
    assert!(start.is_empty());
    let out = m.send(now, unix, "Runner 212 through".into());
    let first_tx = out
        .iter()
        .position(|o| o.kind == OutboxOutputKind::Transmit);
    let persist = out
        .iter()
        .position(|o| o.kind == OutboxOutputKind::Persist)
        .expect("a new message is persisted");
    let stream = out
        .iter()
        .position(|o| o.kind == OutboxOutputKind::PersistStream)
        .expect("the stream is persisted");
    if let Some(tx) = first_tx {
        assert!(persist < tx && stream < tx);
    }
    let id = out
        .iter()
        .find(|o| o.kind == OutboxOutputKind::State)
        .and_then(|o| o.message.clone())
        .expect("a state change");
    assert_eq!(m.outbox_len(), 1);
    let state = m.outbox_state(id.clone()).unwrap().unwrap();
    assert_ne!(state.kind, OutboxStateKind::Retired);

    // The record restores into a fresh member.
    let value = out[persist].value.clone().unwrap();
    let mut m2 = Member::new(
        SECRET.to_vec(),
        vec![0xa1, 0xb2, 0xc3, 0xd4],
        Some(m.stream()),
        vec![],
        invite_terms(invite()).unwrap(),
        MkRng::seeded(0x5eed_0002),
    )
    .unwrap();
    assert_eq!(m2.outbox_restore(value).unwrap(), id);

    // Snapshots round-trip in the same boot.
    let snap = m.outbox_snapshot();
    m2.outbox_restore_snapshot(snap.clone()).unwrap();
    assert_eq!(m2.outbox_snapshot(), snap);

    // Deadlines come from the core; ticking at one is accepted.
    if let Some(t) = m.next_deadline() {
        let _ = m.outbox_tick(t, unix);
    }
}
