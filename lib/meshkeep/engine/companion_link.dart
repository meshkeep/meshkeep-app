// Meshkeep: what the channel engine needs from a stock MeshCore companion.
// Frame layouts are the stock companion protocol's (meshkeep-spec
// docs/firmware-facts.md, "Stock companion").

import 'dart:typed_data';

import '../../connector/meshcore_protocol.dart' show maxFrameSize;

/// `PUSH_CODE_LOG_RX_DATA`: `[0x88, snr x4, rssi, raw...]`, every packet the
/// radio receives, while an app is connected.
const int mkPushLogRxData = 0x88;

/// `PUSH_CODE_RAW_DATA`: `[0x84, snr x4, rssi, 0xFF, payload...]`. Carries a
/// payload without its packet header; the same packet also arrives whole as
/// `PUSH_CODE_LOG_RX_DATA`, which is what the core takes.
const int mkPushRawData = 0x84;

/// `RESP_CODE_CHANNEL_DATA_RECV`: `[27, snr x4, 0, 0, slot, path_len,
/// type_lo, type_hi, len, data...]`, channel data the companion decrypted,
/// live or from its offline queue.
const int mkRespChannelDataRecv = 27;

/// `CMD_SEND_RAW_PACKET`: `[65, priority, raw...]`.
const int mkCmdSendRawPacket = 65;

/// The largest raw packet `CMD_SEND_RAW_PACKET` carries in one frame:
/// [maxFrameSize] less the command and priority bytes.
const int mkMaxRawTx = maxFrameSize - 2;

/// Meshkeep's channel data type.
const int mkChannelDataType = 0xFF6B;

/// One channel slot of the companion.
class CompanionSlot {
  const CompanionSlot({
    required this.index,
    required this.name,
    required this.secret,
  });

  final int index;
  final String name;

  /// 16 bytes; all zero for a free slot.
  final Uint8List secret;

  bool get isFree => name.isEmpty && secret.every((b) => b == 0);
}

/// The app's connection to a stock companion, as the engine uses it.
abstract class CompanionLink {
  /// Every frame the radio sends, in order.
  Stream<Uint8List> get frames;

  /// True each time the companion is connected and its identity and channel
  /// slots are read; false when it goes.
  Stream<bool> get readiness;

  /// Whether the companion is connected and ready now.
  bool get isReady;

  /// Changes each time a companion connects.
  int get connection;

  /// The companion's channel slots that answered the last read with a
  /// channel. A slot that answered empty may be left out.
  List<CompanionSlot> get slots;

  /// Slots that did not answer the last read: their contents are unknown,
  /// not empty.
  Set<int> get unknownSlots;

  /// How many channel slots the companion has.
  int get slotCount;

  /// Sends one frame to the radio.
  Future<void> sendFrame(Uint8List frame);

  /// Writes a channel slot (`CMD_SET_CHANNEL`). Throws if it could not be
  /// sent.
  Future<void> setSlot(int index, String name, Uint8List secret);
}

/// `CMD_SEND_RAW_PACKET` for [raw], priority 0.
Uint8List buildSendRawPacketFrame(List<int> raw) =>
    Uint8List.fromList([mkCmdSendRawPacket, 0, ...raw]);

/// Channel data in a `RESP_CODE_CHANNEL_DATA_RECV` frame.
class ChannelDataFrame {
  const ChannelDataFrame(this.slot, this.dataType, this.data);

  final int slot;
  final int dataType;
  final Uint8List data;

  static ChannelDataFrame? parse(Uint8List f) {
    if (f.length < 9 || f[0] != mkRespChannelDataRecv) return null;
    final n = f[8];
    if (f.length < 9 + n) return null;
    return ChannelDataFrame(
      f[4],
      f[6] | (f[7] << 8),
      Uint8List.sublistView(f, 9, 9 + n),
    );
  }
}
