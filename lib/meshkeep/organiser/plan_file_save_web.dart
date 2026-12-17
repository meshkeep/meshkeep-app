// Meshkeep: saving a plan file in the browser, as a download.

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:web/web.dart' as web;

XTypeGroup get pickerTypes =>
    const XTypeGroup(label: 'Plan file', extensions: ['mkplan']);

Future<void> savePlanFile(String name, Uint8List bytes) async {
  final blob = web.Blob(
    [bytes.toJS].toJS,
    web.BlobPropertyBag(type: 'application/octet-stream'),
  );
  final url = web.URL.createObjectURL(blob);
  final a = web.HTMLAnchorElement()
    ..href = url
    ..download = name;
  a.click();
  // Give the browser time to start the download before the URL goes.
  Timer(const Duration(seconds: 30), () => web.URL.revokeObjectURL(url));
}
