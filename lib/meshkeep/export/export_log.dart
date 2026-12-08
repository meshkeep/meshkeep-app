// Meshkeep: the results log. One row per message state change and per
// received message, plus companion connects and disconnects. Never message
// text or keys.

import '../bridge/api/types.dart';

const List<String> exportColumns = [
  'wall_time_utc',
  'mono_ms',
  'message_id',
  'event',
  'state',
  'depot_count',
  'how_received',
  'snr_db',
  'rssi_dbm',
];

/// Rows are kept as finished CSV lines, so they can be stored as they are
/// written.
class ExportLog {
  ExportLog([Iterable<String> lines = const []]) : lines = [...lines];

  final List<String> lines;

  /// Adds a row and returns its line.
  String add({
    required int? unixS,
    required int monoMs,
    required String event,
    MessageId? message,
    String? messageId,
    String? state,
    int? depotCount,
    String? howReceived,
    double? snr,
    int? rssi,
  }) {
    final line = [
      unixS == null ? '' : isoUtc(unixS),
      '$monoMs',
      messageId ?? (message == null ? '' : messageIdText(message)),
      event,
      state ?? '',
      depotCount == null ? '' : '$depotCount',
      howReceived ?? '',
      snr == null ? '' : snr.toStringAsFixed(2),
      rssi == null ? '' : '$rssi',
    ].join(',');
    lines.add(line);
    return line;
  }

  /// The file: a header line naming the core version, the column names,
  /// then the rows.
  String render({required String coreVersion}) =>
      '# $coreVersion\n${exportColumns.join(',')}\n${lines.join('\n')}'
      '${lines.isEmpty ? '' : '\n'}';
}

String hexOf(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

/// Sender key prefix hex, epoch, sequence.
String messageIdText(MessageId m) =>
    '${hexOf(m.senderPrefix)}-${m.senderEpoch}-${m.sequence}';

/// Stream and sequence of a gap, in the same form as [messageIdText].
String streamSequenceText(StreamKey s, int sequence) =>
    '${hexOf(s.senderPrefix)}-${s.senderEpoch}-$sequence';

/// "2026-12-12T08:00:00Z".
String isoUtc(int unixS) {
  final d = DateTime.fromMillisecondsSinceEpoch(unixS * 1000, isUtc: true);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year.toString().padLeft(4, '0')}-${two(d.month)}-${two(d.day)}'
      'T${two(d.hour)}:${two(d.minute)}:${two(d.second)}Z';
}

/// `meshkeep-log-<device>-<date>.csv`; the device name cut to letters,
/// digits, hyphen and underscore.
String exportFileName(String device, int unixS) {
  final clean = device.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
  final date = isoUtc(unixS).substring(0, 10);
  return 'meshkeep-log-${clean.isEmpty ? 'radio' : clean}-$date.csv';
}

