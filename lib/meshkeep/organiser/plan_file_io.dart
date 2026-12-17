// Meshkeep: where plan files go and come from. Native: the share sheet or a
// save dialog, and a file picker. Web: a browser download. Tests replace it.

import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';

import 'plan_file.dart';
import 'plan_file_save_io.dart' if (dart.library.js_interop) 'plan_file_save_web.dart';

class PlanFileIo {
  const PlanFileIo({this.sealer = const PlanSealer()});

  final PlanSealer sealer;

  /// Hands [bytes] to the user as a file called [name].
  Future<void> save(String name, Uint8List bytes) => savePlanFile(name, bytes);

  /// The bytes of the file the user picks, or null when they cancel.
  Future<Uint8List?> pick() async {
    final f = await openFile(
      acceptedTypeGroups: [pickerTypes],
    );
    return f?.readAsBytes();
  }
}
