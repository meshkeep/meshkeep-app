// Meshkeep: saving a plan file on a native platform.

import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:share_plus/share_plus.dart';

/// Android and iOS do not know the `.mkplan` type, so they pick unfiltered.
XTypeGroup get pickerTypes => Platform.isAndroid || Platform.isIOS
    ? const XTypeGroup(label: 'Plan file')
    : const XTypeGroup(label: 'Plan file', extensions: ['mkplan']);

Future<void> savePlanFile(String name, Uint8List bytes) async {
  if (Platform.isAndroid || Platform.isIOS) {
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile.fromData(bytes, name: name, mimeType: 'application/octet-stream')],
        fileNameOverrides: [name],
      ),
    );
    return;
  }
  final loc = await getSaveLocation(
    suggestedName: name,
    acceptedTypeGroups: [pickerTypes],
  );
  if (loc == null) return;
  await XFile.fromData(bytes, name: name).saveTo(loc.path);
}
