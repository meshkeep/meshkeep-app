// Meshkeep: the words the invite creation screens use. One line each.

abstract final class InviteText {
  static const String createTitle = 'New invite';
  static const String reissueTitle = 'Update invite';
  static const String reissueIntro =
      'Change the dates, remove depots or start a new secret. Provisioning a depot updates the invite by itself.';
  static const String updatedInviteTitle = 'Updated invite';
  static const String updatedInviteHelp =
      'Paste or scan the invite from the depot page. It adds that depot.';
  static const String onlyAddedDepot =
      'Only a newer invite that adds a depot can be used here.';
  static const String shareTitle = 'Invite';
  static const String eventName = 'Event name';
  static const String validFrom = 'Starts';
  static const String validUntil = 'Ends';
  static const String depotsLabel = 'Depots';
  static const String removeDepot = 'Remove depot';
  static const String advanced = 'Advanced';
  static const String region = 'Region';
  static const String regionHelp =
      'Leave blank unless your repeaters use regions.';
  static const String regenerate = 'Suggest a region';
  static const String espnow = 'Depot ESP-NOW channel';
  static const String espnowHelp = 'The Wi-Fi channel firmware depots sync on.';
  static const String espnowDefault = 'Default (1)';
  static const String newSecret = 'New secret';
  static const String newSecretDesc =
      'Closes the old channel. Depots need provisioning again.';
  static const String create = 'Create invite';
  static const String reissue = 'Update invite';
  static const String continueLabel = 'Continue';
  static const String share = 'Share';
  static const String showText = 'Show text';
  static const String hideText = 'Hide text';
  static const String passwordWarning =
      'Treat this like a password: anyone holding it can join.';
  static const String qrLabel = 'Invite QR code';

  static const String needName = 'Enter an event name.';
  static const String nameTooLong = 'Name is over 32 bytes. Shorten it.';
  static const String badDate = 'Pick the start and the end.';
  static const String endBeforeStart = 'The end must be after the start.';
  static const String alreadyEnded = 'The window has already ended.';
  static const String badDepot = 'Enter 8 hex characters.';
  static const String dupDepot = 'Depot already listed.';
  static const String tooManyDepots = 'At most 8 depots.';
  static const String badRegion =
      'Use # then 1 to 29 of a-z, 0-9 and -, or leave empty.';
  static const String badEspnow = 'Channel must be 1 to 13.';
  static const String versionMax = 'No higher version is possible.';
  static const String saveFailed = 'Could not save the event.';

  static String utc(String w) => 'UTC: $w';
  static String version(int v) => 'Version $v';
  static String window(String w) => 'Valid $w';
}
