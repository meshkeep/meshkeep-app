// Meshkeep: an invite as pasted or scanned, parsed through the core.

import '../bridge/api/error.dart';
import '../bridge/api/invite.dart';

class InvitePreview {
  const InvitePreview(this.invite, this.text);

  final Invite invite;

  /// The invite as the user gave it, trimmed.
  final String text;

  String get eventName => invite.eventName;

  /// "2026-12-12 08:00 to 2026-12-12 18:00 UTC".
  String get window =>
      '${formatUtc(invite.validFrom)} to ${formatUtc(invite.validUntil)} UTC';
}

/// Parses [text] through the core. Null when it is not a valid invite.
InvitePreview? previewInvite(String text) {
  final t = text.trim();
  if (t.isEmpty) return null;
  try {
    return InvitePreview(parseInvite(text: t), t);
  } on MkError {
    return null;
  }
}

/// "yyyy-MM-dd HH:mm" in UTC.
String formatUtc(int unixS) {
  final d = DateTime.fromMillisecondsSinceEpoch(unixS * 1000, isUtc: true);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year.toString().padLeft(4, '0')}-${two(d.month)}-${two(d.day)} '
      '${two(d.hour)}:${two(d.minute)}';
}
