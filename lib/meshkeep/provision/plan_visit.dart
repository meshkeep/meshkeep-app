// Meshkeep: what the organiser's plan tells a provisioning visit about the
// depot entry it was opened from.

import 'dart:typed_data';

class PlanVisit {
  const PlanVisit({
    this.depotId,
    this.canRemoveAfter = false,
    this.expectedDigest,
  });

  /// The entry's depot ID, null until it is provisioned.
  final Uint8List? depotId;

  /// The event is over or replaced: offer "Remove after the event".
  final bool canRemoveAfter;

  /// The area paths digest of the plan's paths (bytes 0-3 of the SHA-256), to
  /// compare with what the depot reports.
  final Uint8List? expectedDigest;
}
