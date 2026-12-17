// Meshkeep: the `DEPOT_ANNOUNCEMENTS` reply (meshkeep-spec docs/wire-format.md
// section 8): a depot channel's last announcements, newest first.

import 'dart:typed_data';

const int maxAnnouncements = 8;

/// One announcement the depot sent.
class Announcement {
  const Announcement({
    required this.timeS,
    required this.kind,
    required this.where,
    required this.prefixes,
  });

  /// The depot's running time in seconds when it sent.
  final int timeS;

  /// 0 idle, 1 new prefixes.
  final int kind;

  /// 0 zero-hop, 1 to 8 area path n, 0xFF a reversed arrival path.
  final int where;

  /// How many prefixes it listed.
  final int prefixes;

  Map<String, Object?> toJson() => {
    't': timeS,
    'kind': kind,
    'where': where,
    'prefixes': prefixes,
  };

  static Announcement? fromJson(Object? j) {
    if (j is! Map) return null;
    final t = j['t'];
    final k = j['kind'];
    final w = j['where'];
    final p = j['prefixes'];
    if (t is! int || k is! int || w is! int || p is! int) return null;
    return Announcement(timeS: t, kind: k, where: w, prefixes: p);
  }
}

/// The body of a reply: channels the depot holds, then the entries of the
/// channel asked for. Null if the body is malformed.
({int channels, List<Announcement> entries})? parseAnnouncements(
  List<int> body,
) {
  if (body.isEmpty) return null;
  final channels = body[0];
  if (body.length == 1) return (channels: channels, entries: const []);
  final k = body[1];
  if (k > maxAnnouncements || body.length != 2 + 7 * k) return null;
  final d = ByteData.sublistView(Uint8List.fromList(body));
  return (
    channels: channels,
    entries: [
      for (var i = 0; i < k; i++)
        Announcement(
          timeS: d.getUint32(2 + 7 * i, Endian.little),
          kind: body[6 + 7 * i],
          where: body[7 + 7 * i],
          prefixes: body[8 + 7 * i],
        ),
    ],
  );
}
