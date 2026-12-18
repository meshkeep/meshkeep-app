// Meshkeep: the channel engine end to end (meshkeep-spec#170). Two engines on
// fake companions talk through a fake mesh to a real core depot, on one fake
// clock. No radio, no sleeps, no real waits: time moves only when the test
// moves it.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/bridge/api/keys.dart';
import 'package:meshcore_open/meshkeep/bridge/api/member.dart';
import 'package:meshcore_open/meshkeep/bridge/api/rng.dart';
import 'package:meshcore_open/meshkeep/bridge/api/testkit.dart';
import 'package:meshcore_open/meshkeep/bridge/api/types.dart';
import 'package:meshcore_open/meshkeep/bridge/api/view.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/engine/channel_engine.dart';
import 'package:meshcore_open/meshkeep/engine/companion_link.dart';

import 'support/engine_fakes.dart'
    show FakeCompanion, MemoryStore, depot, secret, terms;
import 'support/fake_clock.dart' show FakeClock;

// Fixed before the tests were written.
const seedDepot = 0x5eed0170;
const seedSender = 0x5eed0171;
const seedReceiver = 0x5eed0172;

const minute = 60 * 1000;

/// Whether a packet from [from] to [to] is lost. Null delivers everything.
typedef Loss = bool Function(String from, String to, Uint8List raw);

/// Seeds fixed in advance (meshkeep-spec#236), never to be changed.
const lossSeeds = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10];

/// A splitmix64 stream: 20% of packets lost, the same for every link.
Loss lossPattern(int seed) {
  var state = seed;
  return (from, to, raw) {
    state += (0x9e3779b9 << 32) | 0x7f4a7c15;
    var z = state;
    z = (z ^ (z >>> 30)) * ((0xbf58476d << 32) | 0x1ce4e5b9);
    z = (z ^ (z >>> 27)) * ((0x94d049bb << 32) | 0x133111eb);
    z ^= z >>> 31;
    // Unsigned z mod 100.
    return ((z >>> 1) % 50 * 2 + (z & 1)) % 100 < 20;
  };
}

class _Air {
  _Air(this.from, this.raw);

  final String from;
  final Uint8List raw;
}

/// A channel flood: GRP_DATA with route type 0 or 1.
bool isFlood(Uint8List raw) =>
    ((raw[0] >> 2) & 0x0f) == 0x06 && (raw[0] & 0x03) <= 1;

/// A fake companion whose radio is the mesh.
class MeshRadio extends FakeCompanion {
  MeshRadio(this.name, this.mesh);

  final String name;
  final Mesh mesh;

  @override
  Future<void> sendFrame(Uint8List frame) async {
    await super.sendFrame(frame);
    if (frame[0] == mkCmdSendRawPacket) {
      mesh.transmit(name, Uint8List.sublistView(frame, 2));
    }
  }

  /// True for a companion that queues channel data while no app is
  /// connected, as the real one does for a channel held in a slot.
  bool queuesOffline = false;

  /// The slot holding the channel, for queued frames.
  int queueSlot = 1;

  /// Channel data frames queued while no app was connected.
  final List<Uint8List> offlineQueue = [];

  /// The radio hears [raw] on air: the app gets it if a companion is
  /// connected, else the companion may queue the channel data.
  void hearOnAir(Uint8List raw) {
    if (ready) {
      hear(raw);
    } else if (queuesOffline && isFlood(raw)) {
      final record = ChannelKeys.fromSecret(
        secret: secret,
      ).unseal(payload: testkitPayload(raw: raw));
      offlineQueue.add(
        Uint8List.fromList([
          mkRespChannelDataRecv, 24, 0, 0, queueSlot, 2, //
          mkChannelDataType & 0xff, mkChannelDataType >> 8, record.length,
          ...record,
        ]),
      );
    }
  }

  /// The connector drains the queue to the app, as it does once the
  /// channels are read.
  void drainOfflineQueue() {
    final frames = List.of(offlineQueue);
    offlineQueue.clear();
    frames.forEach(push);
  }
}

/// A store whose first read can be held.
class GatedStore extends MemoryStore {
  Completer<void>? loadGate;

  @override
  Future<Map<RecordKey, Uint8List>> loadRecords() async {
    await loadGate?.future;
    return super.loadRecords();
  }
}

/// A member: an engine on a fake companion, with its own store.
class Node {
  Node(this.name, this.mesh, Uint8List prefix, int seed, {MemoryStore? store})
    : radio = MeshRadio(name, mesh),
      store = store ?? MemoryStore() {
    this.store.companion = radio;
    engine = MeshkeepChannelEngine(
      link: radio,
      clock: mesh.clock,
      store: this.store,
      secret: secret,
      senderPrefix: prefix,
      terms: terms(),
      slotName: 'Marshals',
      rng: () => MkRng.seeded(seed: seed),
    );
    engine.events.listen(events.add);
  }

  final String name;
  final Mesh mesh;
  final MeshRadio radio;
  final MemoryStore store;
  final List<MemberEvent> events = [];
  late final MeshkeepChannelEngine engine;

  /// Messages from other members, in the order they arrived.
  List<MemberEvent> get received =>
      events.where((e) => e.kind == MemberEventKind.message).toList();

  OutboxState state(MessageId id) => engine.outboxState(id)!;
}

/// Packets between members and one real depot, on one fake clock.
class Mesh {
  Mesh() : clock = FakeClock() {
    depotMachine = testkitDepotNew(
      secret: secret,
      depot: depot,
      seed: seedDepot,
      monoMs: clock.mono,
    );
  }

  final FakeClock clock;
  late final TestkitDepot depotMachine;
  final Map<String, Node> nodes = {};
  final List<_Air> _queue = [];

  /// Decides which packets are lost.
  Loss? loss;

  Node add(String name, List<int> prefix, int seed, {MemoryStore? store}) =>
      nodes[name] = Node(
        name,
        this,
        Uint8List.fromList(prefix),
        seed,
        store: store,
      );

  /// Starts every engine and connects every companion.
  Future<void> startAll() async {
    for (final n in nodes.values) {
      await n.engine.start();
      await n.engine.settled();
      n.radio.connect();
      await n.engine.settled();
    }
  }

  void transmit(String from, Uint8List raw) => _queue.add(_Air(from, raw));

  bool _lost(String from, String to, Uint8List raw) =>
      loss?.call(from, to, raw) ?? false;

  /// Moves packets until nothing more is sent at the current time.
  Future<void> pump() async {
    for (var i = 0; i < 200; i++) {
      for (final n in nodes.values) {
        await n.engine.settled();
      }
      final due = testkitDepotNextDeadline(depot: depotMachine);
      if (due != null && due <= clock.mono) {
        for (final o in testkitDepotTick(
          depot: depotMachine,
          monoMs: clock.mono,
        )) {
          _queue.add(_Air('D', Uint8List.fromList(o)));
        }
      }
      if (_queue.isEmpty) return;
      final batch = List.of(_queue);
      _queue.clear();
      for (final p in batch) {
        for (final n in nodes.values) {
          if (n.name == p.from) {
            // A repeater hands the sender its own flood back.
            if (isFlood(p.raw)) {
              n.radio.hearOnAir(testkitEcho(raw: p.raw));
            }
          } else if (!_lost(p.from, n.name, p.raw)) {
            n.radio.hearOnAir(p.raw);
          }
        }
        if (p.from != 'D' && !_lost(p.from, 'D', p.raw)) {
          for (final o in testkitDepotOnRaw(
            depot: depotMachine,
            monoMs: clock.mono,
            raw: p.raw,
          )) {
            _queue.add(_Air('D', Uint8List.fromList(o)));
          }
        }
      }
    }
    throw StateError('the mesh did not go quiet');
  }

  int? _nextEvent() {
    int? best;
    void take(int t) {
      if (best == null || t < best!) best = t;
    }

    for (final t in clock.timers) {
      if (!t.cancelled) take(t.at);
    }
    final d = testkitDepotNextDeadline(depot: depotMachine);
    if (d != null && d > clock.mono) take(d);
    return best;
  }

  /// Moves fake time on by [ms], delivering everything that happens.
  Future<void> run(int ms) async {
    final end = clock.mono + ms;
    var steps = 0;
    while (true) {
      if (++steps > 100000) throw StateError('too many steps');
      await pump();
      final next = _nextEvent();
      if (next == null || next > end) break;
      clock.advance(next > clock.mono ? next - clock.mono : 0);
    }
    clock.advance(end - clock.mono);
    await pump();
  }
}

Future<(Mesh, Node, Node)> startMesh() async {
  final mesh = Mesh();
  final sender = mesh.add('A', [0xa1, 0x02, 0x03, 0x04], seedSender);
  final receiver = mesh.add('B', [0xb1, 0x02, 0x03, 0x04], seedReceiver);
  await mesh.startAll();
  return (mesh, sender, receiver);
}

void main() {
  setUpAll(() async => MeshkeepCore.init());

  test('a send is stored and the receiver shows it', () async {
    final (mesh, sender, receiver) = await startMesh();
    final id = sender.engine.send('Checkpoint 4 clear')!;
    await mesh.run(2 * minute);

    expect(sender.state(id).kind, OutboxStateKind.stored);
    expect(sender.state(id).storedDepots, 1);
    expect(sender.radio.floods, hasLength(1));
    expect(receiver.received.map((e) => e.text), ['Checkpoint 4 clear']);
    expect(receiver.received.single.source, ReceiveSource.live);
    expect(
      receiver.engine
          .viewItems()
          .where((i) => i.kind == ViewItemKind.message)
          .map((i) => i.text),
      ['Checkpoint 4 clear'],
    );
  });

  test('a receiver that missed the flood catches up from the depot', () async {
    final (mesh, sender, receiver) = await startMesh();
    mesh.loss = (from, to, raw) => from == 'A' && to == 'B';
    final id = sender.engine.send('Checkpoint 4 clear')!;
    await mesh.run(5000);
    expect(receiver.received, isEmpty);

    mesh.loss = null;
    await mesh.run(5 * minute);
    expect(receiver.received.map((e) => e.text), ['Checkpoint 4 clear']);
    expect(receiver.received.single.source, ReceiveSource.depot);
    expect(sender.state(id).kind, OutboxStateKind.stored);
    expect(sender.radio.floods, hasLength(1));
  });

  test('a sender whose link drops before the announcement is stored on '
      'return, with one broadcast', () async {
    final (mesh, sender, _) = await startMesh();
    final id = sender.engine.send('Checkpoint 4 clear')!;
    await mesh.run(3000);
    expect(sender.state(id).kind, OutboxStateKind.sent);

    sender.radio.disconnect();
    await mesh.run(2 * minute);
    expect(sender.state(id).kind, OutboxStateKind.sent);

    sender.radio.connect();
    // One long advance driven by nextDeadline alone.
    await mesh.run(40 * minute);
    expect(sender.state(id).kind, OutboxStateKind.stored);
    expect(sender.state(id).storedDepots, 1);
    expect(sender.radio.floods, hasLength(1), reason: 'never flooded again');
  });

  test('no depot in reach shows Waiting, then No depot in reach', () async {
    final (mesh, sender, _) = await startMesh();
    mesh.loss = (from, to, raw) => from == 'D' || to == 'D';
    final id = sender.engine.send('Checkpoint 4 clear')!;
    await mesh.run(5000);
    expect(sender.state(id).kind, OutboxStateKind.sent);

    await mesh.run(15 * minute);
    expect(sender.state(id).kind, OutboxStateKind.waiting);

    await mesh.run(25 * minute);
    expect(sender.state(id).kind, OutboxStateKind.held);
    expect(sender.radio.floods, hasLength(1));
  });

  test('a send is stored at 20% loss for every fixed seed', () async {
    final failures = <String>[];
    for (final seed in lossSeeds) {
      final (mesh, sender, _) = await startMesh();
      mesh.loss = lossPattern(seed);
      final id = sender.engine.send('Checkpoint 4 clear')!;
      await mesh.run(40 * minute);
      final s = sender.state(id);
      if (s.kind != OutboxStateKind.stored || s.storedDepots != 1) {
        failures.add(
          'seed $seed: ${s.kind} (${s.storedDepots} depots) at fake '
          't=${mesh.clock.mono ~/ 1000}s',
        );
      }
    }
    expect(failures, isEmpty);
  });

  test('records queued on the companion while away reach the engine once, '
      'however early the companion drains', () async {
    final mesh = Mesh();
    final sender = mesh.add('A', [0xa1, 0x02, 0x03, 0x04], seedSender);
    final store = GatedStore();
    final receiver = mesh.add(
      'B',
      [0xb1, 0x02, 0x03, 0x04],
      seedReceiver,
      store: store,
    );
    receiver.radio.queuesOffline = true;
    receiver.radio.slotMap[receiver.radio.queueSlot] = CompanionSlot(
      index: receiver.radio.queueSlot,
      name: 'Marshals',
      secret: secret,
    );
    await sender.engine.start();
    await sender.engine.settled();
    sender.radio.connect();
    await sender.engine.settled();

    sender.engine.send('Water at 12');
    sender.engine.send('Runner 212 through');
    await mesh.run(2 * minute);
    expect(receiver.radio.offlineQueue, hasLength(2));

    // The app opens. The companion drains while the engine still loads.
    store.loadGate = Completer<void>();
    final starting = receiver.engine.start();
    receiver.radio.connect();
    receiver.radio.drainOfflineQueue();
    store.loadGate!.complete();
    await starting;
    await receiver.engine.settled();

    expect(
      receiver.received.map((e) => e.text),
      unorderedEquals(['Water at 12', 'Runner 212 through']),
    );
    expect(
      receiver.received.map((e) => e.source),
      everyElement(ReceiveSource.companionQueue),
    );

    // The depot holds both too: its copies add nothing.
    await mesh.run(10 * minute);
    expect(receiver.received, hasLength(2));
    expect(
      receiver.engine
          .viewItems()
          .where((i) => i.kind == ViewItemKind.message)
          .map((i) => i.text),
      unorderedEquals(['Water at 12', 'Runner 212 through']),
    );
  });
}
