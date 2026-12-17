// Meshkeep: names for the sub-protocol's ops and statuses (meshkeep-spec
// docs/companion-protocol.md, docs/wire-format.md section 8), and hex input.
// The frames themselves are built and read by the core (`proto::client`)
// through the bridge.

import 'dart:typed_data';

const int cmdMeshkeep = 0xD0;
const int respMeshkeep = 0x50;

/// Stock `RESP_CODE_ERR` and `RESP_CODE_DEVICE_INFO`, which tell the builds
/// apart.
const int respStockErr = 1;
const int respStockDeviceInfo = 13;

/// Stock `RESP_CODE_SELF_INFO`, the answer to `CMD_APP_START`.
const int respStockSelfInfo = 5;

/// Stock `CMD_DEVICE_QUERY`, the first byte of the handshake.
const int cmdStockDeviceQuery = 22;

const int opHello = 0x01;
const int opConfigure = 0x04;
const int opDepotInfo = 0x07;
const int opUnlock = 0x08;
const int opSetPassword = 0x09;
const int opDepotChannel = 0x0A;
const int opDepotAnnouncements = 0x0C;
const int opDepotReset = 0x0B;
const int opDepotSettings = 0x0D;

const int statusOk = 0;
const int statusContinue = 1;
const int statusGap = 2;
const int statusBadSequence = 3;
const int statusBadFrame = 4;
const int statusUnknownOp = 5;
const int statusNoSession = 6;
const int statusLocked = 7;
const int statusDenied = 8;
const int statusNotAllowed = 9;

/// `0x80 + n`: the core's `MK_ERR_INPUT` and `MK_ERR_FULL`.
const int statusErrInput = 0x85;
const int statusErrFull = 0x88;

const int passwordMin = 8;
const int passwordMax = 63;
const int frameMin = 64;
const int frameMax = 173;
const int maxDepotChannels = 9;
const int maxAreaPaths = 8;
const int maxPathBytes = 32;

/// Names for a status, for logs and tests.
String statusName(int s) {
  switch (s) {
    case statusOk:
      return 'OK';
    case statusContinue:
      return 'CONTINUE';
    case statusGap:
      return 'GAP';
    case statusBadSequence:
      return 'BAD_SEQUENCE';
    case statusBadFrame:
      return 'BAD_FRAME';
    case statusUnknownOp:
      return 'UNKNOWN_OP';
    case statusNoSession:
      return 'NO_SESSION';
    case statusLocked:
      return 'LOCKED';
    case statusDenied:
      return 'DENIED';
    case statusNotAllowed:
      return 'NOT_ALLOWED';
    case statusErrInput:
      return 'MK_ERR_INPUT';
    case statusErrFull:
      return 'MK_ERR_FULL';
  }
  return s >= 0x80 ? 'MK_ERR_${s - 0x80}' : 'STATUS_$s';
}

String hex(List<int> b) =>
    b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

/// Bytes from hex, ignoring spaces and colons; null if malformed.
Uint8List? unhex(String s) {
  final t = s.replaceAll(RegExp(r'[\s:]'), '');
  if (t.isEmpty || t.length.isOdd) return null;
  final out = Uint8List(t.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    final v = int.tryParse(t.substring(2 * i, 2 * i + 2), radix: 16);
    if (v == null) return null;
    out[i] = v;
  }
  return out;
}

/// An area path as `path_len || path` from hex, or null if its length byte
/// does not match its bytes or it is over 32 bytes.
Uint8List? parseAreaPath(String s) {
  final b = unhex(s);
  if (b == null) return null;
  final hashSize = (b[0] >> 6) + 1;
  final bytes = (b[0] & 0x3f) * hashSize;
  if (bytes > maxPathBytes || b.length != 1 + bytes) return null;
  return b;
}
