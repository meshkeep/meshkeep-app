// Meshkeep: where event plans are kept. The interface is all the console
// needs, so the web build's sealed store (#219) and the plan files (#214)
// plug in behind it. The native store is one JSON file per plan under the
// app's support directory, as the channel's own records are.

import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'plan.dart';

abstract class EventStore {
  /// Every readable plan. Files that do not parse are skipped.
  Future<List<EventPlan>> list();
  Future<EventPlan?> get(String planId);
  Future<void> put(EventPlan plan);
  Future<void> delete(String planId);
}

final RegExp _idPattern = RegExp(r'^[0-9a-f]{16}$');

/// Files `meshkeep/plans/<id>.json` under the app support directory.
class FileEventStore implements EventStore {
  FileEventStore([Future<Directory> Function()? base])
    : _base = base ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _base;

  Future<Directory> _dir() async {
    final d = Directory('${(await _base()).path}/meshkeep/plans');
    await d.create(recursive: true);
    return d;
  }

  Future<File> _file(String id) async {
    if (!_idPattern.hasMatch(id)) throw ArgumentError('bad plan id');
    return File('${(await _dir()).path}/$id.json');
  }

  EventPlan? _read(String text) {
    try {
      final j = jsonDecode(text);
      if (j is! Map) return null;
      return EventPlan.fromJson(Map<String, Object?>.from(j));
    } on FormatException {
      return null;
    } on PlanFormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  @override
  Future<List<EventPlan>> list() async {
    final out = <EventPlan>[];
    await for (final e in (await _dir()).list()) {
      if (e is! File || !e.path.endsWith('.json')) continue;
      final p = _read(await e.readAsString());
      if (p != null) out.add(p);
    }
    return out;
  }

  @override
  Future<EventPlan?> get(String planId) async {
    final f = await _file(planId);
    if (!await f.exists()) return null;
    return _read(await f.readAsString());
  }

  @override
  Future<void> put(EventPlan plan) async {
    final f = await _file(plan.planId);
    // Write beside, then rename: a crash leaves the old plan whole.
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(plan.toJson()), flush: true);
    await tmp.rename(f.path);
  }

  @override
  Future<void> delete(String planId) async {
    final f = await _file(planId);
    if (await f.exists()) await f.delete();
  }
}

/// Plans held in memory: tests, and the web build until its sealed store
/// (#219) exists. The text is round-tripped so it behaves like the files.
class MemEventStore implements EventStore {
  final Map<String, String> _plans = {};

  @override
  Future<List<EventPlan>> list() async => [
    for (final t in _plans.values)
      EventPlan.fromJson(Map<String, Object?>.from(jsonDecode(t) as Map)),
  ];

  @override
  Future<EventPlan?> get(String planId) async {
    final t = _plans[planId];
    return t == null
        ? null
        : EventPlan.fromJson(Map<String, Object?>.from(jsonDecode(t) as Map));
  }

  @override
  Future<void> put(EventPlan plan) async {
    _plans[plan.planId] = jsonEncode(plan.toJson());
  }

  @override
  Future<void> delete(String planId) async {
    _plans.remove(planId);
  }
}
