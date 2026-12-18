// Meshkeep: no Web Serial outside the browser.

import 'serial_link.dart';

RawSerialPorts webSerialPorts() => const _NoPorts();

class _NoPorts implements RawSerialPorts {
  const _NoPorts();

  @override
  bool get supported => false;

  @override
  Future<List<String>> list() async => const [];

  @override
  Future<RawSerialPort> open(String entry) =>
      Future.error(UnsupportedError('Web Serial is not available here'));
}
