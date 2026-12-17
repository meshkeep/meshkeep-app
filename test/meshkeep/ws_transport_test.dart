// Meshkeep: depot WiFi transport (meshkeep-spec#222), against the core's
// fake depot over a fake WebSocket. No clock is needed: the depot answers
// each frame at once.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/bridge/api/invite.dart';
import 'package:meshcore_open/meshkeep/bridge/api/test_depot.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/provision/client.dart';
import 'package:meshcore_open/meshkeep/provision/controller.dart';
import 'package:meshcore_open/meshkeep/provision/depot_wifi.dart';
import 'package:meshcore_open/meshkeep/provision/frames.dart';
import 'package:meshcore_open/meshkeep/provision/links.dart';
import 'package:meshcore_open/meshkeep/provision/messages.dart';
import 'package:meshcore_open/meshkeep/provision/provisioner.dart';
import 'package:meshcore_open/meshkeep/provision/ws_transport.dart';

import 'support/fake_clock.dart' show InertClock, InstantClock;
import 'support/lcg.dart';

// Fixed before the tests were written.
const seedDepot = 0x5eed0222;
const seedDraw = 0x5eed0223;
const pw = 'correct horse';

/// A WebSocket whose far end is a [TestDepot] on the depot's own WiFi.
class FakeSocket implements DepotSocket {
  FakeSocket(this.depot);

  final TestDepot depot;
  final _in = StreamController<Object?>(sync: true);
  final List<Uint8List> sent = [];
  bool closed = false;
  int? _code;

  /// Replaces the depot's answer to a frame.
  void Function()? onSend;

  /// Messages the app sees in front of the depot's real answers.
  final List<Object> before = [];

  @override
  Stream<Object?> get messages => _in.stream;

  @override
  int? get closeCode => _code;

  @override
  void sendBinary(Uint8List data) {
    sent.add(Uint8List.fromList(data));
    if (onSend != null) {
      onSend!();
      return;
    }
    for (final m in before) {
      _in.add(m);
    }
    for (final r in depot.rx(transport: 2, frame: data)) {
      _in.add(Uint8List.fromList(r));
    }
  }

  /// The depot sends [m] unprompted.
  void push(Object m) => _in.add(m);

  /// The depot closes with [code].
  void closeFromDepot(int code) {
    _code = code;
    unawaited(_in.close());
  }

  @override
  Future<void> close() async => closed = true;
}

class _WifiLinks implements ProvisionLinks, WifiProvisionLinks {
  _WifiLinks(this.socket, this.binder);

  final FakeSocket socket;
  final _Binder binder;

  @override
  ProvisionPlatform get platform => ProvisionPlatform.usbAndBle;

  @override
  bool get wifiAllowed => true;

  @override
  Future<ProvisionLink> openWifi() =>
      openDepotWifi(binder: binder, connect: () async => socket);

  @override
  Future<List<String>> ports() async => const [];

  @override
  Future<ProvisionLink> openUsb(String port) => throw UnimplementedError();

  @override
  ProvisionLink? connectedBle() => null;

  @override
  bool get connectedOther => false;
}

class _Binder implements NetworkBinder {
  final List<String> calls = [];
  bool fail = false;

  @override
  Future<void> bind() async {
    calls.add('bind');
    if (fail) throw StateError('no wifi');
  }

  @override
  Future<void> release() async => calls.add('release');
}

void main() {
  setUpAll(() async => MeshkeepCore.init());

  group('link', () {
    test('frames in and out are bare binary messages', () async {
      final sock = FakeSocket(TestDepot(espnow: true, seed: seedDepot));
      final link = WsProvisionLink(sock);
      final client = DepotClient(link: link, clock: InertClock());
      final prov = DepotProvisioner(client: client, random: Lcg(seedDraw).bytes);
      final info = await prov.open(handshake: false);
      expect(info.passwordSet, isFalse);
      expect(info.transport, 2);
      // HELLO first: a Meshkeep frame, no stock handshake, no serial header.
      expect(sock.sent.first[0], 0xD0);
      expect(sock.sent.first[1], opHello);
      expect(sock.sent.every((f) => f[0] != 0x3c), isTrue);
    });

    test('text messages and oversize frames are dropped', () async {
      final sock = FakeSocket(TestDepot(espnow: true, seed: seedDepot));
      sock.before
        ..add('{"text":"ignored"}')
        ..add(Uint8List(wsFrameLimit + 1))
        ..add(Uint8List(0));
      final link = WsProvisionLink(sock);
      final got = <Uint8List>[];
      link.frames.listen(got.add);
      final client = DepotClient(link: link, clock: InertClock());
      final prov = DepotProvisioner(client: client, random: Lcg(seedDraw).bytes);
      await prov.open(handshake: false);
      expect(got, isNotEmpty);
      expect(got.every((f) => f.isNotEmpty && f.length <= wsFrameLimit), isTrue);
      expect(got.every((f) => f[0] == 0x50), isTrue);
    });

    test('a frame of exactly 176 bytes is kept', () async {
      final sock = FakeSocket(TestDepot(espnow: true, seed: seedDepot));
      final link = WsProvisionLink(sock);
      final got = <Uint8List>[];
      link.frames.listen(got.add);
      sock.push(Uint8List(wsFrameLimit));
      expect(got.single.length, wsFrameLimit);
    });

    test('close 1013 is busy and sends refuse', () async {
      final sock = FakeSocket(TestDepot(espnow: true, seed: seedDepot));
      final link = WsProvisionLink(sock);
      sock.closeFromDepot(wsCloseBusy);
      expect(link.busy, isTrue);
      expect(
        link.send(Uint8List.fromList([0xD0, 1, 1])),
        throwsA(isA<DepotBusyException>()),
      );
    });

    test('another close code is not busy', () async {
      final sock = FakeSocket(TestDepot(espnow: true, seed: seedDepot));
      final link = WsProvisionLink(sock);
      sock.closeFromDepot(1000);
      expect(link.busy, isFalse);
      expect(
        link.send(Uint8List.fromList([0xD0, 1, 1])),
        throwsA(isA<LinkClosedException>()),
      );
    });

    test('close closes the socket and runs the callback', () async {
      final sock = FakeSocket(TestDepot(espnow: true, seed: seedDepot));
      var ran = false;
      final link = WsProvisionLink(sock, onClose: () async => ran = true);
      await link.close();
      expect(sock.closed, isTrue);
      expect(ran, isTrue);
    });
  });

  group('open', () {
    test('binds the network, and releases it on close', () async {
      final b = _Binder();
      final sock = FakeSocket(TestDepot(espnow: true, seed: seedDepot));
      final link = await openDepotWifi(binder: b, connect: () async => sock);
      expect(b.calls, ['bind']);
      await link.close();
      expect(b.calls, ['bind', 'release']);
    });

    test('a failed connect releases the network', () async {
      final b = _Binder();
      await expectLater(
        openDepotWifi(binder: b, connect: () async => throw const SocketException('x')),
        throwsA(isA<SocketException>()),
      );
      expect(b.calls, ['bind', 'release']);
    });

    test('no WiFi network: nothing connects', () async {
      final b = _Binder()..fail = true;
      var connected = false;
      await expectLater(
        openDepotWifi(binder: b, connect: () async {
          connected = true;
          return FakeSocket(TestDepot(espnow: true, seed: seedDepot));
        }),
        throwsA(isA<StateError>()),
      );
      expect(connected, isFalse);
    });
  });

  group('controller', () {
    ProvisionController make(FakeSocket s, _Binder b) => ProvisionController(
      links: _WifiLinks(s, b),
      clock: InertClock(),
      random: Lcg(seedDraw).bytes,
    );

    test('claim and add over the depot WiFi, no reset offered', () async {
      final depot = TestDepot(espnow: true, seed: seedDepot);
      final sock = FakeSocket(depot);
      final b = _Binder();
      final c = make(sock, b);
      expect(c.wifiAllowed, isTrue);
      await c.connectWifi();
      expect(c.stage, ProvisionStage.locked);
      await c.claim(pw);
      expect(c.stage, ProvisionStage.ready);
      expect(c.overWifi, isTrue);
      expect(c.overUsb, isFalse);
      c.setInvite(
        Invite(
          version: 3,
          secret: Uint8List.fromList(List.generate(16, (i) => 0x10 + i)),
          validFrom: 1767300000,
          validUntil: 1767300000 + 86400,
          depots: const [],
          region: '#reading-half-k3f9',
          eventName: 'Reading Half',
        ),
      );
      await c.add('02 aa bb');
      expect(c.message, ProvText.added);
      expect(depot.channels(), 1);
      await c.finish();
      expect(sock.closed, isTrue);
      expect(b.calls, ['bind', 'release']);
    });

    test('a busy depot says so and lets go of the network', () async {
      final sock = FakeSocket(TestDepot(espnow: true, seed: seedDepot))
        ..closeFromDepot(wsCloseBusy);
      final b = _Binder();
      final c = ProvisionController(
        links: _WifiLinks(sock, b),
        clock: InstantClock(),
        random: Lcg(seedDraw).bytes,
      );
      await c.connectWifi();
      expect(c.message, ProvText.depotBusy);
      expect(c.messageIsError, isTrue);
      expect(b.calls, ['bind', 'release']);
    });
  });

  group('failure paths', () {
    ProvisionController make(FakeSocket s, _Binder b) => ProvisionController(
      links: _WifiLinks(s, b),
      clock: InertClock(),
      random: Lcg(seedDraw).bytes,
    );

    test('an argument error on open closes the link and the binding', () async {
      final sock = FakeSocket(TestDepot(espnow: true, seed: seedDepot))
        ..onSend = () => throw ArgumentError('frame');
      final b = _Binder();
      final c = make(sock, b);
      await c.connectWifi();
      expect(c.messageIsError, isTrue);
      expect(sock.closed, isTrue);
      expect(b.calls, ['bind', 'release']);
    });

    test('a second connect closes the first link', () async {
      final sock = FakeSocket(TestDepot(espnow: true, seed: seedDepot));
      final b = _Binder();
      final c = make(sock, b);
      await c.connectWifi();
      expect(c.stage, ProvisionStage.locked);
      await c.connectWifi();
      // The reused fake socket cannot be listened to twice, so only the
      // order is checked: the old binding goes before the new one is taken.
      expect(b.calls.take(3), ['bind', 'release', 'bind']);
    });

    test('the binding is released in the background and taken on return',
        () async {
      final sock = FakeSocket(TestDepot(espnow: true, seed: seedDepot));
      final b = _Binder();
      final c = make(sock, b);
      await c.connectWifi();
      await c.appPaused();
      await c.appResumed();
      expect(b.calls, ['bind', 'release', 'bind']);
      await c.abandon();
      expect(b.calls.last, 'release');
    });

    test('a failed rebind on resume closes the link', () async {
      final sock = FakeSocket(TestDepot(espnow: true, seed: seedDepot));
      final b = _Binder();
      final c = make(sock, b);
      await c.connectWifi();
      await c.appPaused();
      b.fail = true;
      await c.appResumed();
      expect(sock.closed, isTrue);
      expect(c.messageIsError, isTrue);
      expect(b.calls.last, 'release');
    });

    test('a late 1013 shows busy, not a timeout', () async {
      final sock = FakeSocket(TestDepot(espnow: true, seed: seedDepot));
      // The close arrives after the first frame went out, with no reply.
      sock.onSend = () => sock.closeFromDepot(wsCloseBusy);
      final b = _Binder();
      final c = ProvisionController(
        links: _WifiLinks(sock, b),
        clock: InstantClock(),
        random: Lcg(seedDraw).bytes,
      );
      await c.connectWifi();
      expect(c.message, ProvText.depotBusy);
      expect(b.calls, ['bind', 'release']);
    });
  });

  group('dropped socket', () {
    test('a socket that closes mid-request fails it at once', () async {
      final sock = FakeSocket(TestDepot(espnow: true, seed: seedDepot));
      // The first frame goes out, then the socket drops with no reply.
      sock.onSend = () => sock.closeFromDepot(1000);
      final b = _Binder();
      // No timer ever fires: only the drop can end the request.
      final c = ProvisionController(
        links: _WifiLinks(sock, b),
        clock: InertClock(),
        random: Lcg(seedDraw).bytes,
      );
      unawaited(c.connectWifi());
      await pumpEventQueue();
      expect(c.busy, isFalse);
      expect(c.message, ProvText.unreachable);
      expect(c.messageIsError, isTrue);
      expect(sock.sent, hasLength(1));
      expect(b.calls, ['bind', 'release']);
    });

    test('the frames stream ends when the socket drops', () async {
      final sock = FakeSocket(TestDepot(espnow: true, seed: seedDepot));
      final link = WsProvisionLink(sock);
      var done = false;
      link.frames.listen((_) {}, onDone: () => done = true);
      sock.closeFromDepot(1000);
      expect(done, isTrue);
    });
  });

  group('platform config', () {
    test('Android allows cleartext to the depot only', () {
      final cfg = File('android/app/src/main/res/xml/network_security_config.xml')
          .readAsStringSync();
      expect(cfg, contains('cleartextTrafficPermitted="true"'));
      expect(cfg, contains('>192.168.4.1</domain>'));
      expect(RegExp('<domain ').allMatches(cfg).length, 1);
      expect(cfg, isNot(contains('base-config')));
      final manifest = File('android/app/src/main/AndroidManifest.xml')
          .readAsStringSync();
      expect(manifest, contains('android:networkSecurityConfig="@xml/network_security_config"'));
    });

    test('iOS allows local networking and says why', () {
      final plist = File('ios/Runner/Info.plist').readAsStringSync();
      final flat = plist.replaceAll(RegExp(r'\s+'), '');
      expect(flat, contains('<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>'));
      expect(flat, contains('<key>NSLocalNetworkUsageDescription</key>'));
      expect(flat, isNot(contains('NSAllowsArbitraryLoads')));
    });

    test('the depot URL is the access point address', () {
      expect(depotWifiUrl, 'ws://192.168.4.1/mk');
    });
  });
}
