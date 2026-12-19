//! The bridge API in Rust: the same calls the Dart test makes, with the same
//! fixed values, plus a member run on a fake clock.

use meshkeep_bridge::api::invite::{build_invite, invite_terms, parse_invite, Invite};
use meshkeep_bridge::api::keys::{channel_hash, ChannelKeys};
use std::collections::BTreeMap;

use meshkeep_bridge::api::member::{
    Member, MemberEvent, MemberEventKind, MemberOutputKind, RecordKey,
};
use meshkeep_bridge::api::record::{ContentKind, RecordContent, RecordHeaderFields};
use meshkeep_bridge::api::rng::MkRng;
use meshkeep_bridge::api::testkit::{
    testkit_announcement, testkit_echo, testkit_sync_record, testkit_sync_record_earlier,
};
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
        espnow_channel: None,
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

/// Drains a member's outputs, writing each record to `store` and answering
/// it, and returns the events and the packets it then releases.
fn drain(
    m: &mut Member,
    store: &mut BTreeMap<(u8, Vec<u8>), Vec<u8>>,
    now: u64,
    unix: Option<u32>,
    sent: &mut Vec<Vec<u8>>,
) -> Vec<MemberEvent> {
    let mut events = Vec::new();
    while let Some(o) = m.poll_output() {
        match o.kind {
            MemberOutputKind::Event => events.push(o.event.unwrap()),
            MemberOutputKind::Persist => {
                // Nothing goes on air while a write is unanswered.
                assert!(m.poll_transmit(now, unix).is_none());
                let key = o.key.unwrap();
                let value = o.value.unwrap();
                if value.is_empty() {
                    store.remove(&(key.class, key.id));
                } else {
                    store.insert((key.class, key.id), value);
                }
                m.persist_done(now, unix, true);
            }
        }
    }
    while let Some(t) = m.poll_transmit(now, unix) {
        sent.push(t.raw);
    }
    events
}

/// Channel packets flooded: `GRP_DATA` with route type 0 or 1.
fn floods(sent: &[Vec<u8>]) -> usize {
    sent.iter()
        .filter(|r| (r[0] >> 2) & 0x0f == 0x06 && r[0] & 0x03 <= 1)
        .count()
}

#[test]
fn member_floods_once_then_echo_and_announcement_store_it() {
    let depot = vec![0xd0, 0xd1, 0xd2, 0xd3];
    let prefix = vec![0xa1, 0xb2, 0xc3, 0xd4];
    let mut store = BTreeMap::new();
    let sync = testkit_sync_record(SECRET.to_vec(), depot.clone(), 0x0101).unwrap();
    let mut sync_id = depot.clone();
    sync_id.resize(16, 0);
    store.insert((3u8, sync_id), sync);

    let mut m = Member::new(
        SECRET.to_vec(),
        prefix.clone(),
        invite_terms(invite()).unwrap(),
        MkRng::seeded(0x5eed_0001),
    )
    .unwrap();
    for ((class, id), v) in &store {
        m.restore(
            RecordKey {
                class: *class,
                id: id.clone(),
            },
            v.clone(),
        )
        .unwrap();
    }
    let unix = Some(1_767_300_000);
    m.start(1_000, unix).unwrap();
    assert_eq!(m.epochs(depot.clone()).unwrap(), vec![0x0101]);
    let mut sent = Vec::new();
    drain(&mut m, &mut store, 1_000, unix, &mut sent);
    assert!(sent.is_empty());
    assert!(store.contains_key(&(1, vec![0; 16])), "stream persisted");

    let id = m
        .send(1_000, unix, "Runner 212 through".into())
        .unwrap()
        .unwrap();
    let ev = drain(&mut m, &mut store, 1_000, unix, &mut sent);
    assert!(ev.iter().any(|e| e.kind == MemberEventKind::Queued));
    assert_eq!(sent.len(), 1, "one flood");
    assert_eq!(floods(&sent), 1);
    assert!(store.keys().any(|k| k.0 == 2), "message persisted");
    let flood = sent[0].clone();

    m.on_rx(2_000, unix, testkit_echo(flood.clone()).unwrap());
    drain(&mut m, &mut store, 2_000, unix, &mut sent);
    assert_eq!(
        m.outbox_state(id.clone()).unwrap().unwrap().kind,
        OutboxStateKind::Sent
    );

    let ann =
        testkit_announcement(SECRET.to_vec(), depot.clone(), 0x0101, 1, 100, vec![flood]).unwrap();
    m.on_rx(3_000, unix, ann);
    drain(&mut m, &mut store, 3_000, unix, &mut sent);
    let st = m.outbox_state(id.clone()).unwrap().unwrap();
    assert_eq!(st.kind, OutboxStateKind::Stored);
    assert_eq!(st.stored_depots, 1);
    assert_eq!(floods(&sent), 1, "nothing flooded again");

    let o = m.depot_observation(depot.clone()).unwrap().unwrap();
    assert_eq!(o.last_announce_mono_ms, Some(3_000));
    assert_eq!(o.last_announce_unix, unix);
    assert_eq!(o.epoch, Some(0x0101));
    assert!(o.last_reply_unix.is_none() && !o.path_known);
    assert_eq!(
        m.depot_observation(vec![9, 9, 9, 9]).unwrap(),
        None,
        "not pinned"
    );
    assert!(m.depot_observation(vec![1, 2]).is_err());

    // A restart from the records keeps the message.
    let mut m2 = Member::new(
        SECRET.to_vec(),
        prefix,
        invite_terms(invite()).unwrap(),
        MkRng::seeded(0x5eed_0002),
    )
    .unwrap();
    for ((class, id), v) in &store {
        m2.restore(
            RecordKey {
                class: *class,
                id: id.clone(),
            },
            v.clone(),
        )
        .unwrap();
    }
    m2.start(500, unix).unwrap();
    assert_eq!(
        m2.outbox_state(id).unwrap().unwrap().kind,
        OutboxStateKind::Stored
    );
}

#[test]
fn earlier_on_depot_comes_back_after_a_restart() {
    let depot = vec![0xd0, 0xd1, 0xd2, 0xd3];
    let mut id = depot.clone();
    id.resize(16, 0);
    let mut m = Member::new(
        SECRET.to_vec(),
        vec![0xa1, 0xb2, 0xc3, 0xd4],
        invite_terms(invite()).unwrap(),
        MkRng::seeded(0x5eed_0002),
    )
    .unwrap();
    let rec = testkit_sync_record_earlier(SECRET.to_vec(), depot.clone(), 0x0101).unwrap();
    m.restore(RecordKey { class: 3, id }, rec).unwrap();
    m.start(1_000, Some(1_767_300_000)).unwrap();
    let mut store = BTreeMap::new();
    let events = drain(
        &mut m,
        &mut store,
        1_000,
        Some(1_767_300_000),
        &mut Vec::new(),
    );
    let ev = events
        .iter()
        .find(|e| e.kind == MemberEventKind::EarlierOnDepot)
        .expect("told again at start");
    assert_eq!(ev.depot.as_deref(), Some(&depot[..]));
    assert_eq!(ev.earlier, Some(true));
    assert!(m
        .view_items()
        .iter()
        .any(|i| i.kind == ViewItemKind::EarlierOnDepot));
}

#[test]
fn a_newer_record_refuses_start() {
    let mut m = Member::new(
        SECRET.to_vec(),
        vec![0xa1, 0xb2, 0xc3, 0xd4],
        invite_terms(invite()).unwrap(),
        MkRng::seeded(1),
    )
    .unwrap();
    let e = m
        .restore(
            RecordKey {
                class: 1,
                id: vec![0; 16],
            },
            vec![0xff, 0, 0, 0, 0, 0, 0],
        )
        .unwrap_err();
    assert_eq!(e.code, "UnknownVersion");
    assert_eq!(m.start(0, None).unwrap_err().code, "UnknownVersion");
}

#[test]
fn invite_keeps_a_non_default_espnow_channel() {
    let mut i = invite();
    i.espnow_channel = Some(6);
    let text = build_invite(i.clone()).unwrap();
    assert_eq!(parse_invite(text).unwrap().espnow_channel, Some(6));
    // Channel 1 is the default and is not carried.
    i.espnow_channel = Some(1);
    let text = build_invite(i).unwrap();
    assert_eq!(parse_invite(text).unwrap().espnow_channel, None);
}

#[test]
fn with_depot_reissues_one_version_up() {
    use meshkeep_bridge::api::provision::invite_with_depot;
    let mut i = invite();
    i.espnow_channel = Some(4);
    let next = invite_with_depot(i.clone(), vec![1, 2, 3, 4]).unwrap();
    assert_eq!(next.version, i.version + 1);
    assert_eq!(next.depots.len(), 3);
    assert_eq!(next.depots[2], vec![1, 2, 3, 4]);
    assert_eq!(next.espnow_channel, Some(4));
    assert!(invite_with_depot(next, vec![1, 2, 3, 4]).is_err());
    assert!(invite_with_depot(i, vec![1, 2, 3]).is_err());
}

#[test]
fn depot_record_digest_matches_what_a_depot_reports() {
    use meshkeep_bridge::api::provision::{depot_record, depot_record_digest};
    let paths = vec![vec![2, 0xaa, 0xbb]];
    let rec = depot_record(SECRET.to_vec(), vec![1, 2, 3, 4], paths).unwrap();
    assert_eq!(&rec[1..5], &[1, 2, 3, 4]);
    assert_eq!(depot_record_digest(rec).unwrap().len(), 4);
    assert!(depot_record(SECRET.to_vec(), vec![1, 2, 3, 4], vec![vec![9]]).is_err());
}

#[test]
fn test_depot_answers_stock_frames_with_nothing() {
    use meshkeep_bridge::api::test_depot::TestDepot;
    let mut d = TestDepot::new(true, 7);
    assert!(d.rx(0, vec![22, 3]).unwrap().is_empty());
    assert_eq!(d.channels(), 0);
}

mod reset {
    use meshkeep_bridge::api::provision::{
        hello_outcome, parse_depot_info, reset_confirmed, reset_outcome,
        reset_reconnect_interval_ms, reset_reconnect_tries, reset_wait_ms, ProvHelloKind,
        ProvResetKind, ProvResponse,
    };

    fn resp(op: u8, status: u8, body: &[u8]) -> ProvResponse {
        ProvResponse {
            op,
            tag: 1,
            status,
            body: body.to_vec(),
        }
    }

    #[test]
    fn reset_outcomes_follow_the_core() {
        assert_eq!(reset_outcome(None).kind, ProvResetKind::InProgress);
        assert_eq!(
            reset_outcome(Some(resp(0x0B, 0, &[]))).kind,
            ProvResetKind::Wiped
        );
        assert_eq!(
            reset_outcome(Some(resp(0x0B, 6, &[]))).kind,
            ProvResetKind::InProgress
        );
        let r = reset_outcome(Some(resp(0x0B, 0x87, &[])));
        assert_eq!((r.kind, r.status), (ProvResetKind::Refused, 0x87));
    }

    #[test]
    fn hello_outcomes_follow_the_core() {
        assert_eq!(
            hello_outcome(true, resp(1, 5, &[])).kind,
            ProvHelloKind::StoppedDepot
        );
        assert_eq!(
            hello_outcome(false, resp(1, 5, &[])).kind,
            ProvHelloKind::Refused
        );
        let mut body = vec![0u8; 40];
        body[0..2].copy_from_slice(b"MK");
        assert_eq!(
            hello_outcome(true, resp(1, 0, &body)).kind,
            ProvHelloKind::NoDepotRole
        );
        body[25] = 2;
        assert_eq!(
            hello_outcome(true, resp(1, 0, &body)).kind,
            ProvHelloKind::Depot
        );
        assert_eq!(
            hello_outcome(true, resp(1, 0, &[1])).kind,
            ProvHelloKind::Unreadable
        );
    }

    #[test]
    fn a_blank_depot_confirms_the_reset() {
        let mut b = vec![0u8; 21];
        b[4] = 9;
        assert!(reset_confirmed(parse_depot_info(b.clone()).unwrap()));
        b[3] = 1;
        assert!(!reset_confirmed(parse_depot_info(b).unwrap()));
        assert!(
            u32::from(reset_reconnect_tries()) * reset_reconnect_interval_ms() <= reset_wait_ms()
        );
    }
}

#[test]
fn sealed_plan_vector_opens_and_round_trips() {
    use meshkeep_bridge::api::seal::{open_plan, seal_plan};
    // Core vector "seal-plan": 100000 iterations, NFC passphrase "cafe(acute) au lait".
    let file = hex_to_bytes(
        "4d4b504c01a0860100000102030405060708090a0b0c0d0e0f101112131415161718191a1b64a248e1ebd8bec58b23db4de649af271e5614389789dc069109b339681e4eb8e648c73ee3c78d48dc3cfcfbd65dd334272bd4",
    );
    let plain = open_plan(file.clone(), "caf\u{e9} au lait".into()).unwrap();
    assert_eq!(plain, br#"{"format":1,"event":"Reading Half"}"#);
    // The decomposed form opens it too.
    assert!(open_plan(file.clone(), "cafe\u{301} au lait".into()).is_ok());
    assert_eq!(
        open_plan(file, "wrong passphrase".into()).unwrap_err().code,
        "SealFailed"
    );
    assert_eq!(
        open_plan(vec![0; 80], "caf\u{e9} au lait".into())
            .unwrap_err()
            .code,
        "NotASealedFile"
    );
    let mut rng = MkRng::seeded(0x5eed0214);
    assert_eq!(
        seal_plan(b"x".to_vec(), "short".into(), &mut rng)
            .unwrap_err()
            .code,
        "BadPassphraseLength"
    );
}

#[test]
fn stored_record_seals_under_a_data_key() {
    use meshkeep_bridge::api::seal::{open_plan, open_with_key, seal_plan, seal_with_key};
    let mut rng = MkRng::seeded(0x5eed0219);
    let key = vec![7u8; 32];
    let a = seal_with_key(b"secret".to_vec(), key.clone(), &mut rng).unwrap();
    let b = seal_with_key(b"secret".to_vec(), key.clone(), &mut rng).unwrap();
    assert_eq!(&a[..5], b"MKSK\x01");
    assert_ne!(a, b, "fresh nonce per write");
    assert_eq!(open_with_key(a.clone(), key.clone()).unwrap(), b"secret");
    assert_eq!(
        open_with_key(a.clone(), vec![8u8; 32]).unwrap_err().code,
        "SealFailed"
    );
    assert_eq!(
        open_with_key(a, vec![7u8; 31]).unwrap_err().code,
        "BadKeyLength"
    );
    let file = seal_plan(key.clone(), "correct horse".into(), &mut rng).unwrap();
    assert_eq!(&file[..4], b"MKPL");
    assert_eq!(open_plan(file, "correct horse".into()).unwrap(), key);
}

fn hex_to_bytes(s: &str) -> Vec<u8> {
    (0..s.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap())
        .collect()
}

mod radio {
    use meshkeep_bridge::api::provision::{
        parse_hello_reply, parse_read_events_reply, parse_status_reply, ProvClient, ProvFailure,
        ProvStepKind,
    };
    use meshkeep_bridge::api::radio::{
        decode_event, encode_command, radio_may_resend, RadioCommand, RadioCommandKind,
        RadioEventKind, RadioEventReader,
    };
    use meshkeep_bridge::api::types::{MessageId, OutboxStateKind};

    fn hex(b: &[u8]) -> String {
        b.iter().map(|x| format!("{x:02x}")).collect()
    }

    fn bytes(hex: &str) -> Vec<u8> {
        (0..hex.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap())
            .collect()
    }

    fn id() -> MessageId {
        MessageId {
            sender_prefix: vec![0xa1, 0xa2, 0xa3, 0xa4],
            sender_epoch: 0x1234,
            sequence: 5,
            digest: vec![0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17],
        }
    }

    #[test]
    fn command_vectors_match_the_core() {
        let id = id();
        let reference: [u8; 12] = core::array::from_fn(|i| 0x21 + i as u8);
        let cases: Vec<(RadioCommand, &str)> = vec![
            (
                RadioCommand {
                    kind: RadioCommandKind::Send,
                    channel: Some(0xbe),
                    reference: Some(reference.to_vec()),
                    text: Some("Checkpoint 4 clear".into()),
                    id: None,
                    depot: None,
                    handle: None,
                    all: None,
                },
                "8201be2122232425262728292a2b2c436865636b706f696e74203420636c656172",
            ),
            (
                RadioCommand {
                    kind: RadioCommandKind::Discard,
                    channel: Some(0xbe),
                    reference: None,
                    text: None,
                    id: Some(id.clone()),
                    depot: None,
                    handle: None,
                    all: None,
                },
                "8202bea1a2a3a43412050000001011121314151617",
            ),
            (
                RadioCommand {
                    kind: RadioCommandKind::TryAgain,
                    channel: Some(0xbe),
                    reference: None,
                    text: None,
                    id: Some(id),
                    depot: None,
                    handle: None,
                    all: None,
                },
                "8203bea1a2a3a43412050000001011121314151617",
            ),
            (
                RadioCommand {
                    kind: RadioCommandKind::FetchHistory,
                    channel: Some(0xbe),
                    reference: None,
                    text: None,
                    id: None,
                    depot: Some(vec![1, 2, 3, 4]),
                    handle: None,
                    all: None,
                },
                "8204be01020304",
            ),
            (
                RadioCommand {
                    kind: RadioCommandKind::Transmitted,
                    channel: None,
                    reference: None,
                    text: None,
                    id: None,
                    depot: None,
                    handle: Some(0x0102_0304),
                    all: None,
                },
                "820504030201",
            ),
            (
                RadioCommand {
                    kind: RadioCommandKind::ReportState,
                    channel: Some(0xbe),
                    reference: None,
                    text: None,
                    id: None,
                    depot: None,
                    handle: None,
                    all: Some(false),
                },
                "820600be",
            ),
        ];
        for (cmd, expected) in cases {
            assert_eq!(hex(&encode_command(cmd, 0x82).unwrap()), expected);
        }
        let missing = RadioCommand {
            kind: RadioCommandKind::Discard,
            channel: Some(0xbe),
            reference: None,
            text: None,
            id: None,
            depot: None,
            handle: None,
            all: None,
        };
        assert_eq!(encode_command(missing, 0x82).unwrap_err().code, "Argument");
    }

    #[test]
    fn event_vectors_decode() {
        let e = decode_event(bytes(
            "8201bea1a2a3a434120500000010111213141516172122232425262728292a2b2c00d2496b436865636b706f696e74203420636c656172",
        ))
        .unwrap()
        .unwrap();
        assert_eq!(e.kind, RadioEventKind::Queued);
        assert_eq!(e.id.as_ref().unwrap(), &id());
        assert_eq!(
            e.reference.as_deref(),
            Some(&[0x21u8, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2a, 0x2b, 0x2c][..])
        );
        assert_eq!(e.sender_ts, Some(1_800_000_000));
        assert_eq!(e.text.as_deref(), Some("Checkpoint 4 clear"));
        assert_eq!(e.channel, Some(0xbe));

        let s = decode_event(bytes("8202bea1a2a3a434120500000010111213141516170502"))
            .unwrap()
            .unwrap();
        assert_eq!(s.kind, RadioEventKind::State);
        assert_eq!(s.state.as_ref().unwrap().kind, OutboxStateKind::Stored);
        assert_eq!(s.state.as_ref().unwrap().stored_depots, 2);

        let m = decode_event(bytes(
            "8206bea1a2a3a4341205000000101112131415161700d2496b0001f4b0436865636b706f696e74203420636c656172",
        ))
        .unwrap()
        .unwrap();
        assert_eq!(m.kind, RadioEventKind::Message);
        assert_eq!(m.snr_x4, Some(-12));
        assert_eq!(m.rssi, Some(-80));

        let r = decode_event(bytes(
            "8211be012122232425262728292a2b2ca1a2a3a43412050000001011121314151617",
        ))
        .unwrap()
        .unwrap();
        assert_eq!(r.kind, RadioEventKind::References);
        assert_eq!(r.references.as_ref().unwrap().len(), 1);
        assert_eq!(r.references.as_ref().unwrap()[0].id, id());

        // Format 1 and unknown kinds.
        let v1 = decode_event(bytes("8102a1a2a3a434120500000010111213141516170502"))
            .unwrap()
            .unwrap();
        assert_eq!(v1.channel, None);
        assert_eq!(v1.kind, RadioEventKind::State);
        assert!(decode_event(vec![0x82, 0x63]).unwrap().is_none());
        assert_eq!(decode_event(vec![0x83]).unwrap_err().code, "UnknownVersion");
    }

    #[test]
    fn prov_client_member_ops_and_parsers() {
        let mut client = ProvClient::new(173, 7);
        let frame = |e: &mut meshkeep_bridge::api::provision::ProvExchange| {
            let s = e.start();
            assert_eq!(s.kind, ProvStepKind::Send);
            s.frame
        };
        assert_eq!(frame(&mut client.status()), vec![0xd0, 0x02, 7]);
        assert_eq!(
            frame(&mut client.set_clock(1_800_000_000)),
            vec![0xd0, 0x03, 11, 0x00, 0xd2, 0x49, 0x6b]
        );
        assert_eq!(
            frame(&mut client.configure_invite(vec![0x4d, 0x45])),
            vec![0xd0, 0x04, 15, 0, 1, 0x02, 0x4d, 0x45]
        );
        assert_eq!(
            frame(&mut client.configure_remove(0xbe)),
            vec![0xd0, 0x04, 19, 0, 1, 0x03, 0xbe]
        );
        let cmd = encode_command(
            RadioCommand {
                kind: RadioCommandKind::Send,
                channel: Some(0xbe),
                reference: Some(vec![0; 12]),
                text: Some("hi".into()),
                id: None,
                depot: None,
                handle: None,
                all: None,
            },
            0x82,
        )
        .unwrap();
        let expected = [vec![0xd0, 0x05, 23, 0, 1], cmd.clone()].concat();
        assert_eq!(frame(&mut client.command(cmd)), expected);
        assert_eq!(
            frame(&mut client.read_events(0x0102_0304, 0x0506_0708)),
            vec![0xd0, 0x06, 27, 0x04, 0x03, 0x02, 0x01, 0x08, 0x07, 0x06, 0x05]
        );

        let mut status = vec![1, 0x34, 0x12];
        for v in [
            0x1122_3344u32,
            0x5566_7788,
            0x99aa_bbcc,
            0xddee_ff00,
            0x0102_0304,
            0x0506_0708,
            0x090a_0b0c,
            0x0d0e_0f10,
            0xffff_fff9,
        ] {
            status.extend_from_slice(&v.to_le_bytes());
        }
        status.push(3);
        let s = parse_status_reply(status).unwrap();
        assert_eq!(s.store_state, 1);
        assert_eq!(s.store_epoch, 0x1234);
        assert_eq!(s.heap_peak, 0x0d0e_0f10);
        assert_eq!(s.last_error, -7);
        assert_eq!(s.faults, 3);
        assert!(parse_status_reply(vec![0]).is_none());
        let r = parse_read_events_reply(
            [0x0102_0304u32, 0x0506_0708]
                .iter()
                .flat_map(|v| v.to_le_bytes())
                .collect(),
        )
        .unwrap();
        assert_eq!(
            (r.first_sequence, r.next_sequence),
            (0x0102_0304, 0x0506_0708)
        );

        // A non-idempotent command reports a lost reply after its last frame.
        let discard = encode_command(
            RadioCommand {
                kind: RadioCommandKind::Discard,
                channel: Some(0xbe),
                reference: None,
                text: None,
                id: Some(id()),
                depot: None,
                handle: None,
                all: None,
            },
            0x82,
        )
        .unwrap();
        let mut ex = client.command(discard);
        assert_eq!(ex.start().kind, ProvStepKind::Send);
        let s = ex.on_timeout();
        assert_eq!(s.kind, ProvStepKind::Failed);
        assert_eq!(s.failure, Some(ProvFailure::LostReply));

        // A Send with a non-zero reference is idempotent and resends.
        let send = encode_command(
            RadioCommand {
                kind: RadioCommandKind::Send,
                channel: Some(0xbe),
                reference: Some(vec![0x21; 12]),
                text: Some("hi".into()),
                id: None,
                depot: None,
                handle: None,
                all: None,
            },
            0x82,
        )
        .unwrap();
        let mut ex = client.command(send);
        let first = ex.start();
        assert_eq!(first.kind, ProvStepKind::Send);
        let second = ex.on_timeout();
        assert_eq!(second.kind, ProvStepKind::Send);
        assert_eq!(second.frame, first.frame);

        let mut hello = vec![0u8; 40];
        hello[0] = b'M';
        hello[1] = b'K';
        hello[2] = 1;
        hello[22] = 0x83;
        let h = parse_hello_reply(hello).unwrap();
        assert!(h.needs_app_update(0x82));
        assert!(!h.needs_app_update(0x83));
    }

    fn event_frame(seq: u32, part: u8, parts: u8, data: &[u8]) -> Vec<u8> {
        let mut f = vec![0xd0, 0x01];
        f.extend_from_slice(&seq.to_le_bytes());
        f.push(part);
        f.push(parts);
        f.extend_from_slice(data);
        f
    }

    #[test]
    fn reader_reassembles_and_resyncs() {
        let mut r = RadioEventReader::new(0);
        for part in 0..7u8 {
            let got = r.on_frame(event_frame(0, part, 7, &[part]));
            if part == 6 {
                let rec = got.unwrap();
                assert_eq!(rec.sequence, 0);
                assert_eq!(rec.bytes, (0..7u8).collect::<Vec<_>>());
            } else {
                assert!(got.is_none());
            }
        }
        assert_eq!(r.next_sequence(), 1);
        assert!(r.on_frame(event_frame(1, 0, 2, &[1])).is_none());
        let rec = r.on_frame(event_frame(1, 1, 2, &[2])).unwrap();
        assert_eq!(rec.bytes, vec![1, 2]);
        assert_eq!(r.next_sequence(), 2);

        let mut dup = RadioEventReader::new(0);
        assert!(dup.on_frame(event_frame(0, 0, 3, &[1])).is_none());
        assert!(dup.on_frame(event_frame(0, 1, 3, &[2])).is_none());
        assert!(dup.on_frame(event_frame(0, 1, 3, &[2])).is_none());
        let rec = dup.on_frame(event_frame(0, 2, 3, &[3])).unwrap();
        assert_eq!(rec.bytes, vec![1, 2, 3]);

        let mut tear = RadioEventReader::new(0);
        assert!(tear.on_frame(event_frame(0, 1, 2, &[1])).is_none());
        assert!(tear.needs_resync());
        tear.restart(
            0,
            meshkeep_bridge::api::provision::ProvReadEventsReply {
                first_sequence: 0,
                next_sequence: 0,
            },
        );
        assert!(!tear.needs_resync());
        assert_eq!(
            tear.on_frame(event_frame(0, 0, 1, &[9])).unwrap().bytes,
            vec![9]
        );

        let mut ahead = RadioEventReader::new(5);
        assert!(ahead.on_frame(event_frame(7, 0, 1, &[7])).is_none());
        assert!(ahead.needs_resync());
        ahead.restart(
            2,
            meshkeep_bridge::api::provision::ProvReadEventsReply {
                first_sequence: 3,
                next_sequence: 8,
            },
        );
        assert_eq!(ahead.next_sequence(), 3);
        assert_eq!(
            ahead.on_frame(event_frame(3, 0, 1, &[3])).unwrap().sequence,
            3
        );
    }

    #[test]
    fn may_resend_truth_table() {
        let a = [1u8; 32];
        let b = [2u8; 32];
        for same in [true, false] {
            for caught in [true, false] {
                for queued in [true, false] {
                    assert_eq!(
                        radio_may_resend(
                            if same { a.to_vec() } else { b.to_vec() },
                            a.to_vec(),
                            caught,
                            queued
                        )
                        .unwrap(),
                        same && caught && !queued
                    );
                }
            }
        }
        assert_eq!(
            radio_may_resend(vec![1], a.to_vec(), true, false)
                .unwrap_err()
                .code,
            "Argument"
        );
    }
}
