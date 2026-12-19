// Meshkeep: the companion HELLO probe (meshkeep-spec#329) on a fake clock
// and a fake radio over the bridge's TestRadio.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/bridge/api/test_radio.dart';
import 'package:meshcore_open/connector/meshcore_protocol.dart'
    show respCodeBattAndStorage;
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/provision/frames.dart';
import 'package:meshcore_open/meshkeep/radio/radio_probe.dart';

import 'support/fake_clock.dart';
import 'support/flush.dart';
import 'support/fake_radio.dart';

// Fixed before the tests were written.
const seedProbe = 0x5eed0329;
const seedProbeNewer = 0x5eed032a;

void main() {
  setUpAll(() async => MeshkeepCore.init());

  FakeRadio meshkeepRadio({int seed = seedProbe}) {
    final r = FakeRadio(seed: seed);
    r.connect();
    return r;
  }

  test('frame budget comes from the link and the negotiated MTU', () {
    expect(radioFrameBudget(isBle: false, mtu: null), 173);
    expect(radioFrameBudget(isBle: false, mtu: 23), 173);
    expect(radioFrameBudget(isBle: true, mtu: 176), 173);
    expect(radioFrameBudget(isBle: true, mtu: 185), 173);
    expect(radioFrameBudget(isBle: true, mtu: 63), 60);
    expect(radioFrameBudget(isBle: true, mtu: 23), 20);
    expect(radioFrameBudget(isBle: true, mtu: null), 20);
  });

  test('a Meshkeep radio answers HELLO and is detected', () async {
    final clock = FakeClock();
    final radio = meshkeepRadio();
    final probe = RadioProbe(clock: clock);
    final f = radioFrameBudget(isBle: radio.isBle, mtu: radio.mtu);
    expect(f, 173);

    final result = await probe.probe(radio, f);

    expect(result.outcome, RadioProbeOutcome.meshkeep);
    expect(result.frameBudget, 173);
    expect(result.hello!.eventVersion, 0x82);
    expect(result.hello!.capabilities & 3, 3);
    expect(radio.ops, [opHello]);
  });

  test(
    'a stock radio answers RESP_CODE_ERR and takes the stock path',
    () async {
      final clock = FakeClock();
      final radio = meshkeepRadio()..stockMode = true;
      final probe = RadioProbe(clock: clock);

      final result = await probe.probe(radio, 173);

      expect(result.outcome, RadioProbeOutcome.stock);
      expect(radio.ops, [opHello]);
    },
  );

  test('any other response code is stock', () async {
    final clock = FakeClock();
    final radio = meshkeepRadio()
      ..transformOut = (f) {
        if (f.length >= 4 && f[0] == respMeshkeep && f[1] == opHello) {
          final copy = Uint8List.fromList(f);
          copy[3] = statusUnknownOp;
          return copy;
        }
        return f;
      };
    final probe = RadioProbe(clock: clock);

    final result = await probe.probe(radio, 173);
    expect(result.outcome, RadioProbeOutcome.stock);
  });

  test('a wrong magic is stock', () async {
    final clock = FakeClock();
    final radio = meshkeepRadio()
      ..transformOut = (f) {
        if (f.length >= 6 && f[0] == respMeshkeep && f[1] == opHello) {
          final copy = Uint8List.fromList(f);
          copy[4] = 0;
          copy[5] = 0;
          return copy;
        }
        return f;
      };
    final probe = RadioProbe(clock: clock);

    final result = await probe.probe(radio, 173);
    expect(result.outcome, RadioProbeOutcome.stock);
  });

  test('silence for 2 s on the injected clock is stock', () async {
    final clock = FakeClock();
    final radio = meshkeepRadio()..silent = true;
    final probe = RadioProbe(clock: clock);
    var finished = false;
    RadioProbeResult? result;
    final future = probe.probe(radio, 173).then((r) {
      finished = true;
      result = r;
      return r;
    });
    await flush();
    expect(finished, isFalse);

    clock.advance(1999);
    await flush();
    expect(finished, isFalse);

    clock.advance(1);
    await flush();
    expect(finished, isTrue);
    expect(result!.outcome, RadioProbeOutcome.stock);
    await future;
  });

  test(
    'stock replies to the app own traffic during the HELLO wait are ignored',
    () async {
      final clock = FakeClock();
      final radio = meshkeepRadio()..holdFrames = true;
      final probe = RadioProbe(clock: clock);
      var finished = false;
      RadioProbeResult? result;
      final future = probe.probe(radio, 173).then((r) {
        finished = true;
        result = r;
        return r;
      });
      await flush();
      expect(radio.ops, [opHello]);
      expect(radio.heldFrames, isNotEmpty);

      // Replies to the app's own battery poll and another stock command
      // arrive before HELLO's answer.
      radio.injectFrame(
        Uint8List.fromList([respCodeBattAndStorage, 0, 0, 0, 0, 0, 0]),
      );
      radio.injectFrame(Uint8List.fromList([respStockErr, 2]));
      await flush();
      expect(finished, isFalse);
      expect(radio.helloRejectedCount, 0);

      radio.releaseFrames();
      await flush();
      expect(finished, isTrue);
      expect(result!.outcome, RadioProbeOutcome.meshkeep);
      await future;
    },
  );

  test('F 60 forces the stock path and sends no HELLO', () async {
    final clock = FakeClock();
    final radio = meshkeepRadio()
      ..isBle = true
      ..mtu = 63;
    final probe = RadioProbe(clock: clock);
    final f = radioFrameBudget(isBle: radio.isBle, mtu: radio.mtu);
    expect(f, 60);

    final result = await probe.probe(radio, f);
    expect(result.outcome, RadioProbeOutcome.stock);
    expect(radio.sent, isEmpty);
  });

  test('a newer event version needs an app update', () async {
    final clock = FakeClock();
    final radio = FakeRadio(
      seed: seedProbeNewer,
      radio: TestRadio.withConfig(
        seed: seedProbeNewer,
        capabilities: 3,
        eventVersion: 0x83,
        commandVersion: 0x82,
      ),
    )..connect();
    final probe = RadioProbe(clock: clock);

    final result = await probe.probe(radio, 173);
    expect(result.outcome, RadioProbeOutcome.needsUpdate);
    expect(result.hello!.eventVersion, 0x83);
  });
}
