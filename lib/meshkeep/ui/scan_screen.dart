// Meshkeep: scan an invite QR code with the app's scanner.

import 'package:flutter/material.dart';

import '../../widgets/qr_scanner_widget.dart';
import 'strings.dart';

/// Whether [data] is a Meshkeep invite (`MESHKEEP:`).
bool isMeshkeepInvite(String data) => data.trim().startsWith('MESHKEEP:');

/// The text of the first `MESHKEEP:` code read, or null.
Future<String?> scanInvite(BuildContext context) =>
    Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const _ScanScreen()),
    );

class _ScanScreen extends StatelessWidget {
  const _ScanScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text(MkText.scanTitle)),
      body: QrScannerWidget(
        themed: true,
        validator: isMeshkeepInvite,
        onScanned: (d) => Navigator.of(context).pop(d.trim()),
      ),
    );
  }
}
