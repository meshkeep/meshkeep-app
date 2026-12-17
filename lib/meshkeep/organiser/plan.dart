// Meshkeep: the organiser's event plan (meshkeep-spec docs/web-console.md,
// Events). One plan is one event: the current invite and its depots. It is
// kept as JSON with `"format": 1` at the top; fields this version does not
// know are kept when a plan is read and written back, so a plan file from a
// later version loses nothing here (the plan files of #214 reuse this JSON).

import 'dart:typed_data';

import '../bridge/api/invite.dart';
import '../provision/frames.dart' show hex, parseAreaPath, unhex, maxAreaPaths;

const int planFormat = 1;
const int maxLabelChars = 32;

enum DepotState { planned, provisioned, retired }

/// A plan that cannot be read.
class PlanFormatException implements Exception {
  const PlanFormatException(this.message);

  final String message;

  @override
  String toString() => message;
}

const Object _keep = Object();

Map<String, Object?> _extraOf(Map<String, Object?> json, Set<String> known) => {
  for (final e in json.entries)
    if (!known.contains(e.key)) e.key: e.value,
};

/// One depot of the plan. [id] is null until the depot is provisioned.
class PlannedDepot {
  PlannedDepot({
    this.id,
    required this.label,
    this.areaPaths = const [],
    this.state = DepotState.planned,
    this.notes = '',
    this.lastVisit,
    this.visitDue = false,
    this.extra = const {},
  });

  factory PlannedDepot.fromJson(Map<String, Object?> j) {
    final idHex = j['id'];
    Uint8List? id;
    if (idHex != null) {
      id = unhex(idHex as String);
      if (id == null || id.length != 4) {
        throw const PlanFormatException('Bad depot ID in plan.');
      }
    }
    final paths = <Uint8List>[];
    for (final p in (j['areaPaths'] as List<Object?>? ?? const [])) {
      final b = parseAreaPath(p as String);
      if (b == null) throw const PlanFormatException('Bad area path in plan.');
      paths.add(b);
    }
    final state = DepotState.values.where((s) => s.name == j['state']);
    if (state.isEmpty) throw const PlanFormatException('Bad depot state.');
    final visit = j['lastVisit'];
    return PlannedDepot(
      id: id,
      label: j['label'] as String? ?? '',
      areaPaths: paths,
      state: state.first,
      notes: j['notes'] as String? ?? '',
      lastVisit: visit == null
          ? null
          : Map<String, Object?>.from(visit as Map<Object?, Object?>),
      visitDue: j['visitDue'] as bool? ?? false,
      extra: _extraOf(j, _depotKeys),
    );
  }

  static const Set<String> _depotKeys = {
    'id',
    'label',
    'areaPaths',
    'state',
    'notes',
    'lastVisit',
    'visitDue',
  };

  final Uint8List? id;

  /// Up to 32 characters, such as "Church tower".
  final String label;

  /// Each `path_len || path`, at most 8.
  final List<Uint8List> areaPaths;
  final DepotState state;
  final String notes;

  /// What the last provisioning visit returned. Opaque here: #215 defines it.
  final Map<String, Object?>? lastVisit;

  /// Area paths changed since the last visit.
  final bool visitDue;

  /// Unknown fields, kept on a round trip.
  final Map<String, Object?> extra;

  String get idHex => id == null ? '' : hex(id!);

  PlannedDepot copyWith({
    Object? id = _keep,
    String? label,
    List<Uint8List>? areaPaths,
    DepotState? state,
    String? notes,
    Object? lastVisit = _keep,
    bool? visitDue,
  }) => PlannedDepot(
    id: identical(id, _keep) ? this.id : id as Uint8List?,
    label: label ?? this.label,
    areaPaths: areaPaths ?? this.areaPaths,
    state: state ?? this.state,
    notes: notes ?? this.notes,
    lastVisit: identical(lastVisit, _keep)
        ? this.lastVisit
        : lastVisit as Map<String, Object?>?,
    visitDue: visitDue ?? this.visitDue,
    extra: extra,
  );

  Map<String, Object?> toJson() => {
    ...extra,
    if (id != null) 'id': hex(id!),
    'label': label,
    'areaPaths': [for (final p in areaPaths) hex(p)],
    'state': state.name,
    'notes': notes,
    if (lastVisit != null) 'lastVisit': lastVisit,
    if (visitDue) 'visitDue': true,
  };
}

/// An event: the current invite and its depots.
class EventPlan {
  EventPlan({
    required this.planId,
    required this.invite,
    this.depots = const [],
    this.retired = const [],
    this.replaced = false,
    this.replacedBy,
    required this.createdAt,
    required this.updatedAt,
    this.extra = const {},
  });

  factory EventPlan.fromJson(Map<String, Object?> j) {
    if (j['format'] != planFormat) {
      throw const PlanFormatException('Unknown plan format.');
    }
    final id = j['id'];
    final invite = j['invite'];
    if (id is! String || invite is! String) {
      throw const PlanFormatException('Plan is missing its ID or invite.');
    }
    final retired = <Uint8List>[];
    for (final r in (j['retired'] as List<Object?>? ?? const [])) {
      final b = unhex(r as String);
      if (b == null || b.length != 4) {
        throw const PlanFormatException('Bad retired depot ID.');
      }
      retired.add(b);
    }
    return EventPlan(
      planId: id,
      invite: invite,
      depots: [
        for (final d in (j['depots'] as List<Object?>? ?? const []))
          PlannedDepot.fromJson(Map<String, Object?>.from(d as Map)),
      ],
      retired: retired,
      replaced: j['replaced'] as bool? ?? false,
      replacedBy: j['replacedBy'] as String?,
      createdAt: j['createdAt'] as int? ?? 0,
      updatedAt: j['updatedAt'] as int? ?? 0,
      extra: _extraOf(j, _planKeys),
    );
  }

  static const Set<String> _planKeys = {
    'format',
    'id',
    'invite',
    'depots',
    'retired',
    'replaced',
    'replacedBy',
    'createdAt',
    'updatedAt',
  };

  /// Names the plan in the store. Not derived from the secret.
  final String planId;

  /// The current `MESHKEEP:` string.
  final String invite;
  final List<PlannedDepot> depots;

  /// Depot IDs dropped from the invite, kept so a visit can remove the
  /// channel from them.
  final List<Uint8List> retired;

  /// Set when the event was replaced under a new secret: read-only.
  final bool replaced;

  /// The plan that replaced this one.
  final String? replacedBy;
  final int createdAt;
  final int updatedAt;
  final Map<String, Object?> extra;

  Invite get parsed => parseInvite(text: invite);
  String get eventName => parsed.eventName;

  EventPlan copyWith({
    String? invite,
    List<PlannedDepot>? depots,
    List<Uint8List>? retired,
    bool? replaced,
    String? replacedBy,
    int? updatedAt,
  }) => EventPlan(
    planId: planId,
    invite: invite ?? this.invite,
    depots: depots ?? this.depots,
    retired: retired ?? this.retired,
    replaced: replaced ?? this.replaced,
    replacedBy: replacedBy ?? this.replacedBy,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    extra: extra,
  );

  Map<String, Object?> toJson() => {
    'format': planFormat,
    ...extra,
    'id': planId,
    'invite': invite,
    'depots': [for (final d in depots) d.toJson()],
    'retired': [for (final r in retired) hex(r)],
    'replaced': replaced,
    if (replacedBy != null) 'replacedBy': replacedBy,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
  };
}

/// A label is 1 to 32 characters.
bool labelFits(String label) {
  final n = label.trim().runes.length;
  return n >= 1 && n <= maxLabelChars;
}

/// Whether [paths] is within the per-depot limit.
bool pathsFit(List<Uint8List> paths) => paths.length <= maxAreaPaths;
