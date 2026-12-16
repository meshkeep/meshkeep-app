// Meshkeep: lists the bundled IBM Plex Sans licence on the app's licences page.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _plexLicenceAsset = 'assets/fonts/IBMPlexSans-OFL.txt';

/// Adds the SIL Open Font License for IBM Plex Sans to [LicenseRegistry].
void registerPlexLicence() {
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(const <String>[
      'IBM Plex Sans',
    ], await rootBundle.loadString(_plexLicenceAsset));
  });
}
