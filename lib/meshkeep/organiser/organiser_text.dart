// Meshkeep: the words the Organiser section uses. One line each.

abstract final class OrgText {
  static const String entry = 'Organiser';
  static const String entryDesc = 'Plan events, make and share invites.';
  static const String title = 'Organiser';
  static const String newEvent = 'New event';
  static const String addInvite = 'Add an existing invite';
  static const String noEvents = 'No events yet.';
  static const String loadFailed = 'Could not read the events.';
  static const String pickEvent = 'Pick an event.';
  static const String pasteTitle = 'Existing invite';
  static const String replaced = 'Replaced under a new secret. Read-only.';
  static const String replacedBy = 'Open the new event';
  static const String reissue = 'Update invite';
  static const String share = 'Share invite';
  static const String addDepot = 'Add a depot';
  static const String editDepot = 'Edit';
  static const String editDepotTitle = 'Edit depot';

  // The Add a depot screen.
  static const String depotKinds = 'A depot runs on one of these.';
  static const String hostTitle = 'Linux computer with a companion radio';
  static const String hostBody =
      'A stock MeshCore companion on USB, run by mkhost. The radio works only as a depot.';
  static const String hostGuide = 'Depot guide';
  static const String hostPaste = 'Paste mkhost invite';
  static const String firmwareTitle = 'Repeater with Meshkeep firmware';
  static const String firmwareBody =
      'Keeps repeating while it stores messages. Plan it below, then provision it.';
  static const String firmwareBoards = 'Heltec V3 and V4, LilyGo T3-S3.';
  static const String firmwareReleases = 'Firmware releases';
  static const String planTitle = 'Plan a repeater depot';
  static const String plannedNote = 'Planned until you provision it.';
  static const String addAction = 'Add depot';
  static const String labelHint = 'Church tower';
  static const String provision = 'Provision';
  static const String retire = 'Retire';
  static const String remove = 'Remove';
  static const String delete = 'Delete plan';
  static const String save = 'Save';
  static const String cancel = 'Cancel';
  static const String depots = 'Depots';
  static const String noDepots = 'No depots. Add one to plan a visit.';
  static const String retiredTitle = 'Retired depots';
  static const String label = 'Label';
  static const String notes = 'Notes';
  static const String noId = 'No ID yet';
  static const String visitDue = 'Needs a visit';
  static const String planned = 'Planned';
  static const String provisioned = 'Provisioned';
  static const String retiredState = 'Retired';

  static const String needLabel = 'Enter a label of up to 32 characters.';
  static const String badPath = 'Each path is hex: length byte, then the path.';
  static const String tooManyPaths = 'At most 8 area paths.';
  static const String retireBody =
      'Updates the invite without this depot. It keeps the channel until a visit removes it.';
  static const String removeBody = 'Removes this planned depot.';
  static const String deleteBodyDepots =
      'Its depots still hold the old channel and need a visit to clear it. Deleting loses their IDs.';
  static const String deleteBody = 'Deletes this plan and its invite.';

  static String retireTitle(String label) => 'Retire $label?';
  static String removeTitle(String label) => 'Remove $label?';
  static String pathsCount(int n) => n == 1 ? '1 area path' : '$n area paths';
  static String lastVisit(String when) => 'Last visit $when UTC';
  static const String notVisited = 'Not visited';
  static String window(String w) => 'Valid $w UTC';
  static String version(int v) => 'Version $v';
}
