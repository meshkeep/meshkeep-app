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
