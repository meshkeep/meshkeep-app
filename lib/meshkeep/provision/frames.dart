// Meshkeep: the client side of the companion sub-protocol's depot ops, as
// bytes (meshkeep-spec docs/companion-protocol.md, docs/wire-format.md
// section 8). Pure functions; no I/O.

import 'dart:typed_data';

const int cmdMeshkeep = 0xD0;
const int respMeshkeep = 0x50;
const int pushMeshkeep = 0xD0;

/// Stock `RESP_CODE_ERR` and `RESP_CODE_DEVICE_INFO`, which tell the builds
/// apart.
const int respStockErr = 1;
const int respStockDeviceInfo = 13;

/// Stock `CMD_DEVICE_QUERY` for protocol version 3.
const int cmdStockDeviceQuery = 22;

const int opHello = 0x01;
const int opConfigure = 0x04;
const int opDepotInfo = 0x07;
const int opUnlock = 0x08;
const int opSetPassword = 0x09;
const int opDepotChannel = 0x0A;
const int opDepotReset = 0x0B;
const int opDepotSettings = 0x0D;

const int cfgDepotChannel = 1;
const int cfgDepotRemove = 4;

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

/// A response frame: `RESP_CODE_MESHKEEP || op || tag || status || body`.
class MkReply {
  const MkReply(this.op, this.tag, this.status, this.body);

  final int op;
  final int tag;
  final int status;
  final Uint8List body;

  bool get ok => status == statusOk;

  /// Null if [frame] is not a Meshkeep response.
  static MkReply? parse(Uint8List frame) {
    if (frame.length < 4 || frame[0] != respMeshkeep) return null;
    return MkReply(
      frame[1],
      frame[2],
      frame[3],
      Uint8List.sublistView(frame, 4),
    );
  }

  @override
  String toString() => 'MkReply(op $op, tag $tag, ${statusName(status)})';
}

/// `CMD_MESHKEEP || op || tag || body`.
Uint8List buildCommand(int op, int tag, [List<int> body = const []]) =>
    Uint8List.fromList([cmdMeshkeep, op, tag, ...body]);

/// The frames of a chunked op: `CMD_MESHKEEP || op || tag || part || parts ||
/// data`, data at most `f - 5` bytes a part.
List<Uint8List> buildChunked(int op, int tag, List<int> data, int f) {
  final per = f - 5;
  if (per < 1 || data.isEmpty) throw ArgumentError('nothing to send');
  final parts = (data.length + per - 1) ~/ per;
  if (parts > 32) throw ArgumentError('over 32 parts');
  return [
    for (var i = 0; i < parts; i++)
      Uint8List.fromList([
        cmdMeshkeep,
        op,
        tag,
        i,
        parts,
        ...data.sublist(i * per, i + 1 == parts ? data.length : (i + 1) * per),
      ]),
  ];
}

/// `HELLO` request body: `MK`, protocol 1, event version 1, F.
List<int> helloBody(int f) => [0x4D, 0x4B, 1, 1, f];

List<int> settingsBody({required bool espnow, required int channel}) => [
  espnow ? 1 : 0,
  channel,
];

/// `CONFIGURE` data for kind 4: the kind, then the depot ID.
List<int> removeData(List<int> depotId) => [cfgDepotRemove, ...depotId];

/// `CONFIGURE` data for kind 1: the kind, then the depot channel record.
List<int> addData(List<int> record) => [cfgDepotChannel, ...record];

/// The stock `CMD_DEVICE_QUERY`, the first thing sent on a serial port.
Uint8List buildStockDeviceQuery() =>
    Uint8List.fromList([cmdStockDeviceQuery, 3]);

/// The `HELLO` reply: roles.
class HelloInfo {
  const HelloInfo(this.roles);

  final int roles;

  bool get isDepot => roles & 2 != 0;

  static HelloInfo? parse(Uint8List body) {
    if (body.length < 26 || body[0] != 0x4D || body[1] != 0x4B) return null;
    return HelloInfo(body[25]);
  }
}

/// `DEPOT_INFO` body, 21 bytes.
class DepotInfoData {
  const DepotInfoData({
    required this.passwordSet,
    required this.unlocked,
    required this.transport,
    required this.channels,
    required this.maxChannels,
    required this.storeBytes,
    required this.storeUsed,
    required this.espnow,
    required this.espnowChannel,
  });

  final bool passwordSet;
  final bool unlocked;

  /// 0 USB or hardware serial, 1 BLE, 2 the depot's access point.
  final int transport;
  final int channels;
  final int maxChannels;
  final int storeBytes;
  final int storeUsed;

  /// 0 off, 1 on; both this and [espnowChannel] 0 means no ESP-NOW.
  final int espnow;
  final int espnowChannel;

  bool get hasEspNow => espnow != 0 || espnowChannel != 0;

  static DepotInfoData? parse(Uint8List b) {
    if (b.length < 21) return null;
    final d = ByteData.sublistView(b);
    return DepotInfoData(
      passwordSet: b[0] != 0,
      unlocked: b[1] != 0,
      transport: b[2],
      channels: b[3],
      maxChannels: b[4],
      storeBytes: d.getUint32(6, Endian.little),
      storeUsed: d.getUint32(10, Endian.little),
      espnow: b[19],
      espnowChannel: b[20],
    );
  }
}

/// One depot channel as `DEPOT_CHANNEL` reports it.
class DepotChannelData {
  const DepotChannelData({
    required this.hash,
    required this.depotId,
    required this.epoch,
    required this.held,
    required this.pathCount,
    required this.digest,
  });

  final int hash;
  final Uint8List depotId;
  final int epoch;
  final int held;
  final int pathCount;
  final Uint8List digest;
}

/// The `DEPOT_CHANNEL` reply: how many the depot holds, and the one asked
/// for if any.
class DepotChannelReply {
  const DepotChannelReply(this.count, this.channel);

  final int count;
  final DepotChannelData? channel;

  static DepotChannelReply? parse(Uint8List b) {
    if (b.isEmpty) return null;
    if (b.length == 1) return DepotChannelReply(b[0], null);
    if (b.length < 21) return null;
    final d = ByteData.sublistView(b);
    return DepotChannelReply(
      b[0],
      DepotChannelData(
        hash: b[1],
        depotId: Uint8List.fromList(b.sublist(2, 6)),
        epoch: d.getUint16(6, Endian.little),
        held: d.getUint32(8, Endian.little),
        pathCount: b[16],
        digest: Uint8List.fromList(b.sublist(17, 21)),
      ),
    );
  }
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
