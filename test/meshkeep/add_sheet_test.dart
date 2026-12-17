import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:meshcore_open/connector/meshcore_connector.dart';
import 'package:meshcore_open/connector/meshcore_protocol.dart';
import 'package:meshcore_open/l10n/app_localizations.dart';
import 'package:meshcore_open/models/channel.dart';
import 'package:meshcore_open/screens/channels_screen.dart';
import 'package:meshcore_open/services/app_debug_log_service.dart';
import 'package:meshcore_open/services/app_settings_service.dart';
import 'package:meshcore_open/services/ble_debug_log_service.dart';
import 'package:meshcore_open/services/chat_text_scale_service.dart';
import 'package:meshcore_open/services/image_codec_service.dart';
import 'package:meshcore_open/services/map_tile_cache_service.dart';
import 'package:meshcore_open/services/message_retry_service.dart';
import 'package:meshcore_open/services/network_map/network_map_upload_service.dart';
import 'package:meshcore_open/services/path_history_service.dart';
import 'package:meshcore_open/services/received_image_store.dart';
import 'package:meshcore_open/services/storage_service.dart';
import 'package:meshcore_open/services/timeout_prediction_service.dart';
import 'package:meshcore_open/services/translation_service.dart';
import 'package:meshcore_open/services/ui_view_state_service.dart';
import 'package:meshcore_open/storage/channel_store.dart';
import 'package:meshcore_open/storage/last_radio_store.dart';
import 'package:meshcore_open/storage/prefs_manager.dart';
import 'package:meshcore_open/theme/mesh_theme.dart';

import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/bridge/api/rng.dart';
import 'package:meshcore_open/meshkeep/ui/hidden_channels.dart';
import 'package:meshcore_open/meshkeep/organiser/event_store.dart';
import 'package:meshcore_open/meshkeep/organiser/organiser_controller.dart';
import 'package:meshcore_open/meshkeep/organiser/organiser_entry.dart';
import 'package:meshcore_open/meshkeep/organiser/organiser_screen.dart';
import 'package:meshcore_open/meshkeep/ui/entry.dart';
import 'package:meshcore_open/meshkeep/ui/join_screen.dart';
import 'package:meshcore_open/meshkeep/ui/strings.dart';
import 'package:meshcore_open/screens/community_qr_scanner_screen.dart';
import 'package:meshcore_open/widgets/qr_scanner_widget.dart';

import 'bridge_cases.dart' as cases;
import 'support/ui_rig.dart' show Rig;

final _l10n = lookupAppLocalizations(const Locale('en'));
final _radioKey = Uint8List.fromList(List<int>.generate(32, (i) => 0xA0 + i));
final _radioHex = pubKeyToHex(_radioKey);

Uint8List _psk(int seed) =>
    Uint8List.fromList(List<int>.generate(16, (i) => seed + i));

/// Saves an offline radio whose channels have these unread counts.
Future<void> _seed(Map<String, int> unread) async {
  final store = ChannelStore()..setPublicKeyHex = _radioHex;
  final channels = <Channel>[];
  for (final (slot, entry) in unread.entries.indexed) {
    channels.add(
      Channel(
        index: slot,
        name: entry.key,
        psk: _psk(slot * 16),
        unreadCount: entry.value,
      ),
    );
  }
  await store.saveChannels(channels);
  await store.saveSlotChannelIds({
    for (final c in channels) c.index: c.storageId!,
  });
  await LastRadioStore().save(
    LastRadio(
      publicKeyHex: _radioHex,
      name: 'Base',
      transport: LastRadio.transportBle,
      bleRemoteId: 'AA:BB:CC:DD:EE:FF',
      savedAt: DateTime.fromMillisecondsSinceEpoch(1700000000000),
    ),
  );
}

/// Connected, with or without a finished channel sync.
class _ConnectedConnector extends MeshCoreConnector {
  _ConnectedConnector({required this.synced});

  final bool synced;

  @override
  bool get isConnected => true;

  @override
  bool get hasLoadedChannels => synced;

  @override
  Future<void> getChannels({int? maxChannels, bool force = false}) async {}
}

Future<MeshCoreConnector> _pumpChannels(
  WidgetTester tester, {
  MeshCoreConnector? connector,
}) async {
  connector ??= MeshCoreConnector();
  addTearDown(connector.dispose);
  await tester.runAsync(connector.restoreLastRadio);
  final storage = StorageService();
  final settings = AppSettingsService();
  await tester.runAsync(() async {
    await settings.loadSettings();
    // Connected tests would otherwise get the network map prompt.
    await settings.setNetworkMapPromptShown(true);
  });
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: connector),
        ChangeNotifierProvider.value(value: MessageRetryService()),
        ChangeNotifierProvider.value(value: PathHistoryService(storage)),
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: BleDebugLogService()),
        ChangeNotifierProvider.value(value: AppDebugLogService()),
        ChangeNotifierProvider.value(value: ChatTextScaleService()),
        ChangeNotifierProvider.value(value: TranslationService(settings)),
        ChangeNotifierProvider.value(value: UiViewStateService()),
        Provider.value(value: storage),
        ChangeNotifierProvider.value(
          value: MapTileCacheService(appSettingsService: settings),
        ),
        ChangeNotifierProvider.value(value: TimeoutPredictionService(storage)),
        ChangeNotifierProvider.value(value: ImageCodecService(settings)),
        ChangeNotifierProvider.value(value: ReceivedImageStore()),
        ChangeNotifierProvider.value(
          value: NetworkMapUploadService(
            connector: connector,
            settings: settings,
          ),
        ),
      ],
      child: MaterialApp(
        theme: MeshTheme.light(),
        locale: const Locale('en'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: const ChannelsScreen(),
      ),
    ),
  );
  await _settle(tester);
  return connector;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDir = Directory.systemTemp.createTempSync('meshkeep_add_sheet');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => tempDir.path,
      );

  tearDownAll(() => tempDir.deleteSync(recursive: true));

  setUpAll(() async => MeshkeepCore.init());

  setUp(() async {
    MeshkeepHidden.clear();
    SharedPreferences.setMockInitialValues({});
    PrefsManager.reset();
    await PrefsManager.initialize();
  });

  tearDown(() => debugSetMeshkeepSession(null));

  Future<Rig> pump(WidgetTester tester) async {
    // Tall enough that every row of the Add Channel sheet is on screen.
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _seed({'Alpha': 0});
    final rig = Rig();
    await rig.up();
    debugSetMeshkeepSession(rig.session);
    await _pumpChannels(tester, connector: _ConnectedConnector(synced: true));
    return rig;
  }

  Future<void> openAddSheet(WidgetTester tester) async {
    await tester.tap(find.byTooltip(_l10n.channels_addChannel));
    await _settle(tester);
  }

  testWidgets('the channels screen has no join row', (tester) async {
    await pump(tester);
    expect(find.text(MkText.entryJoin), findsNothing);
  });

  testWidgets('the Add Channel sheet offers Join a Meshkeep channel and '
      'opens the join flow', (tester) async {
    await pump(tester);
    await openAddSheet(tester);

    expect(find.text(_l10n.channels_addSectionJoin.toUpperCase()), findsOneWidget);
    expect(find.text(MkText.entryJoin), findsOneWidget);
    expect(find.text(MkText.entryJoinDesc), findsOneWidget);

    await tester.tap(find.text(MkText.entryJoin));
    await _settle(tester);
    expect(find.byType(MeshkeepJoinScreen), findsOneWidget);
  });

  testWidgets('the Add Channel sheet offers Organiser and opens it',
      (tester) async {
    final rig = await pump(tester);
    debugSetMeshkeepOrganiser(
      OrganiserController(
        store: MemEventStore(),
        clock: rig.clock,
        rng: MkRng.seeded(seed: 0x5eed0213),
      ),
    );
    addTearDown(() => debugSetMeshkeepOrganiser(null));
    await openAddSheet(tester);
    expect(find.text(OrgText.entryDesc), findsOneWidget);
    await tester.tap(find.text(OrgText.entry));
    await _settle(tester);
    expect(find.byType(OrganiserScreen), findsOneWidget);
  });

  testWidgets('a MESHKEEP: invite from Scan a QR Code reaches the join flow '
      'with the invite filled in', (tester) async {
    final rig = await pump(tester);
    await openAddSheet(tester);

    // The card expands to a button with the same label, below it.
    await tester.tap(find.text(_l10n.channels_scanQrCode));
    await _settle(tester);
    await tester.tap(find.text(_l10n.channels_scanQrCode).last);
    await _settle(tester);
    expect(find.byType(CommunityQrScannerScreen), findsOneWidget);

    final scanner = tester.widget<QrScannerWidget>(
      find.byType(QrScannerWidget),
    );
    expect(scanner.validator!(cases.inviteText), isTrue);
    scanner.onScanned(cases.inviteText);
    await _settle(tester);

    expect(find.byType(CommunityQrScannerScreen), findsNothing);
    expect(find.byType(MeshkeepJoinScreen), findsOneWidget);
    expect(find.text('Reading Half'), findsOneWidget);
    expect(rig.session.joined, isFalse);
  });

  testWidgets('a joined session still shows its event name row', (
    tester,
  ) async {
    await _seed({'Alpha': 0});
    final rig = Rig();
    await rig.up();
    await rig.session.join(cases.inviteText);
    debugSetMeshkeepSession(rig.session);
    await _pumpChannels(tester, connector: _ConnectedConnector(synced: true));

    expect(find.text('Reading Half'), findsOneWidget);
  });
}
