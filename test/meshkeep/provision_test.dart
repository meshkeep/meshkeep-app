// Meshkeep: depot provisioning from the app (meshkeep-spec#88), against the
// core's sub-protocol server through the bridge, on a fake clock.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/bridge/api/invite.dart';
import 'package:meshcore_open/meshkeep/bridge/api/keys.dart';
import 'package:meshcore_open/meshkeep/bridge/api/provision.dart';
import 'package:meshcore_open/meshkeep/bridge/api/test_depot.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/invite/invite_qr.dart';
import 'package:meshcore_open/meshkeep/invite/invite_share.dart';
import 'package:meshcore_open/meshkeep/provision/client.dart';
import 'package:meshcore_open/meshkeep/provision/controller.dart';
import 'package:meshcore_open/meshkeep/provision/frames.dart';
import 'package:meshcore_open/meshkeep/provision/links.dart';
import 'package:meshcore_open/meshkeep/provision/messages.dart';
import 'package:meshcore_open/meshkeep/provision/provision_screen.dart';
import 'package:meshcore_open/meshkeep/provision/provisioner.dart';

import 'support/depot_link.dart';
import 'support/fake_clock.dart';
import 'support/flush.dart';
import 'support/lcg.dart';

// Fixed before the tests were written.
const seedDepot = 0x5eed0088;
const seedDraw = 0x5eed0089;

const pw = 'correct horse';

Uint8List secretOf(int n) =>
    Uint8List.fromList(List.generate(16, (i) => n + i));

Invite inviteFor(Uint8List secret, {List<Uint8List> depots = const []}) =>
    Invite(
      version: 3,
      secret: secret,
      validFrom: wall0,
      validUntil: wall0 + 86400,
      depots: depots,
      region: '#reading-half-k3f9',
      eventName: 'Reading Half',
    );

class Rig {
  Rig({
    int transport = 0,
    bool repeater = false,
    bool espnow = true,
    this.f = frameMax,
    TestDepot? depot,
  }) : depot = depot ?? TestDepot(espnow: espnow, seed: seedDepot),
       clock = FakeClock() {
    link = DepotLink(this.depot, transport: transport, repeater: repeater);
    client = DepotClient(link: link, clock: clock, f: f);
    prov = DepotProvisioner(client: client, random: Lcg(seedDraw).bytes);
    handshake = transport == 0;
  }

  final TestDepot depot;
  final FakeClock clock;
  final int f;
  late final DepotLink link;
  late final DepotClient client;
  late final DepotProvisioner prov;
  late final bool handshake;

  Future<ProvDepotInfo> open() => prov.open(handshake: handshake);

  Future<ProvDepotInfo> openAndClaim() async {
    final i = await open();
    expect(i.passwordSet, isFalse);
    await prov.claim(pw);
    return i;
  }

  /// A request on its own, to see what the depot answers.
  Future<ProvResponse> rawInfo() => client.run(client.core.depotInfo());
}

void main() {
  setUpAll(() async => MeshkeepCore.init());

  group('frames', () {
    test('an area path is path_len then path', () {
      expect(parseAreaPath('02 aa bb'), [2, 0xaa, 0xbb]);
      expect(parseAreaPath('02 aa'), isNull);
      expect(parseAreaPath('zz'), isNull);
      // hash size 2, 2 hops: 4 bytes.
      expect(parseAreaPath('42 01 02 03 04'), [0x42, 1, 2, 3, 4]);
    });

    test('hex takes digits only, never a sign', () {
      expect(unhex('-1'), isNull);
      expect(unhex('+1'), isNull);
      expect(unhex('02-1'), isNull);
      expect(parseAreaPath('01-1'), isNull);
      expect(unhex('0aFf'), [0x0a, 0xff]);
    });
  });

  group('repeater deframer', () {
    List<Uint8List> ingest(ProvDeframer d, List<int> bytes) {
      d.push(bytes: bytes);
      final out = <Uint8List>[];
      for (var f = d.nextFrame(); f != null; f = d.nextFrame()) {
        out.add(f);
      }
      return out;
    }

    test('skips CLI noise and false frames between frames', () {
      final d = ProvDeframer(mode: ProvMode.repeater);
      final good = [respMeshkeep, opHello, 1, 0];
      final out = ingest(d, [
        ...'> ver\r\n  -> v1\r\n'.codeUnits,
        ...[0x3e, 0x05, 0x00, 0x68, 0x65, 0x6c, 0x6c, 0x6f],
        ...[0x3e, good.length, 0, ...good],
        ...'[log]\r\n'.codeUnits,
        ...[0x3e, 2, 0, respStockErr, 1],
      ]);
      expect(out, [
        good,
        [respStockErr, 1],
      ]);
    });

    test('a frame of another first byte is taken by a companion only', () {
      final bytes = [0x3e, 3, 0, 0x07, 0x01, 0x02];
      expect(ingest(ProvDeframer(mode: ProvMode.repeater), bytes), isEmpty);
      expect(ingest(ProvDeframer(mode: ProvMode.companion), bytes), [
        [0x07, 0x01, 0x02],
      ]);
    });

    test('the handshake answer tells the build', () {
      expect(buildFromHandshake(frame: [respStockErr, 1]), ProvMode.repeater);
      expect(
        buildFromHandshake(frame: [respStockDeviceInfo, 3]),
        ProvMode.companion,
      );
      expect(buildFromHandshake(frame: [0x07]), isNull);
    });
  });

  group('provisioning', () {
    test('claim, add, check the digest, pin D, end with HELLO', () async {
      final r = Rig();
      await r.openAndClaim();
      final inv = inviteFor(secretOf(0x10));
      final res = await r.prov.add(inv);

      expect(res.depotId, hasLength(4));
      expect(res.reissued, isTrue);
      expect(res.invite.version, inv.version + 1);
      expect(res.invite.depots.single, res.depotId);
      expect(parseInvite(text: res.inviteText), res.invite);
      expect(r.depot.channels(), 1);
      expect(r.depot.epochOf(depotId: res.depotId), res.epoch);

      final held = await r.prov.channels();
      expect(held.single.hash, channelHash(secret: inv.secret));
      expect((await r.prov.info()).unlocked, isTrue);
      await r.prov.finish();
      // HELLO dropped the unlock.
      final info = parseDepotInfo(body: (await r.rawInfo()).body)!;
      expect(info.unlocked, isFalse);
      expect(info.passwordSet, isTrue);
    });

    test('the frame budget is respected at the smallest F', () async {
      final r = Rig(transport: 1, f: frameMin);
      await r.open();
      await r.prov.claim(pw);
      // 3 area paths of 32 bytes: a 190 byte record, several parts.
      final path = [0x20, ...List.generate(32, (i) => i + 1)];
      final res = await r.prov.add(
        inviteFor(secretOf(0x20)),
        areaPaths: [for (var i = 0; i < 3; i++) Uint8List.fromList(path)],
      );
      expect(r.link.sent.every((f) => f.length <= frameMin), isTrue);
      expect(r.depot.channels(), 1);
      expect((await r.prov.channels()).single.data.pathCount, 3);
      expect(res.reissued, isTrue);
    });

    test('adding again with new area paths keeps the epoch', () async {
      final r = Rig();
      await r.openAndClaim();
      final first = await r.prov.add(inviteFor(secretOf(0x10)));
      final again = await r.prov.add(
        first.invite,
        areaPaths: [
          Uint8List.fromList([2, 0xaa, 0xbb]),
        ],
      );
      expect(again.depotId, first.depotId);
      expect(again.reissued, isFalse);
      expect(again.invite, first.invite);
      expect(again.epoch, first.epoch);
      expect(r.depot.channels(), 1);
      expect((await r.prov.channels()).single.data.pathCount, 1);
    });

    test('a D left by an earlier attempt is reused and pinned', () async {
      final r = Rig();
      await r.openAndClaim();
      final inv = inviteFor(secretOf(0x10));
      final first = await r.prov.add(inv);
      // The invite never got D: add with the invite that does not pin it.
      final again = await r.prov.add(inv);
      expect(again.depotId, first.depotId);
      expect(again.reissued, isTrue);
      expect(again.invite.depots.single, first.depotId);
      expect(r.depot.channels(), 1);
    });

    test('another channel with the same hash gets a fresh D', () async {
      final r = Rig();
      await r.openAndClaim();
      final a = secretOf(0x10);
      final hash = channelHash(secret: a);
      Uint8List? b;
      for (var n = 1; n < 4096 && b == null; n++) {
        final s = Uint8List.fromList([n & 0xff, n >> 8, ...List.filled(14, 7)]);
        if (channelHash(secret: s) == hash) b = s;
      }
      expect(b, isNotNull, reason: 'a secret with the same channel hash');
      final other = await r.prov.add(inviteFor(b!));
      final mine = await r.prov.add(inviteFor(a));
      expect(mine.depotId, isNot(other.depotId));
      expect(r.depot.channels(), 2);
      // Both stay put on a repeat.
      final again = await r.prov.add(mine.invite);
      expect(again.depotId, mine.depotId);
      expect(r.depot.channels(), 2);
    });

    test('a tenth channel is refused as full', () async {
      final r = Rig();
      await r.openAndClaim();
      for (var n = 0; n < 9; n++) {
        await r.prov.add(inviteFor(secretOf(0x30 + n * 16)));
      }
      await expectLater(
        r.prov.add(inviteFor(secretOf(0xc0))),
        throwsA(
          isA<ProvisionException>().having(
            (e) => e.status,
            'status',
            statusErrFull,
          ),
        ),
      );
      expect(
        ProvText.failure(
          const ProvisionException(
            ProvisionFailure.status,
            status: statusErrFull,
          ),
        ),
        'Depot is full. Remove a channel first.',
      );
    });

    test('remove reissues the invite without D and repeats safely', () async {
      final r = Rig();
      await r.openAndClaim();
      final res = await r.prov.add(inviteFor(secretOf(0x10)));
      final next = await r.prov.remove(res.depotId, invite: res.invite);
      expect(next!.depots, isEmpty);
      expect(next.version, res.invite.version + 1);
      expect(r.depot.channels(), 0);
      // Not held any more: still OK, and nothing to reissue.
      expect(await r.prov.remove(res.depotId, invite: next), isNull);
    });

    test(
      'ESP-NOW settings are read back and the channel enters the invite',
      () async {
        final r = Rig();
        await r.openAndClaim();
        final res = await r.prov.add(inviteFor(secretOf(0x10)));
        final next = await r.prov.setEspNow(
          on: true,
          channel: 6,
          invite: res.invite,
        );
        expect(next!.espnowChannel, 6);
        expect(next.version, res.invite.version + 1);
        final info = await r.prov.info();
        expect(info.espnow, 1);
        expect(info.espnowChannel, 6);
        final off = await r.prov.setEspNow(on: false, channel: 1, invite: next);
        expect(off!.espnowChannel, isNull);
        expect((await r.prov.info()).espnow, 0);
        // The same channel: the invite is not reissued.
        expect(
          await r.prov.setEspNow(on: false, channel: 1, invite: off),
          isNull,
        );
      },
    );

    test('a depot without ESP-NOW reports none', () async {
      final r = Rig(espnow: false);
      final info = await r.open();
      expect(info.hasEspNow, isFalse);
    });

    test('reset over USB wipes channels and password', () async {
      final r = Rig();
      await r.openAndClaim();
      await r.prov.add(inviteFor(secretOf(0x10)));
      expect(await r.prov.reset(), ProvResetKind.wiped);
      // Until the reboot every frame is answered LOCKED.
      expect((await r.rawInfo()).status, statusLocked);
      r.depot.rebootAfterWipe(espnow: true);
      expect(r.depot.channels(), 0);
      final again = Rig(depot: r.depot);
      final info = await again.open();
      expect(info.passwordSet, isFalse);
      expect(info.channels, 0);
      await again.prov.claim(pw);
    });

    test('reset is refused over Bluetooth', () async {
      final r = Rig(transport: 1, f: frameMin);
      await r.open();
      await r.prov.claim(pw);
      await expectLater(
        r.prov.reset(),
        throwsA(
          isA<ProvisionException>().having(
            (e) => e.status,
            'status',
            statusNotAllowed,
          ),
        ),
      );
    });

    test('over an untrusted link claim is not allowed', () async {
      final r = Rig(transport: 3);
      await r.open();
      await expectLater(
        r.prov.claim(pw),
        throwsA(
          isA<ProvisionException>().having(
            (e) => e.status,
            'status',
            statusNotAllowed,
          ),
        ),
      );
    });

    test('a locked depot refuses ops until unlocked', () async {
      final r = Rig();
      await r.openAndClaim();
      await r.prov.finish();
      await expectLater(
        r.prov.channels(),
        throwsA(
          isA<ProvisionException>().having(
            (e) => e.status,
            'status',
            statusLocked,
          ),
        ),
      );
      await r.prov.unlock(pw);
      expect(await r.prov.channels(), isEmpty);
    });

    test(
      'wrong password: DENIED, then held off until a minute passes',
      () async {
        final r = Rig();
        await r.openAndClaim();
        await r.prov.finish();
        for (var n = 1; n <= 5; n++) {
          await expectLater(
            r.prov.unlock('wrong horse'),
            throwsA(
              isA<ProvisionException>().having(
                (e) => e.status,
                'status',
                statusDenied,
              ),
            ),
          );
          expect(r.prov.denied, n);
        }
        expect(
          ProvText.failure(
            const ProvisionException(
              ProvisionFailure.status,
              status: statusDenied,
            ),
            denied: 1,
          ),
          'Wrong password.',
        );
        expect(
          ProvText.failure(
            const ProvisionException(
              ProvisionFailure.status,
              status: statusDenied,
            ),
            denied: 3,
          ),
          'Wrong password. Try again in a minute.',
        );
        // Held off: even the right one is refused.
        await expectLater(
          r.prov.unlock(pw),
          throwsA(isA<ProvisionException>()),
        );
        r.depot.setTime(monoMs: 61000);
        await r.prov.unlock(pw);
        expect(r.prov.denied, 0);
      },
    );

    test('a short password is not sent', () async {
      final r = Rig();
      await r.open();
      expect(() => r.prov.claim('short'), throwsArgumentError);
      expect(r.link.sent.where((f) => f[1] == opSetPassword), isEmpty);
    });

    test('a dropped reply is resent at 2 s, not before', () async {
      final r = Rig();
      await r.openAndClaim();
      r.link.dropOnce = (f) => f[1] == opDepotChannel;
      final op = r.prov.channels();
      await flush();
      final sentBefore = r.link.sent.length;
      r.clock.advance(1999);
      await flush();
      expect(r.link.sent.length, sentBefore);
      r.clock.advance(1);
      expect(await op, isEmpty);
      expect(r.link.sent.length, sentBefore + 1);
    });

    test('a lost reply to the add is resent with no second channel', () async {
      final r = Rig();
      await r.openAndClaim();
      r.link.dropOnce = (f) => f[1] == opConfigure;
      final op = r.prov.add(inviteFor(secretOf(0x10)));
      await flush();
      r.clock.advance(2000);
      final res = await op;
      expect(r.link.sent.where((f) => f[1] == opConfigure), hasLength(2));
      expect(r.depot.channels(), 1);
      expect(r.depot.epochOf(depotId: res.depotId), res.epoch);
      expect(res.reissued, isTrue);
    });

    test('a lost reply to a multi-part record restarts the transfer', () async {
      final r = Rig(transport: 1, f: frameMin);
      await r.open();
      await r.prov.claim(pw);
      // Lose the reply to the second part of the record.
      r.link.dropOnce = (f) => f[1] == opConfigure && f[3] == 1;
      final op = r.prov.add(inviteFor(secretOf(0x10)));
      await flush();
      r.clock.advance(2000);
      final res = await op;
      expect(r.depot.channels(), 1);
      expect(res.reissued, isTrue);
    });

    test('a garbled reply costs one resend', () async {
      final r = Rig();
      await r.openAndClaim();
      r.link.garbleOnce = (f) => f[1] == opDepotChannel;
      final op = r.prov.channels();
      await flush();
      r.clock.advance(2000);
      expect(await op, isEmpty);
    });

    test('no answer at all ends as noAnswer after the resends', () async {
      final r = Rig();
      r.link.dropAll = true;
      final op = r.prov.open(handshake: false);
      final seen = expectLater(
        op,
        throwsA(
          isA<ProvisionException>().having(
            (e) => e.failure,
            'failure',
            ProvisionFailure.noAnswer,
          ),
        ),
      );
      for (var i = 0; i < 6; i++) {
        await flush();
        r.clock.advance(2000);
      }
      await seen;
    });

    test('a radio that is not a depot is said so', () async {
      final c = DepotClient(
        link: _StockErrLink(),
        clock: FakeClock(),
        f: frameMax,
      );
      final p = DepotProvisioner(client: c, random: Lcg(1).bytes);
      await expectLater(
        p.open(handshake: false),
        throwsA(
          isA<ProvisionException>().having(
            (e) => e.failure,
            'failure',
            ProvisionFailure.notDepot,
          ),
        ),
      );
    });
  });

  group('repeater build', () {
    test('the whole visit works with CLI noise around every frame', () async {
      final r = Rig(repeater: true);
      await r.open();
      expect(r.prov.repeater, isTrue);
      await r.prov.claim(pw);
      final res = await r.prov.add(inviteFor(secretOf(0x10)));
      await r.prov.finish();
      expect(r.depot.channels(), 1);
      expect(res.reissued, isTrue);
    });

    test('a companion build is told apart', () async {
      final r = Rig();
      await r.open();
      expect(r.prov.repeater, isFalse);
    });
  });

  group('controller and screen', () {
    ProvisionController make(
      TestDepot depot, {
      ProvisionPlatform platform = ProvisionPlatform.usbAndBle,
      bool otherConnected = false,
    }) => ProvisionController(
      links: _FakeLinks(depot, platform, otherConnected),
      clock: FakeClock(),
      random: Lcg(seedDraw).bytes,
    );

    test('a visit over USB: claim, add, done', () async {
      final depot = TestDepot(espnow: true, seed: seedDepot);
      final c = make(depot);
      await c.connectUsb('/dev/ttyACM0');
      expect(c.stage, ProvisionStage.locked);
      await c.claim(pw);
      expect(c.stage, ProvisionStage.ready);
      expect(c.overUsb, isTrue);
      c.setInvite(inviteFor(secretOf(0x10)));
      await c.add('02 aa bb');
      expect(c.message, ProvText.added);
      expect(c.held.single.data.pathCount, 1);
      expect(c.reissuedText, startsWith('MESHKEEP:'));
      await c.finish();
      expect(c.stage, ProvisionStage.done);
      // HELLO went last, then the link closed.
    });

    test('a bad area path is refused before anything is sent', () async {
      final depot = TestDepot(espnow: true, seed: seedDepot);
      final c = make(depot);
      await c.connectUsb('p');
      await c.claim(pw);
      c.setInvite(inviteFor(secretOf(0x10)));
      await c.add('xyz');
      expect(c.messageIsError, isTrue);
      expect(c.message, ProvText.badPath);
      expect(depot.channels(), 0);
    });

    test('a wrong password is said once, then with the hint', () async {
      final depot = TestDepot(espnow: true, seed: seedDepot);
      final c = make(depot);
      await c.connectUsb('p');
      await c.claim(pw);
      await c.finish();
      final c2 = make(depot);
      await c2.connectUsb('p');
      expect(c2.stage, ProvisionStage.locked);
      await c2.unlock('wrong horse');
      expect(c2.message, 'Wrong password.');
      await c2.unlock('wrong horse');
      await c2.unlock('wrong horse');
      expect(c2.message, 'Wrong password. Try again in a minute.');
    });

    test('Bluetooth needs the radio connected over Bluetooth', () async {
      final depot = TestDepot(espnow: true, seed: seedDepot);
      final none = ProvisionController(
        links: _FakeLinks(
          depot,
          ProvisionPlatform.usbAndBle,
          false,
          ble: false,
        ),
        clock: FakeClock(),
      );
      await none.connectBle();
      expect(none.message, ProvText.connectRadioFirst);
      final other = ProvisionController(
        links: _FakeLinks(depot, ProvisionPlatform.usbAndBle, true, ble: false),
        clock: FakeClock(),
      );
      await other.connectBle();
      expect(other.message, ProvText.notBle);
    });

    group('reset', () {
      /// A repeater-build depot over USB, claimed and holding a channel.
      Future<(ProvisionController, FakeClock, TestDepot)> held(
        FirmwareSim sim,
      ) async {
        final depot = TestDepot(espnow: true, seed: seedDepot);
        final clock = FakeClock();
        final c = ProvisionController(
          links: _FakeLinks(
            depot,
            ProvisionPlatform.usbAndBle,
            false,
            sim: sim,
            repeater: true,
          ),
          clock: clock,
          random: Lcg(seedDraw).bytes,
        );
        await c.connectUsb('p');
        await c.claim(pw);
        c.setInvite(inviteFor(secretOf(0x10)));
        await c.add('');
        expect(depot.channels(), 1);
        return (c, clock, depot);
      }

      /// Runs [f], moving the fake clock on 1 s at a time until it ends.
      Future<void> drive(FakeClock clock, Future<void> f) async {
        var done = false;
        unawaited(f.whenComplete(() => done = true));
        for (var i = 0; i < 400 && !done; i++) {
          await flush();
          clock.advance(1000);
        }
        await flush();
        expect(done, isTrue);
      }

      test('the OK arrives: reset, no reconnect', () async {
        final sim = FirmwareSim();
        final (c, clock, _) = await held(sim);
        await drive(clock, c.reset());
        expect(c.message, ProvText.resetOk);
        expect(c.messageIsError, isFalse);
        expect(sim.ops.where((o) => o == opHello).length, 1);
      });

      test('a lost OK then NO_SESSION is confirmed after reconnecting', () async {
        final sim = FirmwareSim()..dropResetOk = true;
        final (c, clock, depot) = await held(sim);
        await drive(clock, c.reset());
        expect(c.message, ProvText.resetOk);
        expect(c.messageIsError, isFalse);
        expect(depot.channels(), 0);
        // DEPOT_RESET, its resend, then the reconnect's HELLO, DEPOT_INFO, HELLO.
        expect(sim.ops.skip(sim.ops.lastIndexOf(opDepotReset) + 1), [
          opHello,
          opDepotInfo,
          opHello,
        ]);
      });

      test('a lost OK then silence while erasing is confirmed', () async {
        // The resends and the first reconnect's handshake go unanswered.
        final sim = FirmwareSim()
          ..dropResetOk = true
          ..eraseFrames = 7;
        final (c, clock, depot) = await held(sim);
        await drive(clock, c.reset());
        expect(c.message, ProvText.resetOk);
        expect(depot.channels(), 0);
      });

      test('a depot that never comes back is reported', () async {
        final sim = FirmwareSim()
          ..dropResetOk = true
          ..eraseFrames = 1 << 30;
        final (c, clock, _) = await held(sim);
        await drive(clock, c.reset());
        expect(c.message, ProvText.resetUnconfirmed);
        expect(c.messageIsError, isTrue);
      });

      test('a stopped depot offers only a reset, sent without a session', () async {
        final depot = TestDepot(espnow: true, seed: seedDepot);
        final sim = FirmwareSim()..stopped = true;
        final clock = FakeClock();
        final c = ProvisionController(
          links: _FakeLinks(
            depot,
            ProvisionPlatform.usbAndBle,
            false,
            sim: sim,
            repeater: true,
          ),
          clock: clock,
        );
        await c.connectUsb('p');
        expect(c.stage, ProvisionStage.stopped);
        expect(c.message, ProvText.stopped);
        await drive(clock, c.reset());
        expect(c.message, ProvText.resetOk);
        // Reset straight after HELLO, then reconnected and confirmed blank.
        expect(sim.ops, [
          opHello,
          opDepotReset,
          opHello,
          opDepotInfo,
          opHello,
        ]);
      });

      test('a stopped depot that still does not start is reported', () async {
        final depot = TestDepot(espnow: true, seed: seedDepot);
        final sim = FirmwareSim()
          ..stopped = true
          ..staysStopped = true;
        final clock = FakeClock();
        final c = ProvisionController(
          links: _FakeLinks(
            depot,
            ProvisionPlatform.usbAndBle,
            false,
            sim: sim,
            repeater: true,
          ),
          clock: clock,
        );
        await c.connectUsb('p');
        await drive(clock, c.reset());
        expect(c.message, ProvText.resetStillStopped);
        expect(c.messageIsError, isTrue);
      });

      test('a stopped depot that cannot wipe is an error', () async {
        final depot = TestDepot(espnow: true, seed: seedDepot);
        final sim = FirmwareSim()
          ..stopped = true
          ..stoppedResetStatus = 0x87;
        final clock = FakeClock();
        final c = ProvisionController(
          links: _FakeLinks(
            depot,
            ProvisionPlatform.usbAndBle,
            false,
            sim: sim,
            repeater: true,
          ),
          clock: clock,
        );
        await c.connectUsb('p');
        await drive(clock, c.reset());
        expect(c.messageIsError, isTrue);
        expect(c.message, startsWith('Depot error'));
      });

      test('a companion build answering UNKNOWN_OP is not a stopped depot', () async {
        final r = Rig();
        final sim = FirmwareSim()..stopped = true;
        final link = DepotLink(r.depot, sim: sim);
        final client = DepotClient(link: link, clock: FakeClock());
        final prov = DepotProvisioner(client: client, random: Lcg(seedDraw).bytes);
        await expectLater(
          prov.open(handshake: true),
          throwsA(
            isA<ProvisionException>().having(
              (e) => e.failure,
              'failure',
              ProvisionFailure.notDepot,
            ),
          ),
        );
      });
    });

    test('over Bluetooth reset is not offered', () async {
      final depot = TestDepot(espnow: true, seed: seedDepot);
      final c = make(depot);
      await c.connectBle();
      await c.claim(pw);
      expect(c.stage, ProvisionStage.ready);
      expect(c.overUsb, isFalse);
    });

    test(
      'a short password on claim shows the rule and sends nothing',
      () async {
        final depot = TestDepot(espnow: true, seed: seedDepot);
        final c = make(depot);
        await c.connectBle();
        await c.claim('short');
        expect(c.message, ProvText.passwordRule);
        expect(c.stage, ProvisionStage.locked);
        await c.claim(pw, confirm: 'other horse');
        expect(c.message, ProvText.passwordsDiffer);
        expect(c.stage, ProvisionStage.locked);
        await c.claim(pw, confirm: pw);
        expect(c.stage, ProvisionStage.ready);
      },
    );

    testWidgets('the password fields are cleared after every submit', (
      t,
    ) async {
      final depot = TestDepot(espnow: true, seed: seedDepot);
      final c = make(depot);
      await t.pumpWidget(
        MaterialApp(
          home: MeshkeepProvisionScreen(controller: c, scanner: null),
        ),
      );
      await t.tap(find.byKey(const Key('provision-connect-ble')));
      await t.pumpAndSettle();
      Future<void> submit(String a, String b) async {
        await t.enterText(find.byKey(const Key('provision-password')), a);
        await t.enterText(
          find.byKey(const Key('provision-password-confirm')),
          b,
        );
        await t.tap(find.byKey(const Key('provision-password-go')));
        await t.pumpAndSettle();
      }

      // Short, and then mismatched: both refused, both cleared.
      await submit('short', 'short');
      expect(find.text(ProvText.passwordRule), findsWidgets);
      expect(
        t
            .widget<TextField>(find.byKey(const Key('provision-password')))
            .controller!
            .text,
        isEmpty,
      );
      await submit(pw, 'other horse');
      expect(find.text(ProvText.passwordsDiffer), findsOneWidget);
      expect(
        t
            .widget<TextField>(
              find.byKey(const Key('provision-password-confirm')),
            )
            .controller!
            .text,
        isEmpty,
      );
      // The show toggle flips obscuring.
      expect(
        t
            .widget<TextField>(find.byKey(const Key('provision-password')))
            .obscureText,
        isTrue,
      );
      await t.tap(find.byKey(const Key('provision-password-show')));
      await t.pump();
      expect(
        t
            .widget<TextField>(find.byKey(const Key('provision-password')))
            .obscureText,
        isFalse,
      );
    });

    testWidgets('closing the screen ends the visit and disposes the controller', (
      t,
    ) async {
      final depot = TestDepot(espnow: true, seed: seedDepot);
      final links = _FakeLinks(depot, ProvisionPlatform.usbAndBle, false);
      final c = ProvisionController(
        links: links,
        clock: FakeClock(),
        random: Lcg(seedDraw).bytes,
      );
      await t.pumpWidget(
        MaterialApp(
          home: MeshkeepProvisionScreen(controller: c, scanner: null),
        ),
      );
      await c.connectBle();
      await c.claim(pw);
      expect(c.stage, ProvisionStage.ready);
      final link = links.lastBle!;
      expect(link.closed, isFalse);
      await t.pumpWidget(const SizedBox());
      await t.pump();
      // HELLO went last, then the link closed.
      expect(link.ops.last, opHello);
      expect(link.closed, isTrue);
      expect(
        () => ChangeNotifier.debugAssertNotDisposed(c),
        throwsFlutterError,
      );
    });

    test('an op finishing after dispose does not notify', () async {
      final depot = TestDepot(espnow: true, seed: seedDepot);
      final gate = Completer<void>();
      final c = ProvisionController(
        links: _GatedLinks(depot, gate.future),
        clock: FakeClock(),
        random: Lcg(seedDraw).bytes,
      );
      var notified = 0;
      c.addListener(() => notified++);
      final run = c.connectUsb('/dev/ttyACM0');
      expect(c.busy, isTrue);
      c.dispose();
      final before = notified;
      gate.complete();
      // Notifying a disposed ChangeNotifier would throw here.
      await run;
      expect(notified, before);
    });

    testWidgets('iOS says it has no USB and offers Bluetooth only', (t) async {
      final depot = TestDepot(espnow: true, seed: seedDepot);
      final c = make(depot, platform: ProvisionPlatform.bleOnly);
      await t.pumpWidget(
        MaterialApp(
          home: MeshkeepProvisionScreen(controller: c, scanner: null),
        ),
      );
      expect(find.byKey(const Key('provision-platform-note')), findsOneWidget);
      expect(find.text(ProvText.iosNoUsb), findsOneWidget);
      expect(find.byKey(const Key('provision-connect-usb')), findsNothing);
      expect(find.byKey(const Key('provision-connect-ble')), findsOneWidget);
    });

    testWidgets('claim, add and show the reissued invite as text', (t) async {
      t.view.physicalSize = const Size(800, 3000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final depot = TestDepot(espnow: true, seed: seedDepot);
      final c = make(depot);
      await t.pumpWidget(
        MaterialApp(
          home: MeshkeepProvisionScreen(controller: c, scanner: null),
        ),
      );
      await t.pump();
      await t.pump();
      await t.tap(find.byKey(const Key('provision-connect-ble')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('provision-password')), findsOneWidget);
      await t.enterText(find.byKey(const Key('provision-password')), pw);
      await t.enterText(
        find.byKey(const Key('provision-password-confirm')),
        pw,
      );
      await t.tap(find.byKey(const Key('provision-password-go')));
      await t.pumpAndSettle();
      // The ready screen has no password field; the typed text is gone.
      expect(find.byKey(const Key('provision-password')), findsNothing);
      final text = buildInvite(invite: inviteFor(secretOf(0x10)));
      await t.enterText(find.byKey(const Key('provision-invite')), text);
      await t.pump();
      await t.tap(find.byKey(const Key('provision-add')));
      await t.pumpAndSettle();
      expect(depot.channels(), 1);
      expect(c.message, ProvText.added);
      // The reissued invite shows as every invite does: no text on screen
      // until asked, nothing copied to the clipboard.
      expect(find.byType(InviteShareView), findsOneWidget);
      expect(find.byType(InviteQr), findsOneWidget);
      expect(find.text(c.reissuedText!), findsNothing);
      expect(find.text('Copy'), findsNothing);
      expect(find.text(ProvText.added), findsOneWidget);
      // Over Bluetooth there is no reset.
      expect(find.byKey(const Key('provision-reset')), findsNothing);
      await t.tap(find.byKey(const Key('provision-finish')));
      await t.pumpAndSettle();
      expect(find.text(ProvText.doneNote), findsWidgets);
    });
  });
}

class _FakeLinks implements ProvisionLinks {
  _FakeLinks(
    this.depot,
    this.platform,
    this.other, {
    this.ble = true,
    this.sim,
    this.repeater = false,
  });

  final TestDepot depot;
  final FirmwareSim? sim;
  final bool repeater;
  final bool other;
  final bool ble;

  @override
  final ProvisionPlatform platform;

  @override
  Future<List<String>> ports() async => const ['/dev/ttyACM0'];

  @override
  Future<ProvisionLink> openUsb(String port) async =>
      DepotLink(depot, sim: sim, repeater: repeater);

  /// The link last handed out by [connectedBle].
  DepotLink? lastBle;

  @override
  ProvisionLink? connectedBle() =>
      ble ? lastBle = DepotLink(depot, transport: 1) : null;

  @override
  bool get connectedOther => other;
}

/// Links whose USB open waits for [gate].
class _GatedLinks extends _FakeLinks {
  _GatedLinks(TestDepot depot, this.gate)
    : super(depot, ProvisionPlatform.usbAndBle, false);

  final Future<void> gate;

  @override
  Future<ProvisionLink> openUsb(String port) async {
    await gate;
    return super.openUsb(port);
  }
}

/// A radio that answers every frame with the stock `RESP_CODE_ERR`.
class _StockErrLink implements ProvisionLink {
  final _out = StreamController<Uint8List>.broadcast(sync: true);

  @override
  Stream<Uint8List> get frames => _out.stream;

  @override
  Future<void> send(Uint8List frame) async =>
      _out.add(Uint8List.fromList([respStockErr, 1]));

  @override
  void setMode(ProvMode mode) {}

  @override
  Future<void> close() async {}
}
