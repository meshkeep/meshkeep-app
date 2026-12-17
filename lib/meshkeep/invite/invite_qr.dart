// Meshkeep: an invite as a QR code. Error correction M and alphanumeric
// mode, as the spec asks (wire format section 9): the upper-case text form
// fits that mode, which holds more than byte mode. qr_flutter's own
// constructors pick byte mode, so the code is built here.

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'invite_text.dart';

/// The QR code for [text] (a `MESHKEEP:` invite, upper case) at error
/// correction M in alphanumeric mode, in the smallest version that fits.
/// Throws [ArgumentError] if [text] has a character alphanumeric mode lacks,
/// and [InputTooLongException] if it cannot fit.
QrCode inviteQr(String text) {
  for (var version = 1; version <= 40; version++) {
    final code = QrCode(version, QrErrorCorrectLevel.M)..addAlphaNumeric(text);
    try {
      // Builds the data; throws when it does not fit this version.
      // ignore: invalid_use_of_internal_member
      if (code.dataCache.isNotEmpty) return code;
    } on InputTooLongException {
      continue;
    }
  }
  throw InputTooLongException(text.length, 0);
}

/// The invite's QR code, black on white at any theme so scanners read it.
class InviteQr extends StatelessWidget {
  const InviteQr({super.key, required this.text, this.size = 280});

  final String text;
  final double size;

  @override
  Widget build(BuildContext context) {
    final qr = inviteQr(text);
    // A 4-module quiet zone on white, whatever the theme.
    final module = size / (qr.moduleCount + 8);
    return Container(
      color: Colors.white,
      padding: EdgeInsets.all(module * 4),
      child: QrImageView.withQr(
        qr: qr,
        size: module * qr.moduleCount,
        backgroundColor: Colors.white,
        padding: EdgeInsets.zero,
        semanticsLabel: InviteText.qrLabel,
      ),
    );
  }
}
