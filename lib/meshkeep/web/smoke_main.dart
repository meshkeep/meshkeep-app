// Meshkeep: browser smoke test of the Rust core, built as a web entry point of
// its own (the `web` job in .github/workflows/meshkeep-ci.yml, run by
// scripts/meshkeep/web-smoke.cjs). It starts the WebAssembly core the
// way the app does, parses an invite, seals and opens a record, and opens a
// channel as a member. The result is left in window.__mkSmoke as JSON for the
// headless browser to read. Not part of the app.

import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../bridge/api/invite.dart';
import '../bridge/api/keys.dart';
import '../bridge/api/member.dart';
import '../bridge/api/record.dart';
import '../bridge/api/rng.dart';
import '../bridge_init.dart';
import '../organiser/plan_file.dart';
import '../organiser/plan_ops.dart';
import '../util/hex.dart';

const _invite =
    'MESHKEEP:AEBQAEBBGJBVIZLWQ6MKTOWL3TW74DYAXFKWTAHTLZUQFUGR2LJ6BYPC4MJCG4TFMFSGS3THFVUGC3DGFVVTGZRZBRJGKYLENFXGOICIMFWGM';
const _payloadHex =
    'fec6b9630aca315f9a3a7440beedc33be4882db7ac4d6258be6721270f970e9b48191bc20f1e69a012f1b3ad73a2ea078b5d6f8bc285d7cb16b69fd23119675df0ec52';
const _secretHex = '102132435465768798a9bacbdcedfe0f';

Uint8List _unhex(String s) => Uint8List.fromList([
  for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16),
]);

void _check(Map<String, Object> out, String name, bool ok) => out[name] = ok;

Future<void> main() async {
  final out = <String, Object>{};
  try {
    await initMeshkeepCore();

    final invite = parseInvite(text: _invite);
    _check(out, 'parseInvite', invite.eventName == 'Reading Half');
    _check(out, 'buildInvite', buildInvite(invite: invite) == _invite);

    final secret = _unhex(_secretHex);
    final keys = ChannelKeys.fromSecret(secret: secret);
    final record = keys.buildRecord(
      header: RecordHeaderFields(
        version: 1,
        kind: 1,
        attempt: 0,
        senderPrefix: Uint8List.fromList([0xa1, 0xb2, 0xc3, 0xd4]),
        senderEpoch: 0x1234,
        sequence: 7,
        timestamp: 1767300000,
      ),
      content: RecordContent.ofText(text: 'Checkpoint 4 clear'),
    );
    final payload = keys.seal(record: record);
    _check(out, 'seal', hexOf(payload) == _payloadHex);
    final opened = keys.openPayload(payload: payload);
    _check(
      out,
      'open',
      opened.readable && opened.content?.text == 'Checkpoint 4 clear',
    );

    // The browser's own random source: two draws differ.
    final a = newChannelSecret(rng: MkRng.os());
    final b = newChannelSecret(rng: MkRng.os());
    _check(out, 'osRandom', a.length == 16 && hexOf(a) != hexOf(b));

    // A channel opened as a member: a message is queued, persisted and
    // handed to the radio, on fixed times.
    final member = Member(
      secret: secret,
      senderPrefix: Uint8List.fromList([0xa1, 0xb2, 0xc3, 0xd4]),
      terms: inviteTerms(invite: invite),
      rng: MkRng.seeded(seed: 0x5eed0001),
    );
    const now = 1000;
    const unix = 1767300000;
    member.start(monoMs: now, unixS: unix);
    final id = member.send(monoMs: now, unixS: unix, text: 'Runner 212');
    var persists = 0;
    while (true) {
      final o = member.pollOutput();
      if (o == null) break;
      if (o.kind == MemberOutputKind.persist) {
        persists++;
        member.persistDone(monoMs: now, unixS: unix, ok: true);
      }
    }
    final tx = member.pollTransmit(monoMs: now, unixS: unix);
    _check(
      out,
      'channel',
      id != null &&
          persists >= 2 &&
          tx != null &&
          member.status().outboxMessages == 1,
    );

    // Sealed plan files: seal and open run in a same-origin web worker under
    // the console CSP, off the main thread.
    final plan = planFromInvite(invite, '00000000000000a1', 1767312000);
    final planFile = await sealPlanFile(plan, 'correct horse battery');
    final openedPlan = await openPlanFile(planFile, 'correct horse battery');
    _check(
      out,
      'planFile',
      jsonEncode(openedPlan.toJson()) == jsonEncode(plan.toJson()),
    );
  } catch (e, s) {
    out['error'] = '$e\n$s';
  }
  out['ok'] =
      !out.containsKey('error') && out.values.every((v) => v is! bool || v);
  globalContext['__mkSmoke'] = jsonEncode(out).toJS;
  runApp(const SizedBox.shrink());
}
