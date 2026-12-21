// Meshkeep: the words the channel screens use.

import '../bridge/api/types.dart';

abstract final class MkText {
  static const String joinTitle = 'Join channel';
  static const String inviteLabel = 'Invite';
  static const String inviteHint = 'MESHKEEP:';
  static const String paste = 'Paste';
  static const String scan = 'Scan';
  static const String join = 'Join';
  static const String scanTitle = 'Scan invite';
  static const String notAnInvite = 'Not a Meshkeep invite.';
  static const String connectFirst = 'Connect a radio first.';
  static const String alreadyJoined = 'Leave the current channel first.';
  static const String connectToLeave = 'Connect the radio to leave.';
  static const String leaveFailed =
      'Could not clear the radio slot. Try again.';
  static const String joinFailed = 'Could not join. Try again.';
  static const String notRunning = 'Channel not running yet.';
  static const String notSent = 'Not sent.';
  static const String outsideWindow = 'Outside the event window.';
  static const String startFailed =
      'Channel did not start. Reconnect to retry.';
  static const String needsNewerApp =
      'Saved by a newer Meshkeep. Update the app.';
  static const String entryJoin = 'Join a Meshkeep channel';
  static const String entryJoinDesc = 'Paste or scan an invite.';
  static const String send = 'Send';
  static const String messageHint = 'Message';
  static const String tooLong = 'Over 101 bytes. Shorten the text.';
  static const String outboxFull = 'Too many unsent messages. Wait, then send.';
  static const String streamSpent =
      'No more messages this session. Restart the app.';
  static const String catchUp = 'Catch up';
  static const String exportLog = 'Export log';
  static const String leave = 'Leave channel';
  static const String leaveConfirm = 'Leave this channel?';
  static const String cancel = 'Cancel';
  static const String tryAgain = 'Try again';
  static const String discard = 'Discard';
  static const String discardConfirm = 'Discard this message?';
  static const String load = 'Load';
  static const String earlierOnDepot = 'Earlier messages on the depot';
  static const String missing = 'Message missing';
  static const String missingMany = 'Messages may be missing';
  static const String expired = 'Expired';
  static const String conflict = 'Conflicting messages';
  static const String unreadable = 'Unreadable message';
  static const String you = 'You';
  static const String empty = 'No messages yet.';
  static const String storageFault = 'Cannot save to the phone. Free space.';
  static const String noDepotInInvite =
      'No depot in this invite. Ask the organiser for the updated invite.';
  static const String radioMissingChannel =
      'This radio does not have this channel.';
  static const String sendInvite = 'Send';
  static const String sendAgain = 'Send again';

  static String checkedAt(String hhmm) => 'Checked with depot at $hhmm';
  static String notConfirmedByRadio(String radio) =>
      'Not confirmed by radio $radio';
  static String heldOnRadio(String radio) => 'Held on radio $radio';
  static String radioError(String reason) => 'Radio error: $reason';
  static String radioRefused(String reason) => 'Radio refused: $reason';
  static const String radioNoReply = 'No reply from the radio.';
  static String sendAgainWarning(String radio) =>
      'Radio $radio may also send this message if it comes back. '
      'Send it again on this radio?';
  static String valid(String window) => 'Valid $window';
  static String depotNotStoring(String depot) => 'Depot $depot is not storing.';

  /// The label for a message state. Null for a discarded message.
  static String? state(OutboxState s) {
    if (s.expired) return expired;
    switch (s.kind) {
      case OutboxStateKind.queued:
        return 'Queued';
      case OutboxStateKind.sent:
      case OutboxStateKind.checking:
        return 'Sent';
      case OutboxStateKind.waiting:
        return 'Waiting for a depot';
      case OutboxStateKind.held:
        return 'No depot in reach';
      case OutboxStateKind.stored:
        return 'Stored (${s.storedDepots})';
      case OutboxStateKind.retired:
        // The outbox drops its backup and no longer tracks a depot count.
        return 'Stored';
      case OutboxStateKind.discarded:
        return null;
    }
  }
}
