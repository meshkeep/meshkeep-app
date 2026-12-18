// Meshkeep: depot provisioning over a serial port that carries raw bytes (the
// browser's Web Serial), against the core's fake depot behind a fake port.
// The port cuts what the depot says into chunks of a fixed size, so frames
// arrive split. Time is the fake clock; nothing waits.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/bridge/api/test_depot.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/provision/client.dart';
import 'package:meshcore_open/meshkeep/engine/clock.dart';
import 'package:meshcore_open/meshkeep/provision/controller.dart';
import 'package:meshcore_open/meshkeep/provision/frames.dart';
import 'package:meshcore_open/meshkeep/provision/links.dart';
import 'package:meshcore_open/meshkeep/provision/messages.dart';
import 'package:meshcore_open/meshkeep/provision/provisioner.dart';
import 'package:meshcore_open/meshkeep/provision/serial_link.dart';

import 'support/fake_clock.dart';
import 'support/flush.dart';
import 'support/lcg.dart';

// Fixed before the tests were written.
const seedDepot = 0x5eed0239;
const seedDraw = 0x5eed023a;
const pw = 'correct horse';

/// The far end: a [TestDepot] on a serial line, as a companion build or a
/// repeater build. Reads the app's `<` frames out of the bytes written.
class FakePort implements RawSerialPort {
  FakePort(this.depot, {this.repeater = false, this.chunk = 1 << 20});

  final TestDepot depot;
  final bool repeater;

  /// Most bytes in one chunk the app reads.
  final int chunk;
  final _in = StreamController<Uint8List>(sync: true);
  final List<int> _rx = [];

  /// Every byte the app wrote.
  final List<int> written = [];

  /// Every frame the app sent, without its header.
  final List<Uint8List> frames = [];
  bool closed = false;

  /// When set, nothing is answered.
  bool mute = false;

  @override
  Stream<Uint8List> get bytes => _in.stream;

  /// The device goes.
  void lose() => unawaited(_in.close());

  @override
  Future<void> close() async => closed = true;

  @override
  Future<void> write(Uint8List data) async {
    written.addAll(data);
    _rx.addAll(data);
    while (_rx.length >= 3) {
      if (_rx[0] != 0x3c) {
        _rx.removeAt(0);
        continue;
      }
      final n = _rx[1] | (_rx[2] << 8);
      if (_rx.length < 3 + n) return;
      final frame = Uint8List.fromList(_rx.sublist(3, 3 + n));
      _rx.removeRange(0, 3 + n);
      frames.add(frame);
      if (!mute) _answer(frame);
    }
  }

  void _answer(Uint8List f) {
    if (f[0] == cmdStockDeviceQuery) {
      _emit(repeater ? [respStockErr, 1] : [respStockDeviceInfo, 3, 0, 0]);
    } else if (f[0] == 1) {
      if (!repeater) _emit([respStockSelfInfo, 0, 0]);
    } else {
      for (final r in depot.rx(transport: 0, frame: f)) {
        _emit(r);
      }
    }
  }

  void _emit(List<int> p) {
    final framed = [0x3e, p.length & 0xff, p.length >> 8, ...p];
    final bytes = repeater
        ? [
            ...'mkdepot> status\r\n  -> ok\r\n[log] tick > 5\r\n'.codeUnits,
            0x3e, 5, 0, 0x68, 0x65, 0x6c, 0x6c, 0x6f, // a false frame
            ...framed,
            ...'  -> \r\n'.codeUnits,
          ]
        : framed;
    for (var i = 0; i < bytes.length; i += chunk) {
      _in.add(
        Uint8List.fromList(
          bytes.sublist(i, i + chunk > bytes.length ? bytes.length : i + chunk),
        ),
      );
    }
  }
}

class _Links implements ProvisionLinks {
  _Links(this.platform, [this.port]);

  @override
  final ProvisionPlatform platform;
  final FakePort? port;

  @override
  Future<List<String>> ports() async => const ['web:request - Choose a device'];

  @override
  Future<ProvisionLink> openUsb(String p) async => SerialProvisionLink(port!);

  @override
  ProvisionLink? connectedBle() => null;

  @override
  bool get connectedOther => false;
}

void main() {
  setUpAll(() async => MeshkeepCore.init());

  DepotProvisioner provisioner(SerialProvisionLink link, EngineClock c) =>
      DepotProvisioner(
        client: DepotClient(link: link, clock: c, f: frameMax),
        random: Lcg(seedDraw).bytes,
      );

  group('companion build', () {
    for (final chunk in [1, 5, 1 << 20]) {
      test('claims and unlocks with replies in chunks of $chunk', () async {
        final port = FakePort(
          TestDepot(espnow: true, seed: seedDepot),
          chunk: chunk,
        );
        final link = SerialProvisionLink(port);
        final prov = provisioner(link, FakeClock());
        final info = await prov.open(handshake: true);
        expect(info.passwordSet, isFalse);
        expect(info.transport, 0);
        expect(prov.repeater, isFalse);
        await prov.claim(pw);
        await link.close();
        expect(port.closed, isTrue);
      });
    }

    test(
      'every frame goes out as < , 2-byte little-endian length, frame',
      () async {
        final port = FakePort(TestDepot(espnow: true, seed: seedDepot));
        final link = SerialProvisionLink(port);
        await provisioner(link, FakeClock()).open(handshake: true);
        // The stock handshake first, then HELLO.
        expect(port.frames.first[0], cmdStockDeviceQuery);
        expect(
          port.frames.any((f) => f[0] == cmdMeshkeep && f[1] == opHello),
          isTrue,
        );
        var at = 0;
        for (final f in port.frames) {
          expect(port.written.sublist(at, at + 3), [
            0x3c,
            f.length & 0xff,
            f.length >> 8,
          ]);
          expect(port.written.sublist(at + 3, at + 3 + f.length), f);
          at += 3 + f.length;
        }
        expect(at, port.written.length);
      },
    );

    test('a frame over 172 bytes is refused and nothing is written', () async {
      final port = FakePort(TestDepot(espnow: true, seed: seedDepot));
      final link = SerialProvisionLink(port);
      expect(() => link.send(Uint8List(173)), throwsArgumentError);
      expect(port.written, isEmpty);
    });
  });

  group('repeater build', () {
    test('CLI echo, log lines and false frames are skipped', () async {
      final port = FakePort(
        TestDepot(espnow: true, seed: seedDepot),
        repeater: true,
        chunk: 3,
      );
      final link = SerialProvisionLink(port);
      final prov = provisioner(link, FakeClock());
      final info = await prov.open(handshake: true);
      expect(prov.repeater, isTrue);
      expect(info.passwordSet, isFalse);
      await prov.claim(pw);
    });
  });

  group('port lost', () {
    test('a request waiting on a reply fails at once', () async {
      final port = FakePort(TestDepot(espnow: true, seed: seedDepot))
        ..mute = true;
      final link = SerialProvisionLink(port);
      final client = DepotClient(link: link, clock: FakeClock());
      client.start();
      final done = client.run(client.core.depotInfo());
      final failed = expectLater(done, throwsA(isA<LinkClosedException>()));
      await flush();
      port.lose();
      await failed;
    });

    test('sending after the port went is refused', () async {
      final port = FakePort(TestDepot(espnow: true, seed: seedDepot));
      final link = SerialProvisionLink(port);
      port.lose();
      await Future<void>.delayed(Duration.zero);
      expect(
        () => link.send(Uint8List.fromList([22, 3])),
        throwsA(isA<LinkClosedException>()),
      );
    });

    test(
      'a silent depot gives up on the fake clock, with no real wait',
      () async {
        final port = FakePort(TestDepot(espnow: true, seed: seedDepot))
          ..mute = true;
        final link = SerialProvisionLink(port);
        final prov = provisioner(link, InstantClock());
        await expectLater(
          prov.open(handshake: true),
          throwsA(isA<ProvisionException>()),
        );
      },
    );
  });

  group('controller', () {
    ProvisionController make(ProvisionPlatform p, [FakePort? port]) =>
        ProvisionController(
          links: _Links(p, port),
          clock: FakeClock(),
          random: Lcg(seedDraw).bytes,
        );

    test('a visit over Web Serial: claim, then the port is closed', () async {
      final port = FakePort(TestDepot(espnow: true, seed: seedDepot), chunk: 7);
      final c = make(ProvisionPlatform.usbOnly, port);
      expect(c.usbAllowed, isTrue);
      expect(c.bleAllowed, isFalse);
      expect(c.platformNote, isNull);
      await c.connectUsb('web:request - Choose a device');
      expect(c.stage, ProvisionStage.locked);
      await c.claim(pw);
      expect(c.stage, ProvisionStage.ready);
      await c.finish();
      expect(port.closed, isTrue);
    });

    test('a browser without Web Serial is told which ones have it', () {
      final c = make(ProvisionPlatform.none);
      expect(c.usbAllowed, isFalse);
      expect(c.bleAllowed, isFalse);
      expect(c.platformNote, ProvText.webNo);
      expect(ProvText.webNo, 'Web Serial needs Chrome or Edge.');
    });
  });
}
