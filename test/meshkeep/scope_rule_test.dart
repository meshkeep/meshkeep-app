// Meshkeep: the flood scope rule of the field test (ADR 0029), over a real
// connector on the review radio: the app's region, else the companion's
// default flood scope, else none.

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/connector/meshcore_connector.dart';
import 'package:meshcore_open/connector/meshcore_protocol.dart';
import 'package:meshcore_open/meshkeep/ui/host.dart';
import 'package:meshcore_open/review_mode/review_radio.dart';
import 'package:meshcore_open/services/message_retry_service.dart';
import 'package:meshcore_open/services/notification_service.dart';
import 'package:meshcore_open/services/path_history_service.dart';
import 'package:meshcore_open/services/storage_service.dart';
import 'package:meshcore_open/storage/prefs_manager.dart';
import 'package:meshcore_open/storage/region_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _waitFor(bool Function() condition, {int seconds = 8}) async {
  final end = DateTime.now().add(Duration(seconds: seconds));
  while (!condition()) {
    if (DateTime.now().isAfter(end)) fail('Timed out waiting for condition');
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

class _Radio extends ReviewRadio {
  _Radio({required super.firmwareVerCode})
    : super(
        scheduledMessageInterval: const Duration(hours: 1),
        ackDelay: const Duration(milliseconds: 50),
        replyDelay: const Duration(hours: 1),
      );
}

late MeshCoreConnector _connector;

Future<ConnectorMeshkeepHost> _connect(int verCode) async {
  final radio = _Radio(firmwareVerCode: verCode);
  _connector.reviewRadioFactoryForTest = () => radio;
  await _connector.connectReview();
  addTearDown(_connector.disconnect);
  await _waitFor(
    () =>
        _connector.firmwareVerCode == verCode &&
        _connector.channels.isNotEmpty,
  );
  await Future<void>.delayed(const Duration(milliseconds: 200));
  final host = ConnectorMeshkeepHost(_connector);
  addTearDown(host.dispose);
  return host;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final notificationService = NotificationService();

  setUpAll(() async {
    notificationService.suppressNotifications(true);
    SharedPreferences.setMockInitialValues({});
    PrefsManager.reset();
    await PrefsManager.initialize();
    _connector = MeshCoreConnector();
    final retryService = MessageRetryService();
    _connector.initialize(
      retryService: retryService,
      pathHistoryService: PathHistoryService(StorageService()),
    );
    addTearDown(() {
      _connector.dispose();
      retryService.dispose();
      notificationService.suppressNotifications(false);
    });
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    PrefsManager.reset();
    await PrefsManager.initialize();
  });

  tearDown(() => _connector.setDefaultRegion(''));

  test('none: unscoped', () async {
    final host = await _connect(14);
    expect(host.scopeKey, isNull);
  });

  test('the companion default scope is used', () async {
    final host = await _connect(14);
    await _connector.setDefaultFloodScope('eu');
    await _waitFor(() => _connector.defaultFloodScopeName == 'eu');
    expect(host.scopeKey, floodScopeKeyForRegion('eu'));
  });

  test('the app region wins over the companion default', () async {
    final host = await _connect(14);
    await _connector.setDefaultFloodScope('eu');
    await _waitFor(() => _connector.defaultFloodScopeName == 'eu');
    await _connector.setDefaultRegion('west');
    expect(host.scopeKey, floodScopeKeyForRegion('west'));
  });

  test('"no region" forces unscoped where the firmware can', () async {
    final host = await _connect(14);
    await _connector.setDefaultFloodScope('eu');
    await _waitFor(() => _connector.defaultFloodScopeName == 'eu');
    await _connector.setDefaultRegion(kUnscopedRegion);
    expect(host.scopeKey, isNull);
  });

  test('"no region" on older firmware leaves the radio default', () async {
    final host = await _connect(11);
    await _connector.setDefaultFloodScope('eu');
    await _waitFor(() => _connector.defaultFloodScopeName == 'eu');
    await _connector.setDefaultRegion(kUnscopedRegion);
    expect(host.scopeKey, floodScopeKeyForRegion('eu'));
  });
}
