// Calls into the Rust core through the bridge. Shared by
// test/meshkeep/bridge_test.dart (host VM) and
// integration_test/meshkeep_bridge_test.dart (Linux desktop app).
//
// The invite text and sealed payload are what meshkeep-core produces at the
// pinned commit for these fixed inputs; rust/tests/vectors holds the same
// values and rust/tests/bridge.rs checks them on the Rust side.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/bridge/api/error.dart';
import 'package:meshcore_open/meshkeep/bridge/api/invite.dart';
import 'package:meshcore_open/meshkeep/bridge/api/keys.dart';
import 'package:meshcore_open/meshkeep/bridge/api/member.dart';
import 'package:meshcore_open/meshkeep/bridge/api/record.dart';
import 'package:meshcore_open/meshkeep/bridge/api/rng.dart';
import 'package:meshcore_open/meshkeep/bridge/api/view.dart';

const inviteText =
    'MESHKEEP:AEBQAEBBGJBVIZLWQ6MKTOWL3TW74DYAXFKWTAHTLZUQFUGR2LJ6BYPC4MJCG4TFMFSGS3THFVUGC3DGFVVTGZRZBRJGKYLENFXGOICIMFWGM';
const payloadHex =
    'fec6b9630aca315f9a3a7440beedc33be4882db7ac4d6258be6721270f970e9b48191bc20f1e69a012f1b3ad73a2ea078b5d6f8bc285d7cb16b69fd23119675df0ec52';

final secret = Uint8List.fromList([
  0x10, 0x21, 0x32, 0x43, 0x54, 0x65, 0x76, 0x87, //
  0x98, 0xa9, 0xba, 0xcb, 0xdc, 0xed, 0xfe, 0x0f,
]);
final senderPrefix = Uint8List.fromList([0xa1, 0xb2, 0xc3, 0xd4]);

RecordHeaderFields header() => RecordHeaderFields(
  version: 1,
  kind: 1,
  attempt: 0,
  senderPrefix: senderPrefix,
  senderEpoch: 0x1234,
  sequence: 7,
  timestamp: 1767300000,
);

String hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void bridgeCases() {
  test('parses an invite', () {
    final invite = parseInvite(text: inviteText);
    expect(invite.version, 3);
    expect(invite.secret, secret);
    expect(invite.validFrom, 1767225600);
    expect(invite.validUntil, 1767830400);
    expect(invite.depots.map(hex), ['d0d1d2d3', 'e0e1e2e3']);
    expect(invite.region, '#reading-half-k3f9');
    expect(invite.eventName, 'Reading Half');
    expect(buildInvite(invite: invite), inviteText);
  });

  test('a bad invite throws MkError', () {
    expect(() => parseInvite(text: 'MESHKEEP:AAAA'), throwsA(isA<MkError>()));
  });

  test('seals and opens a record', () {
    final keys = ChannelKeys.fromSecret(secret: secret);
    expect(keys.channelHash, channelHash(secret: secret));
    final record = keys.buildRecord(
      header: header(),
      content: RecordContent.ofText(text: 'Checkpoint 4 clear'),
    );
    final payload = keys.seal(record: record);
    expect(hex(payload), payloadHex);

    final opened = keys.openPayload(payload: payload);
    expect(opened.readable, isTrue);
    expect(opened.header, header());
    expect(opened.content!.kind, ContentKind.text);
    expect(opened.content!.text, 'Checkpoint 4 clear');

    final tampered = Uint8List.fromList(payload);
    tampered[tampered.length - 1] ^= 1;
    expect(() => keys.openPayload(payload: tampered), throwsA(isA<MkError>()));
  });

  test('the view shows an opened record', () {
    final keys = ChannelKeys.fromSecret(secret: secret);
    final record = keys.buildRecord(
      header: header(),
      content: RecordContent.ofText(text: 'hello'),
    );
    final view = ChannelView();
    view.insertRecord(
      opened: keys.openRecord(record: record),
      receivedUnixS: 1767300005,
    );
    final items = view.items();
    expect(items.map((i) => i.kind), [ViewItemKind.gap, ViewItemKind.message]);
    expect(items[1].text, 'hello');
  });

  test('a member persists a new message before sending it', () {
    final terms = inviteTerms(invite: parseInvite(text: inviteText));
    final member = Member(
      secret: secret,
      senderPrefix: senderPrefix,
      terms: terms,
      rng: MkRng.seeded(seed: 0x5eed0001),
    );
    const now = 1000;
    const unix = 1767300000;
    member.start(monoMs: now, unixS: unix);
    final id = member.send(monoMs: now, unixS: unix, text: 'Runner 212');
    expect(id, isNotNull);
    var persists = 0;
    while (true) {
      final o = member.pollOutput();
      if (o == null) break;
      if (o.kind == MemberOutputKind.persist) {
        persists++;
        expect(member.pollTransmit(monoMs: now, unixS: unix), isNull);
        member.persistDone(monoMs: now, unixS: unix, ok: true);
      }
    }
    expect(persists, greaterThanOrEqualTo(2));
    expect(member.pollTransmit(monoMs: now, unixS: unix), isNotNull);
    expect(member.status().outboxMessages, 1);
  });
}
