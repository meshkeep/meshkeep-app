// Meshkeep: creating and reissuing invites (meshkeep-spec#85), through the
// real core on the host VM, a fake clock and seeded randomness.

// ignore_for_file: implementation_imports, depend_on_referenced_packages

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/bridge/api/invite.dart';
import 'package:meshcore_open/meshkeep/bridge/api/rng.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/invite/invite_builder.dart';
import 'package:meshcore_open/meshkeep/invite/invite_form.dart';
import 'package:meshcore_open/meshkeep/invite/invite_qr.dart';
import 'package:meshcore_open/meshkeep/invite/invite_share.dart';
import 'package:meshcore_open/meshkeep/invite/invite_text.dart';
import 'package:meshcore_open/meshkeep/ui/join_screen.dart';
import 'package:meshcore_open/meshkeep/ui/strings.dart';
import 'package:qr/src/rs_block.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'bridge_cases.dart' as cases;
import 'support/fake_clock.dart' show FakeClock;
import 'support/ui_rig.dart' show Rig;

// Fixed before the tests were written.
const seedCreate = 0x5eed0085;
const seedOther = 0x5eed0086;

// 2026-01-02 00:00 and 2026-01-03 00:00 UTC.
const from = 1767312000;
const until = 1767398400;

Uint8List depot(int n) => Uint8List.fromList([n, n, n, n]);

InviteDraft draft({
  String name = 'Reading Half',
  int? validFrom = from,
  int? validUntil = until,
  List<Uint8List>? depots,
  String region = '',
  int? espnow,
}) => InviteDraft(
  eventName: name,
  validFrom: validFrom,
  validUntil: validUntil,
  depots: depots ?? [depot(1), depot(2)],
  region: region,
  espnowChannel: espnow,
);

/// Reads the text back out of a QR code's data codewords: undoes the block
/// interleaving, then reads the alphanumeric segment (mode, count, pairs).
String decodeAlphanumeric(QrCode qr) {
  // ignore: invalid_use_of_internal_member
  final cw = qr.dataCache;
  final blocks = QrRsBlock.getRSBlocks(qr.typeNumber, qr.errorCorrectLevel);
  final perBlock = [for (final _ in blocks) <int>[]];
  final maxData = blocks
      .map((b) => b.dataCount)
      .reduce((a, b) => a > b ? a : b);
  var k = 0;
  for (var i = 0; i < maxData; i++) {
    for (var r = 0; r < blocks.length; r++) {
      if (i < blocks[r].dataCount) perBlock[r].add(cw[k++]);
    }
  }
  final data = [for (final b in perBlock) ...b];
  var pos = 0;
  int bits(int n) {
    var v = 0;
    for (var j = 0; j < n; j++) {
      final byte = data[pos >> 3];
      v = (v << 1) | ((byte >> (7 - (pos & 7))) & 1);
      pos++;
    }
    return v;
  }

  expect(bits(4), 2, reason: 'alphanumeric mode');
  final count = bits(qr.typeNumber < 10 ? 9 : 11);
  const table = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ \$%*+-./:';
  final out = StringBuffer();
  for (var n = 0; n + 1 < count; n += 2) {
    final v = bits(11);
    out.write(table[v ~/ 45]);
    out.write(table[v % 45]);
  }
  if (count.isOdd) out.write(table[bits(6)]);
  return out.toString();
}

void main() {
  setUpAll(() async => MeshkeepCore.init());

  group('checks', () {
    List<InviteField> fields(InviteDraft d, {int? now}) => [
      for (final p in checkDraft(d, nowUnix: now)) p.field,
    ];

    test('a good draft has no problems', () {
      expect(checkDraft(draft(), nowUnix: from), isEmpty);
    });

    test('the name is required and at most 32 bytes', () {
      expect(fields(draft(name: '  ')), [InviteField.eventName]);
      expect(fields(draft(name: 'a' * 32)), isEmpty);
      expect(fields(draft(name: 'a' * 33)), [InviteField.eventName]);
      // 17 two-byte characters.
      expect(fields(draft(name: 'e' * 16 + '\u00e9' * 17)), [
        InviteField.eventName,
      ]);
    });

    test('the window must be read, ordered and not over', () {
      expect(fields(draft(validFrom: null)), [InviteField.window]);
      expect(fields(draft(validUntil: from)), [InviteField.window]);
      expect(fields(draft(), now: until + 1), [InviteField.window]);
      expect(fields(draft(), now: until), isEmpty);
    });

    test('depots: 4 bytes, no repeat, at most 8', () {
      expect(fields(draft(depots: [depot(1), depot(1)])), [
        InviteField.depots,
      ]);
      expect(fields(draft(depots: [Uint8List(3)])), [InviteField.depots]);
      expect(fields(draft(depots: [for (var i = 0; i < 8; i++) depot(i)])),
          isEmpty);
      expect(fields(draft(depots: [for (var i = 0; i < 9; i++) depot(i)])), [
        InviteField.depots,
      ]);
    });

    test('the region follows the core rules', () {
      expect(fields(draft(region: '#reading-1')), isEmpty);
      expect(fields(draft(region: 'reading')), [InviteField.region]);
      expect(fields(draft(region: '#Reading')), [InviteField.region]);
      expect(fields(draft(region: '#')), [InviteField.region]);
      expect(fields(draft(region: '#${'a' * 30}')), [InviteField.region]);
    });

    test('the ESP-NOW channel is 1 to 13', () {
      expect(fields(draft(espnow: 0)), [InviteField.espnowChannel]);
      expect(fields(draft(espnow: 14)), [InviteField.espnowChannel]);
      expect(fields(draft(espnow: 13)), isEmpty);
    });

    test('depot and date text', () {
      expect(depotHex(parseDepotHex(' A1b2C3d4 ')!), 'a1b2c3d4');
      expect(parseDepotHex('a1b2c3'), isNull);
      expect(parseDepotHex('zzzzzzzz'), isNull);
      expect(parseUtc('2026-01-02 00:00'), from);
      expect(parseUtc('2026-02-31 00:00'), isNull);
      expect(parseUtc('2026-01-02'), isNull);
    });
  });

  group('build', () {
    test('create: version 1, fresh secret, no region unless given', () {
      final inv = createInvite(draft(espnow: 6), MkRng.seeded(seed: seedCreate));
      expect(inv.version, 1);
      expect(inv.secret.length, 16);
      expect(inv.region, isEmpty);
      expect(inv.depots.map(depotHex), ['01010101', '02020202']);
      expect(inv.espnowChannel, 6);
      final back = parseInvite(text: buildInvite(invite: inv));
      expect(back, inv);
    });

    test('the same seed gives the same invite, another seed another secret', () {
      final a = createInvite(draft(), MkRng.seeded(seed: seedCreate));
      final b = createInvite(draft(), MkRng.seeded(seed: seedCreate));
      final c = createInvite(draft(), MkRng.seeded(seed: seedOther));
      expect(a, b);
      expect(a.secret, isNot(c.secret));
    });

    test('create keeps a region the organiser edited, and ESP-NOW 1 is dropped',
        () {
      final inv = createInvite(
        draft(region: '#rh-1', espnow: 1),
        MkRng.seeded(seed: seedCreate),
      );
      expect(inv.region, '#rh-1');
      expect(inv.espnowChannel, isNull);
    });

    test('create refuses a bad draft', () {
      expect(
        () => createInvite(draft(name: ''), MkRng.seeded(seed: seedCreate)),
        throwsA(isA<InviteInvalid>()),
      );
    });

    test('reissue: next version, same secret, name and region', () {
      final old = createInvite(draft(espnow: 6), MkRng.seeded(seed: seedCreate));
      final next = reissueInvite(
        old,
        draft(
          name: 'Another name',
          region: '#other',
          validUntil: until + 3600,
          depots: [depot(1), depot(2), depot(3)],
          espnow: 9,
        ),
      );
      expect(next.version, 2);
      expect(next.secret, old.secret);
      expect(next.eventName, old.eventName);
      expect(next.region, old.region);
      expect(next.validUntil, until + 3600);
      expect(next.depots.length, 3);
      expect(next.espnowChannel, 9);
      expect(inviteReplaces(newer: next, older: old), isTrue);
    });

    test('new secret: version 1, new secret, name and region kept, no depots', () {
      final old = createInvite(draft(), MkRng.seeded(seed: seedCreate));
      final fresh = newSecretInvite(old, MkRng.seeded(seed: seedOther));
      expect(fresh.version, 1);
      expect(fresh.secret, isNot(old.secret));
      expect(fresh.eventName, old.eventName);
      expect(fresh.region, old.region);
      expect(fresh.depots, isEmpty);
    });

    test('with a depot added or removed', () {
      final old = createInvite(draft(espnow: 6), MkRng.seeded(seed: seedCreate));
      final plus = inviteWithDepot(old, depot(3));
      expect(plus.version, 2);
      expect(plus.depots.map(depotHex), ['01010101', '02020202', '03030303']);
      expect(plus.espnowChannel, 6);
      expect(
        () => inviteWithDepot(old, depot(1)),
        throwsA(isA<InviteInvalid>()),
      );
      final minus = inviteWithoutDepot(plus, depot(2));
      expect(minus.version, 3);
      expect(minus.depots.map(depotHex), ['01010101', '03030303']);
    });

    test('a ninth depot is refused', () {
      final full = createInvite(
        draft(depots: [for (var i = 1; i <= 8; i++) depot(i)]),
        MkRng.seeded(seed: seedCreate),
      );
      expect(
        () => inviteWithDepot(full, depot(9)),
        throwsA(isA<InviteInvalid>()),
      );
    });
  });

  group('qr', () {
    test('error correction M, alphanumeric, and it decodes to the invite', () {
      final inv = createInvite(
        draft(espnow: 6),
        MkRng.seeded(seed: seedCreate),
      );
      final text = buildInvite(invite: inv);
      final qr = inviteQr(text);
      expect(qr.errorCorrectLevel, QrErrorCorrectLevel.M);
      final read = decodeAlphanumeric(qr);
      expect(read, text);
      expect(parseInvite(text: read), inv);
    });

    test('the example invite fits a small code', () {
      final qr = inviteQr(cases.inviteText);
      expect(qr.typeNumber, lessThanOrEqualTo(7));
      expect(decodeAlphanumeric(qr), cases.inviteText);
    });
  });

  group('form', () {
    final clock = FakeClock();
    // What the fake date and time picker returns next, as Unix seconds.
    final picks = <int>[];
    // The phone is an hour ahead of UTC.
    const offset = Duration(hours: 1);

    Future<List<(Invite, String)>> pumpForm(
      WidgetTester tester, {
      Invite? existing,
      int seed = seedCreate,
    }) async {
      tester.view.physicalSize = const Size(900, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final issued = <(Invite, String)>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: InviteForm(
              clock: clock,
              rng: MkRng.seeded(seed: seed),
              existing: existing,
              offsetAt: (_) => offset,
              pickTime: (_, _) async => picks.removeAt(0),
              onIssued: (i, t) => issued.add((i, t)),
            ),
          ),
        ),
      );
      return issued;
    }

    Finder field(String label) => find.widgetWithText(TextField, label);

    Finder shown(String key, String text) => find.descendant(
      of: find.byKey(ValueKey(key)),
      matching: find.text(text),
    );

    testWidgets('starts at the top of the hour for a day, shown local', (
      tester,
    ) async {
      picks.clear();
      await pumpForm(tester);
      // wall0 is 20:40 UTC, 21:40 on the phone.
      expect(shown('from-field', '2026-01-01 21:00'), findsOneWidget);
      expect(shown('until-field', '2026-01-02 21:00'), findsOneWidget);
      expect(
        find.text(InviteText.utc('2026-01-01 20:00 to 2026-01-02 20:00')),
        findsOneWidget,
      );
    });

    testWidgets('a picked local time is stored as UTC', (tester) async {
      picks.clear();
      final issued = await pumpForm(tester);
      await tester.enterText(field(InviteText.eventName), 'Reading Half');
      // 01:00 local on 2 January is 00:00 UTC.
      picks.add(from);
      await tester.tap(find.byKey(const ValueKey('from-field')));
      await tester.pump();
      picks.add(until);
      await tester.tap(find.byKey(const ValueKey('until-field')));
      await tester.pump();
      expect(shown('from-field', '2026-01-02 01:00'), findsOneWidget);
      expect(
        find.text(InviteText.utc('2026-01-02 00:00 to 2026-01-03 00:00')),
        findsOneWidget,
      );
      await tester.tap(find.text(InviteText.create));
      await tester.pump();
      expect(issued.single.$1.validFrom, from);
      expect(issued.single.$1.validUntil, until);
    });

    Future<void> openAdvanced(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('invite-advanced')));
      await tester.pump();
    }

    testWidgets('no depot ID entry, and region and ESP-NOW under Advanced', (
      tester,
    ) async {
      await pumpForm(tester);
      expect(find.text(InviteText.depotsLabel), findsNothing);
      expect(field(InviteText.region), findsNothing);
      expect(find.byKey(const ValueKey('espnow')), findsNothing);
      await openAdvanced(tester);
      expect(field(InviteText.region), findsOneWidget);
      expect(find.text(InviteText.regionHelp), findsOneWidget);
      expect(find.byKey(const ValueKey('espnow')), findsOneWidget);
    });

    testWidgets('shows each error under its field, then issues', (
      tester,
    ) async {
      final issued = await pumpForm(tester);
      await tester.tap(find.text(InviteText.create));
      await tester.pump();
      expect(find.text(InviteText.needName), findsOneWidget);
      expect(issued, isEmpty);

      await tester.enterText(field(InviteText.eventName), 'Reading Half');
      // 19:00 UTC, before the start at 20:00 UTC.
      picks.clear();
      picks.add(1767294000);
      await tester.tap(find.byKey(const ValueKey('until-field')));
      await tester.pump();
      await openAdvanced(tester);
      await tester.enterText(field(InviteText.region), 'reading');
      await tester.tap(find.text(InviteText.create));
      await tester.pump();
      expect(find.text(InviteText.endBeforeStart), findsOneWidget);
      expect(find.text(InviteText.badRegion), findsOneWidget);
      expect(issued, isEmpty);

      picks.add(1767340800);
      await tester.tap(find.byKey(const ValueKey('until-field')));
      await tester.pump();
      await tester.enterText(field(InviteText.region), '#reading-half-1');
      await tester.tap(find.text(InviteText.create));
      await tester.pump();
      expect(issued.length, 1);
      final inv = issued.single.$1;
      expect(inv.eventName, 'Reading Half');
      expect(inv.region, '#reading-half-1');
      expect(inv.version, 1);
      expect(inv.validUntil, 1767340800);
      expect(inv.depots, isEmpty);
      expect(parseInvite(text: issued.single.$2), inv);
    });

    testWidgets('a bad region opens Advanced to show its error', (
      tester,
    ) async {
      final issued = await pumpForm(tester);
      await tester.enterText(field(InviteText.eventName), 'Reading Half');
      await openAdvanced(tester);
      await tester.enterText(field(InviteText.region), 'reading');
      await openAdvanced(tester);
      expect(field(InviteText.region), findsNothing);
      await tester.tap(find.text(InviteText.create));
      await tester.pump();
      expect(find.text(InviteText.badRegion), findsOneWidget);
      expect(issued, isEmpty);
    });

    testWidgets('no region unless asked; Suggest makes one from the name', (
      tester,
    ) async {
      final issued = await pumpForm(tester);
      await tester.enterText(field(InviteText.eventName), 'Reading Half');
      await openAdvanced(tester);
      String region() =>
          tester.widget<TextField>(field(InviteText.region)).controller!.text;
      expect(region(), isEmpty);
      await tester.tap(find.byTooltip(InviteText.regenerate));
      await tester.pump();
      final first = region();
      expect(first, startsWith('#reading-half-'));
      await tester.tap(find.byTooltip(InviteText.regenerate));
      await tester.pump();
      expect(region(), startsWith('#reading-half-'));
      expect(region(), isNot(first));
      await tester.enterText(field(InviteText.region), '');
      await tester.tap(find.text(InviteText.create));
      await tester.pump();
      expect(issued.single.$1.region, isEmpty);
    });

    testWidgets('an ESP-NOW channel can be picked', (tester) async {
      final issued = await pumpForm(tester);
      await tester.enterText(field(InviteText.eventName), 'Reading Half');
      await openAdvanced(tester);
      await tester.tap(find.byKey(const ValueKey('espnow')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('6').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text(InviteText.create));
      await tester.pump();
      expect(issued.single.$1.espnowChannel, 6);
    });

    testWidgets('update: a pinned depot can be removed, none added', (
      tester,
    ) async {
      final old = createInvite(draft(), MkRng.seeded(seed: seedCreate));
      final issued = await pumpForm(tester, existing: old);
      expect(find.text(InviteText.reissueIntro), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('depot-01010101')),
          matching: find.byIcon(Icons.close),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('depot-01010101')), findsNothing);
      await tester.tap(find.text(InviteText.reissue));
      await tester.pump();
      expect(issued.single.$1.depots.map(depotHex), ['02020202']);
      expect(issued.single.$1.version, 2);
    });

    testWidgets('update fixes name and region and raises the version', (
      tester,
    ) async {
      final old = createInvite(
        draft(region: '#rh-1'),
        MkRng.seeded(seed: seedCreate),
      );
      final issued = await pumpForm(tester, existing: old);
      expect(
        tester.widget<TextField>(field(InviteText.eventName)).enabled,
        isFalse,
      );
      await openAdvanced(tester);
      expect(
        tester.widget<TextField>(field(InviteText.region)).enabled,
        isFalse,
      );
      await tester.tap(find.text(InviteText.reissue));
      await tester.pump();
      final next = issued.single.$1;
      expect(next.version, 2);
      expect(next.secret, old.secret);
      expect(next.region, '#rh-1');
    });

    testWidgets('update with New secret starts a new channel', (tester) async {
      final old = createInvite(draft(), MkRng.seeded(seed: seedCreate));
      final issued = await pumpForm(tester, existing: old, seed: seedOther);
      await tester.tap(find.text(InviteText.newSecret));
      await tester.pump();
      await tester.tap(find.text(InviteText.reissue));
      await tester.pump();
      final next = issued.single.$1;
      expect(next.version, 1);
      expect(next.secret, isNot(old.secret));
      expect(next.depots, isEmpty);
    });

    testWidgets('New secret clears the depots', (tester) async {
      final old = createInvite(draft(), MkRng.seeded(seed: seedCreate));
      await pumpForm(tester, existing: old);
      expect(find.byKey(const ValueKey('depot-01010101')), findsOneWidget);
      await tester.tap(find.text(InviteText.newSecret));
      await tester.pump();
      expect(find.byKey(const ValueKey('depot-01010101')), findsNothing);
      expect(find.byKey(const ValueKey('depot-02020202')), findsNothing);
    });
  });

  group('share', () {
    testWidgets('QR, password warning, text hidden until asked, share sheet', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(900, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final inv = createInvite(draft(), MkRng.seeded(seed: seedCreate));
      final text = buildInvite(invite: inv);
      final shared = <(String, String)>[];
      await tester.pumpWidget(
        MaterialApp(
          home: InviteShareScreen(
            invite: inv,
            text: text,
            share: (t, s) async => shared.add((t, s)),
          ),
        ),
      );
      expect(find.byType(QrImageView), findsOneWidget);
      expect(find.text(InviteText.passwordWarning), findsOneWidget);
      expect(find.text('Reading Half'), findsOneWidget);
      expect(find.text(text), findsNothing);

      await tester.tap(find.text(InviteText.showText));
      await tester.pump();
      expect(find.text(text), findsOneWidget);
      await tester.tap(find.text(InviteText.hideText));
      await tester.pump();
      expect(find.text(text), findsNothing);

      await tester.tap(find.text(InviteText.share));
      await tester.pump();
      expect(shared, [(text, 'Reading Half')]);
    });
  });

  group('join by scan', () {
    testWidgets('a scanned invite shows the event and enables Join', (
      tester,
    ) async {
      final r = Rig();
      await r.up();
      await tester.pumpWidget(
        MaterialApp(
          home: MeshkeepJoinScreen(
            session: r.session,
            scanner: (_) async => '  ${cases.inviteText}\n',
          ),
        ),
      );
      await tester.tap(find.text(MkText.scan));
      await tester.pumpAndSettle();
      expect(find.text('Reading Half'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, MkText.join))
            .onPressed,
        isNotNull,
      );
    });

    testWidgets('a scan that is not an invite is refused', (tester) async {
      final r = Rig();
      await r.up();
      await tester.pumpWidget(
        MaterialApp(
          home: MeshkeepJoinScreen(
            session: r.session,
            scanner: (_) async => 'MESHKEEP:AAAA',
          ),
        ),
      );
      await tester.tap(find.text(MkText.scan));
      await tester.pumpAndSettle();
      expect(find.text(MkText.notAnInvite), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, MkText.join))
            .onPressed,
        isNull,
      );
    });
  });
}
