// Meshkeep: the connector link holds channel data the connector drains from
// the companion before the engine listens (meshkeep-spec#226).

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/connector/meshcore_connector.dart';
import 'package:meshcore_open/meshkeep/engine/companion_link.dart';
import 'package:meshcore_open/meshkeep/engine/connector_link.dart';

/// A channel data frame whose last byte is [n].
Uint8List channelData(int n) => Uint8List.fromList([
  mkRespChannelDataRecv, 24, 0, 0, 1, 2, //
  mkChannelDataType & 0xff, mkChannelDataType >> 8, 1, n,
]);

List<int> lastBytes(List<Uint8List> frames) => [for (final f in frames) f.last];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('held channel data reaches the first listener once, then live frames '
      'once, and a second listener gets nothing held', () async {
    final connector = MeshCoreConnector();
    addTearDown(connector.dispose);
    final link = ConnectorCompanionLink(connector);
    addTearDown(link.dispose);

    connector.handleFrameForTest(channelData(1));
    // Not channel data: not held.
    connector.handleFrameForTest([0x7f, 9, 9, 9]);
    connector.handleFrameForTest(channelData(2));
    await pumpEventQueue();

    final first = <Uint8List>[];
    final sub = link.frames.listen(first.add);
    addTearDown(sub.cancel);
    await pumpEventQueue();
    expect(lastBytes(first), [1, 2]);

    connector.handleFrameForTest(channelData(3));
    await pumpEventQueue();
    expect(lastBytes(first), [1, 2, 3]);

    final second = <Uint8List>[];
    final sub2 = link.frames.listen(second.add);
    addTearDown(sub2.cancel);
    await pumpEventQueue();
    expect(second, isEmpty);

    connector.handleFrameForTest(channelData(4));
    await pumpEventQueue();
    expect(lastBytes(first), [1, 2, 3, 4]);
    expect(lastBytes(second), [4]);
  });

  test(
    'channel data heard after the last listener leaves is held again',
    () async {
      final connector = MeshCoreConnector();
      addTearDown(connector.dispose);
      final link = ConnectorCompanionLink(connector);
      addTearDown(link.dispose);

      final first = <Uint8List>[];
      final sub = link.frames.listen(first.add);
      connector.handleFrameForTest(channelData(1));
      await pumpEventQueue();
      await sub.cancel();
      connector.handleFrameForTest(channelData(2));
      await pumpEventQueue();

      final next = <Uint8List>[];
      final sub2 = link.frames.listen(next.add);
      addTearDown(sub2.cancel);
      await pumpEventQueue();
      expect(lastBytes(first), [1]);
      expect(lastBytes(next), [2]);
    },
  );
}
