// Meshkeep: the words the invite creation screens use. One line each.

abstract final class InviteText {
  static const String entry = 'Create an event invite';
  static const String entryDesc = 'Invite members to a Meshkeep channel.';
  static const String createTitle = 'New invite';
  static const String reissueTitle = 'Reissue invite';
  static const String shareTitle = 'Invite';
  static const String eventName = 'Event name';
  static const String validFrom = 'Valid from (UTC)';
  static const String validUntil = 'Valid until (UTC)';
  static const String windowHint = 'yyyy-MM-dd HH:mm';
  static const String depotId = 'Depot ID';
  static const String depotHint = '8 hex characters';
  static const String depotsLabel = 'Depots';
  static const String addDepot = 'Add';
  static const String removeDepot = 'Remove depot';
  static const String region = 'Region';
  static const String regenerate = 'Generate a new region';
  static const String espnow = 'Depot ESP-NOW channel';
  static const String espnowDefault = 'Default (1)';
  static const String newSecret = 'New secret';
  static const String newSecretDesc =
      'Closes the old channel. Everyone needs the new invite.';
  static const String create = 'Create invite';
  static const String reissue = 'Reissue invite';
  static const String reissueExisting = 'Reissue an existing invite';
  static const String pasteTitle = 'Existing invite';
  static const String continueLabel = 'Continue';
  static const String share = 'Share';
  static const String showText = 'Show text';
  static const String hideText = 'Hide text';
  static const String passwordWarning =
      'This invite is a password. Anyone who holds it can join.';
  static const String qrLabel = 'Invite QR code';

  static const String needName = 'Enter an event name.';
  static const String nameTooLong = 'Name is over 32 bytes. Shorten it.';
  static const String badDate = 'Use yyyy-MM-dd HH:mm.';
  static const String endBeforeStart = 'The end must be after the start.';
  static const String alreadyEnded = 'The window has already ended.';
  static const String badDepot = 'Enter 8 hex characters.';
  static const String dupDepot = 'Depot already listed.';
  static const String tooManyDepots = 'At most 8 depots.';
  static const String badRegion =
      'Use # then 1 to 29 of a-z, 0-9 and -, or leave empty.';
  static const String badEspnow = 'Channel must be 1 to 13.';
  static const String versionMax = 'No higher version is possible.';

  static String version(int v) => 'Version $v';
  static String window(String w) => 'Valid $w';
}
