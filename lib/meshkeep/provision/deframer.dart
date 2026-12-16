// Meshkeep: the serial deframer for depots built on the repeater. Its serial
// port also carries the CLI's echo, `  -> ` replies and log lines; a `>` frame
// is taken only if its length is 2 to 176 and its first byte is
// `RESP_CODE_MESHKEEP`, `PUSH_CODE_MESHKEEP` or `RESP_CODE_ERR`
// (meshkeep-spec docs/wire-format.md, "Telling the builds apart"). A garbled
// frame costs one reply, which the request timeout and resend cover.

import 'dart:typed_data';

import '../../services/usb_serial_frame_codec.dart';
import 'frames.dart';

/// True if a `>` frame of this payload is accepted from a repeater build.
bool acceptRepeaterFrame(Uint8List payload) =>
    payload.length >= 2 &&
    payload.length <= 176 &&
    (payload[0] == respMeshkeep ||
        payload[0] == pushMeshkeep ||
        payload[0] == respStockErr);

/// Serial bytes to frames. A companion build's every `>` frame is passed; a
/// repeater build's only those [acceptRepeaterFrame] takes.
class SerialDeframer {
  SerialDeframer({this.repeater = false});

  /// Set once the stock handshake showed a repeater build.
  bool repeater;

  final UsbSerialFrameDecoder _decoder = UsbSerialFrameDecoder();

  List<Uint8List> ingest(Uint8List bytes) => [
    for (final p in _decoder.ingest(bytes))
      if (p.isRxFrame && (!repeater || acceptRepeaterFrame(p.payload)))
        p.payload,
  ];

  void reset() => _decoder.reset();
}
