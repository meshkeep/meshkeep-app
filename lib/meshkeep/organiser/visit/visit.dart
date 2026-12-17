// Meshkeep: what a depot visit stores in the plan as `lastVisit` (meshkeep-spec
// docs/web-console.md, Events). The keys are the ones the health dashboard
// reads (`VisitFacts.fromJson`): `at`, `epoch`, `held`, `oldestHeldS` and in
// `info` `storeUsed`, `storeBytes`, `faults`.

import 'dart:typed_data';

import '../../bridge/api/provision.dart';
import '../../provision/announcements.dart';
import '../../provision/frames.dart' show hex, unhex;

/// A depot ID the digest is computed under. The digest covers only the area
/// paths, so any valid ID will do for a depot that has none yet.
final Uint8List _anyDepotId = Uint8List.fromList([1, 2, 3, 4]);

/// The area paths digest (bytes 0-3 of the SHA-256) of [paths] for a channel
/// with [secret]; null if the core refuses them.
Uint8List? planPathsDigest(Uint8List secret, List<Uint8List> paths) {
  try {
    return Uint8List.fromList(
      depotRecordDigest(
        record: depotRecord(
          secret: secret,
          depotId: _anyDepotId,
          areaPaths: paths,
        ),
      ),
    );
  } catch (_) {
    return null;
  }
}

/// What one visit read. [channel] is this event's `DEPOT_CHANNEL` entry
/// (null if the depot did not hold it), [announcements] its
/// `DEPOT_ANNOUNCEMENTS`. [expectedDigest] is the plan's area paths digest,
/// to set `pathsMatch`.
Map<String, Object?> buildVisit({
  required int? atUnixS,
  String? firmware,
  ProvDepotInfo? info,
  Uint8List? depotId,
  ProvChannelRead? channel,
  List<Announcement> announcements = const [],
  Uint8List? expectedDigest,
  bool removed = false,
}) {
  final digest = channel?.digest;
  return {
    'at': ?atUnixS,
    'firmware': ?firmware,
    if (depotId != null) 'depotId': hex(depotId),
    if (info != null)
      'info': {
        'channels': info.channels,
        'maxChannels': info.maxChannels,
        'storeState': info.storeState,
        'storeBytes': info.storeBytes,
        'storeUsed': info.storeUsed,
        'runningS': info.runningS,
        'faults': info.faults,
        'espnow': info.espnow,
        'espnowChannel': info.espnowChannel,
      },
    if (channel != null) ...{
      'epoch': channel.epoch,
      'held': channel.held,
      'oldestHeldS': channel.oldestS,
      'pathCount': channel.pathCount,
      'digest': hex(channel.digest),
      if (digest != null && expectedDigest != null)
        'pathsMatch': hex(digest) == hex(expectedDigest),
    },
    'announcements': [for (final a in announcements) a.toJson()],
    if (removed) 'removed': true,
  };
}

/// The fields of a stored visit, read tolerantly: a plan file from another
/// version may hold fewer.
class VisitView {
  const VisitView({
    this.atUnixS,
    this.firmware,
    this.depotId,
    this.faults,
    this.storeUsed,
    this.storeBytes,
    this.held,
    this.oldestHeldS,
    this.epoch,
    this.espnow,
    this.espnowChannel,
    this.announcements = const [],
    this.pathsMatch,
    this.removed = false,
  });

  factory VisitView.fromJson(Map<String, Object?> v) {
    final raw = v['info'];
    final info = raw is Map ? Map<String, Object?>.from(raw) : const {};
    int? n(Object? x) => x is int ? x : null;
    Object? pick(String k) => info[k] ?? v[k];
    final anns = v['announcements'];
    final id = v['depotId'];
    return VisitView(
      atUnixS: n(v['at']),
      firmware: v['firmware'] as String?,
      depotId: id is String ? unhex(id) : null,
      faults: n(pick('faults')),
      storeUsed: n(pick('storeUsed')),
      storeBytes: n(pick('storeBytes')),
      held: n(pick('held')),
      oldestHeldS: n(pick('oldestHeldS')),
      epoch: n(pick('epoch')),
      espnow: n(info['espnow']),
      espnowChannel: n(info['espnowChannel']),
      announcements: [
        if (anns is List)
          for (final a in anns) ?Announcement.fromJson(a),
      ],
      pathsMatch: v['pathsMatch'] is bool ? v['pathsMatch'] as bool : null,
      removed: v['removed'] == true,
    );
  }

  final int? atUnixS;
  final String? firmware;
  final Uint8List? depotId;
  final int? faults;
  final int? storeUsed;
  final int? storeBytes;
  final int? held;
  final int? oldestHeldS;
  final int? epoch;
  final int? espnow;
  final int? espnowChannel;
  final List<Announcement> announcements;

  /// False when the depot's area paths digest differed from the plan's.
  final bool? pathsMatch;

  /// The visit removed the event's channel.
  final bool removed;

  /// The depot reported ESP-NOW settings (a depot without ESP-NOW reports
  /// both as 0).
  bool get hasEspNow => (espnow ?? 0) != 0 || (espnowChannel ?? 0) != 0;
}
