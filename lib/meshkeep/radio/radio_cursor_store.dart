// Meshkeep: the durable per-radio journal cursor and the channel history it
// is committed with (meshkeep-spec#330, companion protocol, "In the app" and
// "Channels on the radio"). The cursor is the journal ID and the next
// sequence to expect, kept per radio public key; effects and cursor are
// stored in one durable step so a crash leaves both or neither.

import 'dart:async';

import '../bridge/api/store.dart';

/// One radio's stored cursor and cached channel list.
class RadioCursor {
  const RadioCursor({
    required this.journalId,
    required this.nextSequence,
    this.listKnown = false,
    this.channels = const {},
  });

  final int journalId;
  final int nextSequence;
  final bool listKnown;
  final Map<int, String> channels;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RadioCursor &&
          journalId == other.journalId &&
          nextSequence == other.nextSequence &&
          listKnown == other.listKnown &&
          _sameChannels(channels, other.channels);

  @override
  int get hashCode => Object.hash(
    journalId,
    nextSequence,
    listKnown,
    Object.hashAllUnordered(
      channels.entries.map((e) => Object.hash(e.key, e.value)),
    ),
  );

  static bool _sameChannels(Map<int, String> a, Map<int, String> b) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }
}

/// The cursor and the channel history committed up to it, read together.
class RadioHistorySnapshot {
  const RadioHistorySnapshot({required this.cursor, required this.history});

  final RadioCursor? cursor;
  final List<HistoryEntry> history;
}

/// Where a radio's cursor and the channel history effects it commits with
/// live. Each write completes only once durable.
abstract class RadioCursorStore {
  /// The stored cursor for [radioKey], or null when there is none.
  Future<RadioCursor?> loadCursor(String radioKey);

  /// Stores [cursor] for [radioKey] and appends [effects] to [channel]'s
  /// history in the same durable step.
  Future<void> commit({
    required String radioKey,
    required RadioCursor cursor,
    int? channel,
    List<HistoryEntry> effects = const [],
  });

  /// The history effects stored for [channel] on [radioKey], oldest first.
  Future<List<HistoryEntry>> loadHistory({
    required String radioKey,
    required int channel,
  });

  /// The cursor and [channel]'s history from one atomic snapshot.
  Future<RadioHistorySnapshot> loadSnapshot({
    required String radioKey,
    required int channel,
  });

  /// Removes [channel]'s stored history for [radioKey], keeping the cursor
  /// and other channels' history.
  Future<void> pruneHistory({required String radioKey, required int channel});
}

/// In-memory [RadioCursorStore]: the fallback when no durable home is wired,
/// and the shape the tests fake.
class MemoryRadioCursorStore implements RadioCursorStore {
  final Map<String, RadioCursor> _cursors = {};
  final Map<String, Map<int, List<HistoryEntry>>> _history = {};

  @override
  Future<RadioCursor?> loadCursor(String radioKey) async => _cursors[radioKey];

  @override
  Future<void> commit({
    required String radioKey,
    required RadioCursor cursor,
    int? channel,
    List<HistoryEntry> effects = const [],
  }) async {
    if (channel != null && effects.isNotEmpty) {
      _history
          .putIfAbsent(radioKey, () => {})
          .putIfAbsent(channel, () => [])
          .addAll(effects);
    }
    _cursors[radioKey] = cursor;
  }

  @override
  Future<List<HistoryEntry>> loadHistory({
    required String radioKey,
    required int channel,
  }) async => List.of(_history[radioKey]?[channel] ?? const []);

  @override
  Future<RadioHistorySnapshot> loadSnapshot({
    required String radioKey,
    required int channel,
  }) async => RadioHistorySnapshot(
    cursor: _cursors[radioKey],
    history: List.of(_history[radioKey]?[channel] ?? const []),
  );

  @override
  Future<void> pruneHistory({
    required String radioKey,
    required int channel,
  }) async {
    _history[radioKey]?.remove(channel);
  }
}

/// The native store: one `ChannelStore` directory per radio public key,
/// with the cursor and history effects committed as one log entry.
class BridgeRadioCursorStore implements RadioCursorStore {
  BridgeRadioCursorStore(this._basePath);

  final String _basePath;
  final Map<String, Future<ChannelStore>> _stores = {};

  Future<ChannelStore> _store(String radioKey) => _stores.putIfAbsent(
    radioKey,
    () => ChannelStore.open(path: '$_basePath/$radioKey'),
  );

  static RadioCursor _cursor(RadioCursorRecord rec) => RadioCursor(
    journalId: rec.journalId,
    nextSequence: rec.nextSequence,
    listKnown: rec.listKnown,
    channels: {for (final c in rec.channels) c.hash: c.name},
  );

  @override
  Future<RadioCursor?> loadCursor(String radioKey) async {
    final rec = await (await _store(radioKey)).loadRadioCursor();
    return rec == null ? null : _cursor(rec);
  }

  @override
  Future<void> commit({
    required String radioKey,
    required RadioCursor cursor,
    int? channel,
    List<HistoryEntry> effects = const [],
  }) async {
    final store = await _store(radioKey);
    await store.commitRadio(
      cursor: RadioCursorRecord(
        journalId: cursor.journalId,
        nextSequence: cursor.nextSequence,
        listKnown: cursor.listKnown,
        channels: [
          for (final e in cursor.channels.entries)
            RadioChannelRecord(hash: e.key, name: e.value),
        ],
      ),
      channel: channel,
      effects: effects,
    );
  }

  @override
  Future<List<HistoryEntry>> loadHistory({
    required String radioKey,
    required int channel,
  }) async => (await _store(radioKey)).loadRadioHistory(channel: channel);

  @override
  Future<RadioHistorySnapshot> loadSnapshot({
    required String radioKey,
    required int channel,
  }) async {
    final snap = await (await _store(
      radioKey,
    )).loadRadioSnapshot(channel: channel);
    return RadioHistorySnapshot(
      cursor: snap.cursor == null ? null : _cursor(snap.cursor!),
      history: snap.history,
    );
  }

  @override
  Future<void> pruneHistory({
    required String radioKey,
    required int channel,
  }) async {
    await (await _store(radioKey)).pruneRadioChannel(channel: channel);
  }
}
