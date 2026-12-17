// Meshkeep: the words depot visits use. One line each.

import '../../provision/announcements.dart';
import '../../provision/messages.dart';
import '../health/health_text.dart';

abstract final class VisitText {
  static const String title = 'Last visit';
  static const String firmware = 'Firmware';
  static const String faults = 'Faults';
  static const String none = 'None';
  static const String store = 'Store';
  static const String held = 'Held';
  static const String oldest = 'Oldest held';
  static const String epoch = 'Epoch';
  static const String espnow = 'ESP-NOW';
  static const String off = 'Off';
  static const String announcements = 'Announcements';
  static const String noAnnouncements = 'None kept';
  static const String removed = 'Removed after the event';
  static const String pathsDiffer = ProvText.pathsDiffer;
  static const String visit = 'Visit';
  static const String needsVisit = 'Needs a visit';
  static const String pathsTitle = 'Area paths';
  static const String pickRepeaters = 'Pick from radio';
  static const String pickTitle = 'Build an area path';
  static const String pickHelp =
      'Tap repeaters in order from the depot. The last one transmits to its area.';
  static const String add = 'Add path';
  static const String hexHint = 'Hex, one per line';
  static const String pathsHelp =
      'Where the depot sends its announcements: pick the repeater nearest each part of the course.';
  static const String done = 'Done';

  static String pathsCount(int n, int max) => '$n of $max area paths';

  static String on(int channel) => 'On, channel $channel';

  static String storeUsed(int used, int total) => total > 0
      ? '$used of $total bytes (${used * 100 ~/ total} %)'
      : '$used bytes';

  static String span(int seconds) => HealthText.span(seconds);

  static String announcement(Announcement a) {
    final where = a.where == 0
        ? 'zero-hop'
        : a.where == 0xFF
        ? 'reversed arrival path'
        : 'area path ${a.where}';
    final what = a.kind == 1 ? 'new prefixes (${a.prefixes})' : 'idle';
    return '${span(a.timeS)} up: $what, $where';
  }
}
