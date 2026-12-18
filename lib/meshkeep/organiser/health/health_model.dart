// Meshkeep: the event health facts and flags (meshkeep-spec docs/web-console.md,
// Health). Plain Dart over a source interface, so the rules run on a fake clock
// with no radio. Each fact carries its source and the time it was observed;
// nothing is inferred from silence beyond "not heard since".

import 'dart:typed_data';

import '../../provision/announcements.dart';
import '../../util/hex.dart';
import '../plan.dart';

/// A depot not heard for this long during the validity window is flagged.
const Duration notHeardAfter = Duration(minutes: 30);

/// Store used above this share of store bytes is flagged.
const int storeUsedFlagPercent = 90;

/// How often the dashboard recomputes ages.
const Duration healthRefresh = Duration(seconds: 10);

/// What the organiser's radio has heard from one pinned depot. Times are the
/// receive moments on the monotonic clock the ages are computed against.
class DepotHeard {
  const DepotHeard({
    this.announceMonoMs,
    this.epoch,
    this.oldestHeldS,
    this.zeroHop = false,
    this.pathKnown = false,
    this.replyMonoMs,
  });

  final int? announceMonoMs;
  final int? epoch;
  final int? oldestHeldS;
  final bool zeroHop;
  final bool pathKnown;
  final int? replyMonoMs;
}

/// A sender seen on the channel.
class SenderHeard {
  const SenderHeard({required this.prefix, required this.receivedUnixS});

  /// The 4-byte sender prefix.
  final Uint8List prefix;
  final int receivedUnixS;
}

/// What the member core can be asked. Null from [heard] means the depot is
/// not pinned in the core.
abstract class HealthSource {
  /// A radio is connected and joined to the channel.
  bool get hasRadio;

  /// When the radio started listening to the channel, on the monotonic
  /// clock. What the core has heard is held in RAM only, so silence counts
  /// from here.
  int? get listeningSinceMonoMs;

  DepotHeard? heard(Uint8List depot);

  /// Senders other than the organiser, newest message first per sender.
  List<SenderHeard> senders();

  /// The organiser's own messages by label, such as `Stored (2)`.
  Map<String, int> outbox();
}

enum HealthFlag { notHeard, epochChanged, storeFull, fault, pathsChanged }

/// What the last provisioning visit recorded, read tolerantly from the plan's
/// opaque visit map.
class VisitFacts {
  const VisitFacts({
    this.atUnixS,
    this.storeUsed,
    this.storeBytes,
    this.held,
    this.oldestHeldS,
    this.epoch,
    this.faults,
    this.firmware,
    this.announcements = const [],
    this.pathsDiffer = false,
  });

  factory VisitFacts.fromJson(Map<String, Object?>? visit) {
    if (visit == null) return const VisitFacts();
    final raw = visit['info'];
    final info = raw is Map ? Map<String, Object?>.from(raw) : const {};
    int? n(Object? v) => v is int ? v : null;
    Object? pick(String k) => info[k] ?? visit[k];
    final f = pick('faults');
    return VisitFacts(
      atUnixS: n(visit['at']),
      storeUsed: n(pick('storeUsed')),
      storeBytes: n(pick('storeBytes')),
      held: n(pick('held')),
      oldestHeldS: n(pick('oldestHeldS')),
      epoch: n(pick('epoch')),
      faults: f is int ? f : (f is List ? f.length : null),
      firmware: visit['firmware'] is String
          ? visit['firmware'] as String
          : null,
      announcements: [
        if (visit['announcements'] is List)
          for (final a in visit['announcements'] as List)
            ?Announcement.fromJson(a),
      ],
      pathsDiffer: visit['pathsMatch'] == false,
    );
  }

  final int? atUnixS;
  final int? storeUsed;
  final int? storeBytes;
  final int? held;
  final int? oldestHeldS;
  final int? epoch;
  final String? firmware;

  /// The depot's last announcements at the visit, newest first, at most 8.
  final List<Announcement> announcements;

  /// A fault count or bit set; non-zero is a fault.
  final int? faults;

  /// The depot's area paths digest differed from the plan's at the visit.
  final bool pathsDiffer;

  bool get hasFault => (faults ?? 0) != 0;

  /// More than [storeUsedFlagPercent] of the store is in use, exactly.
  bool get storeOver =>
      storeUsed != null &&
      (storeBytes ?? 0) > 0 &&
      storeUsed! * 100 > storeUsedFlagPercent * storeBytes!;

  /// Percent of the store in use, if both figures are known.
  int? get usedPercent => (storeUsed == null || (storeBytes ?? 0) <= 0)
      ? null
      : storeUsed! * 100 ~/ storeBytes!;
}

class DepotHealth {
  const DepotHealth({
    required this.label,
    required this.id,
    required this.onAir,
    required this.announceAge,
    required this.listeningFor,
    required this.replyAge,
    required this.visit,
    required this.visitAge,
    required this.flags,
  });

  final String label;
  final Uint8List id;

  /// Null when there is no radio: the on-air columns read "No radio".
  final DepotHeard? onAir;

  /// Time since the last announcement; null if never heard or no radio.
  final Duration? announceAge;

  /// How long the radio has been listening; null with no radio.
  final Duration? listeningFor;

  /// Time since the last status or list reply; null if none.
  final Duration? replyAge;
  final VisitFacts visit;
  final Duration? visitAge;
  final Set<HealthFlag> flags;
}

class MemberHealth {
  const MemberHealth({required this.prefixHex, required this.age});

  final String prefixHex;
  final Duration age;
}

class HealthReport {
  const HealthReport({
    required this.hasRadio,
    required this.depots,
    required this.members,
    required this.outbox,
  });

  final bool hasRadio;
  final List<DepotHealth> depots;
  final List<MemberHealth> members;
  final Map<String, int> outbox;
}

/// Flags for one depot. [silentFor] is the time since the last announcement,
/// or for a depot not heard at all the time the radio has listened; null when
/// unknown. The window includes both ends. With no wall clock the not-heard flag is
/// not raised, since the window cannot be known.
Set<HealthFlag> depotFlags({
  required bool hasRadio,
  required Duration? silentFor,
  required int? nowUnixS,
  required int validFrom,
  required int validUntil,
  required int? heardEpoch,
  required VisitFacts visit,
  required bool pathsDue,
}) {
  final flags = <HealthFlag>{};
  final inWindow =
      nowUnixS != null && nowUnixS >= validFrom && nowUnixS <= validUntil;
  if (hasRadio && inWindow && silentFor != null && silentFor >= notHeardAfter) {
    flags.add(HealthFlag.notHeard);
  }
  if (hasRadio &&
      heardEpoch != null &&
      visit.epoch != null &&
      heardEpoch != visit.epoch) {
    flags.add(HealthFlag.epochChanged);
  }
  if (visit.storeOver) flags.add(HealthFlag.storeFull);
  if (visit.hasFault) flags.add(HealthFlag.fault);
  if (pathsDue) flags.add(HealthFlag.pathsChanged);
  return flags;
}

/// Builds the report for [plan] at the given clock reading.
HealthReport buildHealth({
  required EventPlan plan,
  required HealthSource source,
  required int monoMs,
  required int? unixS,
}) {
  final inv = plan.parsed;
  final radio = source.hasRadio;
  final depots = <DepotHealth>[];
  for (final d in plan.depots) {
    if (d.state == DepotState.retired || d.id == null) continue;
    final heard = radio ? source.heard(d.id!) : null;
    final at = heard?.announceMonoMs;
    final age = at == null ? null : Duration(milliseconds: monoMs - at);
    final since = source.listeningSinceMonoMs;
    final listening = !radio || since == null
        ? null
        : Duration(milliseconds: monoMs - since);
    final rep = heard?.replyMonoMs;
    final visit = VisitFacts.fromJson(d.lastVisit);
    depots.add(
      DepotHealth(
        label: d.label,
        id: d.id!,
        onAir: heard,
        announceAge: age,
        listeningFor: listening,
        replyAge: rep == null ? null : Duration(milliseconds: monoMs - rep),
        visit: visit,
        visitAge: visit.atUnixS == null || unixS == null
            ? null
            : Duration(seconds: unixS - visit.atUnixS!),
        flags: depotFlags(
          hasRadio: radio,
          silentFor: age ?? listening,
          nowUnixS: unixS,
          validFrom: inv.validFrom,
          validUntil: inv.validUntil,
          heardEpoch: heard?.epoch,
          visit: visit,
          pathsDue: d.visitDue || visit.pathsDiffer,
        ),
      ),
    );
  }
  final members = <MemberHealth>[];
  if (radio && unixS != null) {
    for (final s in source.senders()) {
      members.add(
        MemberHealth(
          prefixHex: hexOf(s.prefix),
          age: Duration(seconds: unixS - s.receivedUnixS),
        ),
      );
    }
  }
  return HealthReport(
    hasRadio: radio,
    depots: depots,
    members: members,
    outbox: radio ? source.outbox() : const {},
  );
}
