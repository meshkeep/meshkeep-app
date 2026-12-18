# Flaky upstream tests

Audit for meshkeep/meshkeep-spec#172, run on 2026-12-17 from main at 2811a4e9. Workflow: [meshkeep-flake-audit.yml](../../.github/workflows/meshkeep-flake-audit.yml). Audit run: [50177335360](https://github.com/meshkeep/meshkeep-app/actions/runs/50177335360).

The audit ran the meshkeep-ci app test selection 25 times: 20 timezone runs (10 with `TZ=Pacific/Kiritimati`, UTC+14, and 10 with `TZ=Pacific/Pago_Pago`, UTC-11) and 5 runs with `--test-randomize-ordering-seed` seeds 1 to 5. All 20 timezone runs passed. All 5 order-seed runs failed, on the 9 upstream files below. No wall-clock or date failures were seen in these runs. No test under `test/meshkeep/` failed, and Meshkeep tests are never excluded.

`meshkeep-ci` runs the tests in a fixed order and never shuffles them, so these 9 files all pass there. They are recorded here but left out of `scripts/meshkeep/test-excludes.txt` so CI keeps their 98 passing tests. The only file excluded in `scripts/meshkeep/test-excludes.txt` is `test/screens/copy_messages_test.dart`, which was excluded before this audit (upstream test failing on upstream CI since 2026-12-07, added in commit ea165b41) and was not part of the audit selection.

Evidence for the `copy_messages_test.dart` exclusion: upstream run [47721795730](https://github.com/zjs81/meshcore-open/actions/runs/47721795730) on 2026-12-07, job [146310895052](https://github.com/zjs81/meshcore-open/actions/runs/47721795730/job/146310895052), shows `test/screens/copy_messages_test.dart: ChannelChatScreen & ChatScreen copy copies regular, @[username], and special DM messages (sent and received)` failing.

## Unstable files

These files failed under randomized order or had pending timers. They are not excluded in `scripts/meshkeep/test-excludes.txt`; `meshkeep-ci` runs them in fixed order.

| File | Failing test(s) | Cause | Evidence |
| --- | --- | --- | --- |
| `test/connector/chat_compression_mode_test.dart` | `contact modes are mutually exclusive and saved` | order | [seed 1 job](https://github.com/meshkeep/meshkeep-app/actions/runs/50177335360/job/154740801335); also seeds 3, 4, 5 |
| `test/connector/message_filter_ingest_test.dart` | `mark spam and not spam update the stored message` | order | [seed 1 job](https://github.com/meshkeep/meshkeep-app/actions/runs/50177335360/job/154740801335); also seed 4 |
| `test/connector/web_bluetooth_test.dart` | `a browser with both APIs gets Scan once it has answered, with no message first` | order | [seed 1 job](https://github.com/meshkeep/meshkeep-app/actions/runs/50177335360/job/154740801335) |
| `test/screens/bulk_message_selection_test.dart` | `direct chat bulk actions resend confirms, cancel does nothing, confirm resends`; `room chat bulk actions resend confirms, cancel does nothing, confirm resends` | timer | [seed 2 job](https://github.com/meshkeep/meshkeep-app/actions/runs/50177335360/job/154740801752); also [seed 4 job](https://github.com/meshkeep/meshkeep-app/actions/runs/50177335360/job/154740801387) |
| `test/screens/channel_chat_selection_scroll_test.dart` | `incoming messages during selection behave as before` | order | [seed 1 job](https://github.com/meshkeep/meshkeep-app/actions/runs/50177335360/job/154740801335); also seeds 2, 4, 5 |
| `test/screens/hashtag_channel_join_test.dart` | `tapping #testing in a public channel joins that hashtag`; `a hashtag in a community channel joins that community`; `an existing hashtag channel opens without asking` | order | [seed 1 job](https://github.com/meshkeep/meshkeep-app/actions/runs/50177335360/job/154740801335); also seeds 2, 3, 4, 5 |
| `test/screens/routing_settings_screen_test.dart` | `routing settings show both retry limits and reveal channel options` | order | [seed 1 job](https://github.com/meshkeep/meshkeep-app/actions/runs/50177335360/job/154740801335); also seeds 2, 3, 4, 5 |
| `test/services/chat_background_service_test.dart` | `resolve chat background beats the theme by default` | order | [seed 1 job](https://github.com/meshkeep/meshkeep-app/actions/runs/50177335360/job/154740801335); also seeds 2, 4 |
| `test/widgets/mcoimg_bubble_receive_test.dart` | `saved history decodes off the UI isolate, then renders` | order | [seed 1 job](https://github.com/meshkeep/meshkeep-app/actions/runs/50177335360/job/154740801335); also seeds 2, 4, 5 |

## Upstream issue drafts

These are drafts only; not filed. The owner decides whether to file each one.

### `test/connector/chat_compression_mode_test.dart`

Cause: order. `setUpAll` shares one connector and radio across the tests, and `overlapping contact choices end on the last one, never both` leaves the contact compression mode on `smaz`. When `contact modes are mutually exclusive and saved` runs later it expects the default `off` and fails at line 67.

Suggested fix: reset the contact and channel compression modes in `setUp`, or create a fresh connector and preferences per test instead of relying on the default state.

```text
Title: test/connector/chat_compression_mode_test.dart depends on test order

`contact modes are mutually exclusive and saved` expects the contact compression mode to start at `off`, but the tests share one connector from `setUpAll`. When `overlapping contact choices end on the last one, never both` runs first it leaves that contact on `smaz`, and the test fails at line 67 with `Expected: ChatCompressionMode.off, Actual: ChatCompressionMode.smaz`.

Found by running `flutter test --test-randomize-ordering-seed` seeds 1 to 5; the file fails on seeds 1, 3, 4 and 5. Evidence: https://github.com/meshkeep/meshkeep-app/actions/runs/50177335360/job/154740801335

Suggested fix: reset the contact and channel compression modes between tests, or use a fresh connector and preferences per test.
```

### `test/connector/message_filter_ingest_test.dart`

Cause: order. `setUpAll` shares one `MessageFilterService` and connector. Tests that mark messages as spam leave spam examples and learned filter state behind; when `mark spam and not spam update the stored message` runs after them, the clean message `Selling radios cheap, message me` is already classified as spam at line 216.

Suggested fix: create a fresh filter service and connector per test, or clear spam examples and filter state in `setUp` so each test starts clean.

```text
Title: test/connector/message_filter_ingest_test.dart depends on test order

The tests share one `MessageFilterService` and `MeshCoreConnector` created in `setUpAll`. Earlier tests mark messages as spam and leave spam examples and learned filter state in the shared service. When `mark spam and not spam update the stored message` runs after them, its newly arrived message is already filtered and line 216 fails with `Expected: false, Actual: true`.

Found by running `flutter test --test-randomize-ordering-seed` seeds 1 to 5; the file fails on seeds 1 and 4. Evidence: https://github.com/meshkeep/meshkeep-app/actions/runs/50177335360/job/154740801335

Suggested fix: create a fresh filter service and connector per test, or clear spam examples and filter state in `setUp`.
```

### `test/connector/web_bluetooth_test.dart`

Cause: order. The test `a browser with both APIs gets Scan once it has answered, with no message first` assumes it runs first (`no radio is listed yet`). `_cleanUp` resets the fake plugin but not the shared connector's `scanResults`, so when a scan test runs first the assertion `expect(_connector.scanResults, isEmpty)` fails.

Suggested fix: clear `_connector.scanResults` in `_cleanUp`, or use a fresh connector per test and stop relying on file order.

```text
Title: test/connector/web_bluetooth_test.dart depends on test order

`a browser with both APIs gets Scan once it has answered, with no message first` asserts `_connector.scanResults` is empty and assumes it runs first. The tests share one `MeshCoreConnector` from `setUpAll`, and `_cleanUp` resets `_fake` but not the connector's scan results. If any test that scans runs earlier, the list is non-empty and the test fails.

Found by running `flutter test --test-randomize-ordering-seed` seeds 1 to 5; the file fails on seed 1. Evidence: https://github.com/meshkeep/meshkeep-app/actions/runs/50177335360/job/154740801335

Suggested fix: clear the connector's scan results in `_cleanUp` (or use a fresh connector per test) instead of relying on the test running first.
```

### `test/screens/bulk_message_selection_test.dart`

Cause: timer. The resend tests in the direct chat and room chat groups trigger `ReviewRadio._handleSendText`, which schedules 1 hour and 2 hour fake-clock timers. When the test ends with those timers still pending, Flutter reports `A Timer is still pending even after the widget tree was disposed` (`!timersPending`). The shared connector and test order expose it.

Suggested fix: cancel the review radio timers or dispose the shared connector in teardown, or advance the fake clock past the reply timers before the test ends. Use shorter injected delays if the radio does not need hour-long timers in tests.

```text
Title: test/screens/bulk_message_selection_test.dart leaves pending timers in resend tests

The direct chat and room chat `resend confirms, cancel does nothing, confirm resends` tests trigger `ReviewRadio._handleSendText` while resending. The review radio schedules 1 hour and 2 hour fake-clock timers, and the test finishes with them still pending:

A Timer is still pending even after the widget tree was disposed.
Failed assertion: line 2543 pos 12: '!timersPending'

Found by running `flutter test --test-randomize-ordering-seed` seeds 1 to 5; the file fails on seeds 2 and 4. Evidence: https://github.com/meshkeep/meshkeep-app/actions/runs/50177335360/job/154740801752

Suggested fix: cancel the review radio timers or dispose the connector in teardown, or advance the fake clock far enough to fire them, and shorten the injected reply delays if appropriate.
```

### `test/screens/channel_chat_selection_scroll_test.dart`

Cause: order. The tests share one connector, providers and seeded channel history through the static `_shared` value; history is seeded only on the first `_pumpChannelChat` call. `incoming messages during selection behave as before` fails when it runs after another test: after a new message arrives near the bottom, the scroll position stays at 60 instead of moving to 0.

Suggested fix: create a fresh connector, providers and history for each test, or reset the shared session and scroll state in `setUp`.

```text
Title: test/screens/channel_chat_selection_scroll_test.dart depends on test order

The file keeps one connector, provider list and seeded history in a static `_shared` value, seeded only on the first `_pumpChannelChat` call. When `incoming messages during selection behave as before` runs after another test in the same file, the new message near the bottom leaves the scroll position at 60 instead of 0 and the test fails.

Found by running `flutter test --test-randomize-ordering-seed` seeds 1 to 5; the file fails on seeds 1, 2, 4 and 5. Evidence: https://github.com/meshkeep/meshkeep-app/actions/runs/50177335360/job/154740801335

Suggested fix: give each test a fresh connector, providers and history, or reset the shared session and scroll state in `setUp`.
```

### `test/screens/hashtag_channel_join_test.dart`

Cause: order. The tests share one session through the static `_shared` connector and providers. Tests add `#testing` and community hashtag channels and never remove them or reset channels between tests, so later tests find channels already present, get no join dialog, or fail channel count and free-slot expectations.

Suggested fix: create a fresh connector and provider set per test, or restore the channel list (and store state) in `tearDown`.

```text
Title: test/screens/hashtag_channel_join_test.dart depends on test order

The tests share one `MeshCoreConnector` and provider list through `_shared`. Tests that join hashtags add channels (`#testing`, `Trail Club #testing`, `#ridge`) and do not remove them. Depending on order, a later test finds `#testing` already present (no join dialog), expects one channel and finds none, or hits a different free-slot and channel-count state.

Found by running `flutter test --test-randomize-ordering-seed` seeds 1 to 5; the file fails on all five seeds. Evidence: https://github.com/meshkeep/meshkeep-app/actions/runs/50177335360/job/154740801335

Suggested fix: create a fresh connector, providers and preferences per test, or restore the channel list and store state in `tearDown`.
```

### `test/screens/routing_settings_screen_test.dart`

Cause: order. The first test calls `SharedPreferences.setMockInitialValues({})` and `PrefsManager.initialize()` without `PrefsManager.reset()`, unlike the later tests. The shared `PrefsManager` and persisted settings retain `channelMinHopsEnabled: true` from another test, so the channel options are already revealed and `routing settings show both retry limits and reveal channel options` fails.

Suggested fix: call `PrefsManager.reset()` after `setMockInitialValues` in `setUp` or at the start of every test, and explicitly set every setting the test depends on.

```text
Title: test/screens/routing_settings_screen_test.dart depends on test order

`routing settings show both retry limits and reveal channel options` resets `SharedPreferences` and calls `PrefsManager.initialize()` but not `PrefsManager.reset()`. Other tests in the file enable `channelMinHopsEnabled`, and the shared `PrefsManager` and persisted settings keep that value. When the routing test runs later, the channel options are already revealed and the test fails with `Found 1 widget with text "Required hops: 2"` where no match was expected.

Found by running `flutter test --test-randomize-ordering-seed` seeds 1 to 5; the file fails on all five seeds. Evidence: https://github.com/meshkeep/meshkeep-app/actions/runs/50177335360/job/154740801335

Suggested fix: call `PrefsManager.reset()` after `setMockInitialValues` in `setUp` or at the start of each test, and set the settings each test needs explicitly.
```

### `test/services/chat_background_service_test.dart`

Cause: order. `setUp` calls `SharedPreferences.setMockInitialValues({})` and `PrefsManager.initialize()` without `PrefsManager.reset()`, so persistent chat background and theme state from earlier tests remains. `resolve chat background beats the theme by default` then finds a background at line 125 where it expects `null`.

Suggested fix: call `PrefsManager.reset()` in `setUp` (or clear the relevant preferences keys) before creating the service.

```text
Title: test/services/chat_background_service_test.dart depends on test order

`setUp` resets `SharedPreferences` with `setMockInitialValues({})` but calls `PrefsManager.initialize()` without `PrefsManager.reset()`. Chat backgrounds and themes written by earlier tests persist in the shared preferences singleton. When `resolve chat background beats the theme by default` runs later, line 125 fails: `Expected: null, Actual: <Instance of 'ChatBackground'>`.

Found by running `flutter test --test-randomize-ordering-seed` seeds 1 to 5; the file fails on seeds 1, 2 and 4. Evidence: https://github.com/meshkeep/meshkeep-app/actions/runs/50177335360/job/154740801335

Suggested fix: call `PrefsManager.reset()` after `setMockInitialValues` in `setUp` (and tear down), or clear the chat background and theme preference keys before each test.
```

### `test/widgets/mcoimg_bubble_receive_test.dart`

Cause: order. The test `saved history decodes off the UI isolate, then renders` assumes it runs first and that `_coffeeV4` has not been decoded yet (`nothing has decoded this body yet in this file`). `McoimgDecodeWorker.instance` caches decodes across tests, so when another test decodes the same body first, the bubble is already rendered and `find.byType(CircularProgressIndicator)` finds nothing.

Suggested fix: clear `McoimgDecodeWorker.instance.clearCache()` in `setUp` or use a body not decoded by any other test; do not rely on running first.

```text
Title: test/widgets/mcoimg_bubble_receive_test.dart depends on test order

`saved history decodes off the UI isolate, then renders` assumes it runs first and that `_coffeeV4` is not in the decode cache. `McoimgDecodeWorker.instance` is a process-wide LRU cache, and another test that decodes the same v4 body fills it. When this test runs later, the bubble renders without a loading spinner and `expect(find.byType(CircularProgressIndicator), findsOneWidget)` fails.

Found by running `flutter test --test-randomize-ordering-seed` seeds 1 to 5; the file fails on seeds 1, 2, 4 and 5. Evidence: https://github.com/meshkeep/meshkeep-app/actions/runs/50177335360/job/154740801335

Suggested fix: call `McoimgDecodeWorker.instance.clearCache()` in `setUp`, or use a payload body that no other test decodes, instead of relying on running first.
```
