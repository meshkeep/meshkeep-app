// Meshkeep: the words the health dashboard uses. One line each.

import 'health_model.dart';

abstract final class HealthText {
  static const String tab = 'Health';
  static const String plan = 'Plan';
  static const String noRadio = 'No radio';
  static const String noRadioNote =
      'No radio joined to this channel. On-air facts need one.';
  static const String joinAction = 'Join this channel';
  static const String joinConfirmTitle = 'Join this channel?';
  static const String joinConfirmBody =
      'Leaves the current channel and joins this one.';
  static const String join = 'Join';
  static const String cancel = 'Cancel';
  static const String onAirTitle = 'On air, through this radio';
  static const String visitTitle = 'Last visit';
  static const String membersTitle = 'Senders heard';
  static const String outboxTitle = 'Your messages';
  static const String flagsTitle = 'Flags';
  static const String noDepots = 'No provisioned depots.';
  static const String noMembers = 'No messages heard yet.';
  static const String noMessages = 'No messages sent.';
  static const String noFlags = 'None.';
  static const String never = 'Not heard';
  static const String direct = 'Direct';
  static const String lastReply = 'Last reply';
  static const String yes = 'Yes';
  static const String no = 'No';
  static const String neverVisited = 'Not visited';
  static const String unknown = '-';
  static const String depot = 'Depot';
  static const String announced = 'Announced';
  static const String epoch = 'Epoch';
  static const String oldest = 'Oldest held';
  static const String path = 'Path';
  static const String visited = 'Visited';
  static const String storeUsed = 'Store used';
  static const String held = 'Held';
  static const String faults = 'Faults';
  static const String firmware = 'Firmware';
  static const String announcements = 'Last announcements';
  static const String sender = 'Sender';
  static const String lastMessage = 'Last message';
  static const String pathKnown = 'Known';
  static const String pathUnknown = 'Unknown';

  /// "5 min ago". Ages under a minute read in seconds.
  static String ago(Duration d) {
    final s = d.inSeconds < 0 ? 0 : d.inSeconds;
    if (s < 60) return '$s s ago';
    final m = s ~/ 60;
    if (m < 60) return '$m min ago';
    final h = m ~/ 60;
    final rem = m % 60;
    return rem == 0 ? '$h h ago' : '$h h $rem min ago';
  }

  /// A span in seconds, such as the oldest held age.
  static String span(int seconds) {
    if (seconds < 60) return '$seconds s';
    final m = seconds ~/ 60;
    if (m < 60) return '$m min';
    final h = m ~/ 60;
    return m % 60 == 0 ? '$h h' : '$h h ${m % 60} min';
  }

  /// A depot not heard since the radio started listening [d] ago.
  static String neverSince(Duration d) =>
      'Not heard since listening began (${span(d.inSeconds < 0 ? 0 : d.inSeconds)})';

  static String used(int used, int total) =>
      '$used of $total bytes (${used * 100 ~/ total} %)';

  static String flag(HealthFlag f) {
    switch (f) {
      case HealthFlag.notHeard:
        return 'Not heard for ${notHeardAfter.inMinutes} min';
      case HealthFlag.epochChanged:
        return 'Store epoch differs from the last visit';
      case HealthFlag.storeFull:
        return 'Store over $storeUsedFlagPercent % used';
      case HealthFlag.fault:
        return 'Fault set';
      case HealthFlag.pathsChanged:
        return 'Area paths changed since the last visit';
    }
  }
}
