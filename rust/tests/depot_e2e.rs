//! The same cases as `test/meshkeep/e2e_test.dart`, without Dart: two
//! members and a real depot on a fake clock, through the bridge API. The
//! seeds are the Dart test's.

use std::collections::BTreeMap;

use meshkeep_bridge::api::keys::ChannelKeys;
use meshkeep_bridge::api::member::{
    Member, MemberEvent, MemberEventKind, MemberOutputKind, ReceiveSource, RecordKey,
};
use meshkeep_bridge::api::rng::MkRng;
use meshkeep_bridge::api::testkit::{
    testkit_depot_new, testkit_depot_next_deadline, testkit_depot_on_raw, testkit_depot_tick,
    testkit_echo, testkit_payload, TestkitDepot,
};
use meshkeep_bridge::api::types::{InviteTerms, MessageId, OutboxStateKind};

const SECRET: [u8; 16] = [
    0x40, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4a, 0x4b, 0x4c, 0x4d, 0x4e, 0x4f,
];
const DEPOT: [u8; 4] = [0xd0, 0xd1, 0xd2, 0xd3];
const WALL0: u32 = 1_767_300_000;
const SEED_DEPOT: u64 = 0x5eed_0170;
const SEED_SENDER: u64 = 0x5eed_0171;
const SEED_RECEIVER: u64 = 0x5eed_0172;
const SEED_LATE: u64 = 0x5eed_0173;
const MIN: u64 = 60_000;

struct Node {
    m: Member,
    store: BTreeMap<(u8, Vec<u8>), Vec<u8>>,
    events: Vec<MemberEvent>,
    floods: usize,
    flooded: Vec<Vec<u8>>,
    up: bool,
}

fn terms() -> InviteTerms {
    InviteTerms {
        depots: vec![DEPOT.to_vec()],
        valid_from: WALL0 - 3600,
        valid_until: WALL0 + 86400,
        region_key: None,
    }
}

fn unix(now: u64) -> Option<u32> {
    Some(WALL0 + (now / 1000) as u32)
}

fn node(prefix: u8, seed: u64, now: u64) -> Node {
    let mut m = Member::new(
        SECRET.to_vec(),
        vec![prefix, 2, 3, 4],
        terms(),
        MkRng::seeded(seed),
    )
    .unwrap();
    m.start(now, unix(now)).unwrap();
    Node {
        m,
        store: BTreeMap::new(),
        events: vec![],
        floods: 0,
        flooded: vec![],
        up: false,
    }
}

/// Answers every record write and takes the packets the member releases.
fn drain(n: &mut Node, now: u64) -> Vec<Vec<u8>> {
    let mut sent = vec![];
    while let Some(o) = n.m.poll_output() {
        match o.kind {
            MemberOutputKind::Event => n.events.push(o.event.unwrap()),
            MemberOutputKind::Persist => {
                let k: RecordKey = o.key.unwrap();
                n.store.insert((k.class, k.id), o.value.unwrap());
                n.m.persist_done(now, unix(now), true);
            }
        }
    }
    if n.up {
        while let Some(t) = n.m.poll_transmit(now, unix(now)) {
            if is_flood(&t.raw) {
                n.floods += 1;
                n.flooded.push(t.raw.clone());
            }
            sent.push(t.raw);
        }
    }
    sent
}

fn is_flood(raw: &[u8]) -> bool {
    (raw[0] >> 2) & 0x0f == 0x06 && raw[0] & 3 <= 1
}

/// (from, to, now) -> true to drop the packet.
type Drop = Box<dyn Fn(&str, &str, u64) -> bool>;

struct World {
    now: u64,
    depot: TestkitDepot,
    a: Node,
    b: Node,
    drop: Drop,
}

impl World {
    fn new() -> World {
        let now = 1000u64;
        let depot = testkit_depot_new(SECRET.to_vec(), DEPOT.to_vec(), SEED_DEPOT, now).unwrap();
        let mut a = node(0xa1, SEED_SENDER, now);
        let mut b = node(0xb1, SEED_RECEIVER, now);
        a.up = true;
        b.up = true;
        a.m.companion_connected(now, unix(now));
        b.m.companion_connected(now, unix(now));
        World {
            now,
            depot,
            a,
            b,
            drop: Box::new(|_, _, _| false),
        }
    }

    fn send(&mut self, text: &str) -> MessageId {
        self.a
            .m
            .send(self.now, unix(self.now), text.into())
            .unwrap()
            .unwrap()
    }

    fn pump(&mut self) {
        let now = self.now;
        for _ in 0..50 {
            let tx_a = drain(&mut self.a, now);
            let tx_b = drain(&mut self.b, now);
            let mut q: Vec<(&str, Vec<u8>)> = vec![];
            for r in tx_a {
                q.push(("A", r));
            }
            for r in tx_b {
                q.push(("B", r));
            }
            if testkit_depot_next_deadline(&self.depot).is_some_and(|d| d <= now) {
                for r in testkit_depot_tick(&mut self.depot, now) {
                    q.push(("D", r));
                }
            }
            let any = !q.is_empty();
            let mut dq = q;
            while !dq.is_empty() {
                let mut next = vec![];
                for (from, r) in dq {
                    let to_a = from != "A" && self.a.up && !(self.drop)(from, "A", now);
                    let to_b = from != "B" && self.b.up && !(self.drop)(from, "B", now);
                    let to_d = from != "D" && !(self.drop)(from, "D", now);
                    if to_a {
                        self.a.m.on_rx(now, unix(now), r.clone());
                    }
                    // A repeater hands the sender its own flood back.
                    if from == "A" && is_flood(&r) && self.a.up {
                        self.a
                            .m
                            .on_rx(now, unix(now), testkit_echo(r.clone()).unwrap());
                    }
                    if to_b {
                        self.b.m.on_rx(now, unix(now), r.clone());
                    }
                    if to_d {
                        for o in testkit_depot_on_raw(&mut self.depot, now, r.clone()).unwrap() {
                            next.push(("D", o));
                        }
                    }
                }
                dq = next;
            }
            for n in [&mut self.a, &mut self.b] {
                if n.m.next_deadline().is_some_and(|d| d <= now) {
                    n.m.tick(now, unix(now));
                }
            }
            if !any {
                break;
            }
        }
    }

    fn run(&mut self, ms: u64) {
        let end = self.now + ms;
        loop {
            self.pump();
            let nxt = [
                self.a.m.next_deadline(),
                self.b.m.next_deadline(),
                testkit_depot_next_deadline(&self.depot),
            ]
            .into_iter()
            .flatten()
            .filter(|t| *t > self.now)
            .min();
            match nxt {
                Some(t) if t <= end => self.now = t,
                _ => break,
            }
        }
        self.now = end;
        self.pump();
    }
}

fn kind(w: &World, id: &MessageId) -> (OutboxStateKind, u8) {
    let s = w.a.m.outbox_state(id.clone()).unwrap().unwrap();
    (s.kind, s.stored_depots)
}

fn messages(n: &Node) -> Vec<(Option<String>, Option<ReceiveSource>)> {
    n.events
        .iter()
        .filter(|e| e.kind == MemberEventKind::Message)
        .map(|e| (e.text.clone(), e.source))
        .collect()
}

#[test]
fn a_send_is_stored_and_the_receiver_shows_it() {
    let mut w = World::new();
    let id = w.send("Checkpoint 4 clear");
    w.run(2 * MIN);
    assert_eq!(kind(&w, &id), (OutboxStateKind::Stored, 1));
    assert_eq!(w.a.floods, 1);
    assert_eq!(
        messages(&w.b),
        vec![(Some("Checkpoint 4 clear".into()), Some(ReceiveSource::Live))]
    );
}

#[test]
fn a_receiver_that_missed_the_flood_catches_up_from_the_depot() {
    let mut w = World::new();
    w.drop = Box::new(|from, to, _| from == "A" && to == "B");
    let id = w.send("Checkpoint 4 clear");
    w.run(5_000);
    assert!(messages(&w.b).is_empty());
    w.drop = Box::new(|_, _, _| false);
    w.run(5 * MIN);
    assert_eq!(
        messages(&w.b),
        vec![(
            Some("Checkpoint 4 clear".into()),
            Some(ReceiveSource::Depot)
        )]
    );
    assert_eq!(kind(&w, &id), (OutboxStateKind::Stored, 1));
    assert_eq!(w.a.floods, 1);
}

#[test]
fn a_sender_that_drops_before_the_announcement_is_stored_on_return() {
    let mut w = World::new();
    let id = w.send("Checkpoint 4 clear");
    w.run(3_000);
    assert_eq!(kind(&w, &id).0, OutboxStateKind::Sent);
    w.a.up = false;
    w.run(2 * MIN);
    assert_eq!(kind(&w, &id).0, OutboxStateKind::Sent);
    w.a.up = true;
    w.a.m.companion_connected(w.now, unix(w.now));
    // One long advance driven by next_deadline alone.
    w.run(40 * MIN);
    assert_eq!(kind(&w, &id), (OutboxStateKind::Stored, 1));
    assert_eq!(w.a.floods, 1, "never flooded again");
}

#[test]
fn no_depot_shows_waiting_then_no_depot_in_reach() {
    let mut w = World::new();
    w.drop = Box::new(|from, to, _| from == "D" || to == "D");
    let id = w.send("Checkpoint 4 clear");
    w.run(5_000);
    assert_eq!(kind(&w, &id).0, OutboxStateKind::Sent);
    w.run(15 * MIN);
    assert_eq!(kind(&w, &id).0, OutboxStateKind::Waiting);
    w.run(25 * MIN);
    assert_eq!(kind(&w, &id).0, OutboxStateKind::Held);
    assert_eq!(w.a.floods, 1);
}

#[test]
fn a_flood_unseals_to_the_record_a_companion_would_queue() {
    let mut w = World::new();
    w.send("Checkpoint 4 clear");
    w.run(5_000);
    let payload = testkit_payload(w.a.flooded[0].clone()).unwrap();
    let record = ChannelKeys::from_secret(SECRET.to_vec())
        .unwrap()
        .unseal(payload)
        .unwrap();
    // A member that never heard the flood takes it as companion queue data.
    let mut late = node(0xc1, SEED_LATE, w.now);
    late.m.on_channel_record(w.now, unix(w.now), record.clone());
    late.m.on_channel_record(w.now, unix(w.now), record);
    drain(&mut late, w.now);
    assert_eq!(
        messages(&late),
        vec![(
            Some("Checkpoint 4 clear".into()),
            Some(ReceiveSource::CompanionQueue)
        )]
    );
}

/// Seeds fixed in advance (meshkeep-spec#236), never to be changed.
const LOSS_SEEDS: [u64; 10] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10];

/// A splitmix64 stream: the loss pattern for one seed.
fn loss_pattern(seed: u64) -> Drop {
    let state = std::cell::Cell::new(seed);
    Box::new(move |_, _, _| {
        let mut z = state.get().wrapping_add(0x9e37_79b9_7f4a_7c15);
        state.set(z);
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        z ^= z >> 31;
        z % 100 < 20
    })
}

#[test]
fn a_send_is_stored_at_twenty_percent_loss_for_every_fixed_seed() {
    let mut failures = vec![];
    for seed in LOSS_SEEDS {
        let mut w = World::new();
        w.drop = loss_pattern(seed);
        let id = w.send("Checkpoint 4 clear");
        w.run(40 * MIN);
        let (k, depots) = kind(&w, &id);
        if (k, depots) != (OutboxStateKind::Stored, 1) {
            failures.push(format!(
                "seed {seed}: {k:?} ({depots} depots) at fake t={}s",
                (w.now - 1000) / 1000
            ));
        }
    }
    assert!(failures.is_empty(), "{}", failures.join("\n"));
}
