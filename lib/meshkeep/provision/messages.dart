// Meshkeep: the words provisioning uses. One line each.

import 'client.dart';
import 'frames.dart';

abstract final class ProvText {
  static const String title = 'Provision depot';
  static const String entry = 'Provision a depot';
  static const String entryDesc = 'Add or remove an event channel on a depot.';
  static const String usb = 'USB';
  static const String bluetooth = 'Connected radio (Bluetooth)';
  static const String wifi = 'Depot WiFi';
  static const String wifiHint = "Join the depot's Meshkeep-XXXX network first.";
  static const String unreachable = 'Could not reach the depot.';
  static const String depotBusy =
      'Depot busy. Close its page in other browsers and try again.';
  static const String port = 'Port';
  static const String refresh = 'Refresh ports';
  static const String noPorts = 'No USB device found.';
  static const String connect = 'Connect';
  static const String connectRadioFirst =
      'Connect the depot in the app over Bluetooth first.';
  static const String notBle =
      'The connected radio is on USB or TCP. Use the USB option.';
  static const String iosNoUsb =
      'iOS has no USB. A depot built on the repeater has no Bluetooth: use Android or a computer.';
  static const String webNo = 'Web Serial needs Chrome or Edge.';
  static const String claimTitle = 'New depot: set a password';
  static const String unlockTitle = 'Depot is locked';
  static const String password = 'Password';
  static const String passwordRule = 'Password: 8 to 63 characters.';
  static const String passwordsDiffer = 'Passwords differ.';
  static const String confirmPassword = 'Repeat password';
  static const String showPassword = 'Show';
  static const String claim = 'Set password';
  static const String unlock = 'Unlock';
  static const String invite = 'Event invite';
  static const String paste = 'Paste';
  static const String scan = 'Scan';
  static const String notInvite = 'Not a Meshkeep invite.';
  static const String areaPaths = 'Area paths (hex, one per line)';
  static const String badPath = 'Area path is not valid hex path_len and path.';
  static const String tooManyPaths = 'At most 8 area paths.';
  static const String add = 'Add or update channel';
  static const String channels = 'Channels on this depot';
  static const String noChannels = 'None.';
  static const String remove = 'Remove';
  static const String removeConfirm = 'Remove this channel from the depot?';
  static const String cancel = 'Cancel';
  static const String espnow = 'ESP-NOW';
  static const String espnowChannel = 'ESP-NOW channel';
  static const String apply = 'Apply';
  static const String reissued = 'Reissued invite';
  static const String reset = 'Reset depot';
  static const String resetConfirm =
      'Removes every channel, the password and all held messages.';
  static const String resetOk = 'Depot reset. Reconnect to claim it again.';
  static const String resetWaiting = 'Depot restarting. Waiting for it.';
  static const String resetUnconfirmed =
      'Depot did not come back blank. Reconnect and check it.';
  static const String resetStillStopped =
      'Depot reset, but it still does not start. Check its storage.';
  static const String stopped =
      'Depot not running: its storage or software failed to start. A reset may recover it.';
  static const String done = 'Done';
  static const String doneNote = 'Provisioning ended.';
  static const String added = 'Channel on the depot.';
  static const String removed = 'Channel removed.';
  static const String visitRead = 'Depot read.';
  static const String readDepot = 'Read depot';
  static const String removeAfter = 'Remove after the event';
  static const String removeAfterConfirm =
      'Removes this event and its held messages from the depot.';
  static const String pathsDiffer = 'Area paths differ from the plan.';
  static const String planNotSaved = 'Could not save the visit to the plan.';
  static const String settingsSaved = 'Settings saved.';

  static String slotLine(String id, int held, int paths) =>
      '$id  $held held  $paths paths';

  static String space(int channels, int max) => '$channels of $max channels';

  /// The line for a failure. [denied] is the wrong passwords in a row.
  static String failure(ProvisionException e, {int denied = 0}) {
    switch (e.failure) {
      case ProvisionFailure.noAnswer:
        return 'No answer from the depot.';
      case ProvisionFailure.notDepot:
        return 'Not a Meshkeep depot.';
      case ProvisionFailure.stoppedDepot:
        return stopped;
      case ProvisionFailure.badReply:
        return 'The depot did not confirm. Try again.';
      case ProvisionFailure.status:
        break;
    }
    switch (e.status) {
      case statusNotAllowed:
        return 'Not allowed on this link. Use USB or a paired Bluetooth link.';
      case statusLocked:
        return 'Depot is locked. Unlock it first.';
      case statusDenied:
        return denied >= 3
            ? 'Wrong password. Try again in a minute.'
            : 'Wrong password.';
      case statusErrFull:
        return 'Depot is full. Remove a channel first.';
      case statusErrInput:
        return 'The depot refused the channel.';
      case statusBadFrame:
        return 'The depot refused the request.';
      case statusNoSession:
        return 'Session lost. Reconnect.';
      case statusUnknownOp:
        return 'Not a Meshkeep depot.';
    }
    return 'Depot error: ${statusName(e.status ?? -1)}.';
  }
}
