// Meshkeep: the channel engine end to end (meshkeep-spec#170). Two engines on
// fake companions talk through a fake mesh to a real core depot, on one fake
// clock. No radio, no sleeps, no real waits: time moves only when the test
// moves it.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/bridge/api/member.dart';
import 'package:meshcore_open/meshkeep/bridge/api/rng.dart';
import 'package:meshcore_open/meshkeep/bridge/api/testkit.dart';
import 'package:meshcore_open/meshkeep/bridge/api/types.dart';
import 'package:meshcore_open/meshkeep/bridge/api/view.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/engine/channel_engine.dart';
import 'package:meshcore_open/meshkeep/engine/companion_link.dart';

import 'engine_test.dart'
    show FakeClock, FakeCompanion, MemoryStore, depot, secret, terms;

// Fixed before the tests were written.
const seedDepot = 0x5eed0170;
const seedSender = 0x5eed0171;
const seedReceiver = 0x5eed0172;

const minute = 60 * 1000;

/// Whether a packet from [from] to [to] is lost. Null delivers everything.
typedef Loss = bool Function(String from, String to, Uint8List raw);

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

  /// The radio hears [raw] on air, if a companion is connected.
  void hearOnAir(Uint8List raw) {
    if (ready) hear(raw);
  }
}

/// A member: an engine on a fake companion, with its own store.
class Node {
  Node(this.name, this.mesh, Uint8List prefix, int seed)
    : radio = MeshRadio(name, mesh),
      store = MemoryStore() {
    store.companion = radio;
    engine = MeshkeepChannelEngine(
      link: radio,
      clock: mesh.clock,
      store: store,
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

  Node add(String name, List<int> prefix, int seed) =>
      nodes[name] = Node(name, this, Uint8List.fromList(prefix), seed);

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
    await mesh.run(35 * minute);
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
}
