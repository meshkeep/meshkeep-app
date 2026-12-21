# Merging a MeshCore Open release

Upstream is https://github.com/zjs81/meshcore-open (MIT). We merge each release in, test it, then ship ours ([ADR 0025](https://github.com/meshkeep/meshkeep-spec/blob/main/docs/adr/0025-app-forks-meshcore-open.md)). Ordinary channels and direct messages must stay exactly as upstream has them ([ADR 0023](https://github.com/meshkeep/meshkeep-spec/blob/main/docs/adr/0023-app-is-a-meshcore-client.md)). Upstream releases are tags named `BETA-x.y.z`.

## Deliberate local changes

Every merge must keep these. `scripts/meshkeep/check-fork.sh` checks each of them except the Actions-settings disablement, and runs first in CI; `scripts/meshkeep/test-check-fork.sh` proves it fails on each regression. The icon is checked against `scripts/meshkeep/icons.sha256`: after deliberately changing the icon, regenerate that file.

- Upstream workflows (`build.yml`, `fastlane.yml`, `flutter_dart.yml`, `pages.yml`) have their `on:` block reduced to `workflow_dispatch`. `pages.yml` is also disabled in the Actions settings; a merge does not change that, but check it is still disabled. New upstream workflows get the same treatment.
- Workflows `meshkeep-*.yml` (ci, web, ios, android-release, testflight-external, upstream, flake-audit) and `docs/meshkeep/` are ours; upstream does not touch them.
- App name Meshkeep on every platform (iOS `CFBundleDisplayName` and `CFBundleName`, Android label, web title, desktop titles, installers). Run `flutter gen-l10n` after merging translations and check the generated `appTitle` values in `lib/l10n/`.
- iOS and macOS bundle IDs and the Android application ID are `m0lte.meshkeep`. Keep the Android Kotlin namespace `com.meshcore.meshcore_open` separate from the application ID.
- The Meshkeep icon and splash on every platform, from `docs/brand/icons/` in meshkeep-spec (`scripts/meshkeep/icons.sha256`). The Android notification icon is a PNG set; upstream's `drawable/ic_stat_notification.xml` must not return (same resource name).
- The Meshkeep look ([app-identity.md](https://github.com/meshkeep/meshkeep-spec/blob/main/docs/brand/app-identity.md) in meshkeep-spec): values edited in place in `lib/theme/mesh_theme.dart` (`MeshPalette`, `MeshFonts.sans`, `MeshRadii`, both `ColorScheme` literals, the light bubble colours, ink ripple) and `lib/main.dart` reading `chosenCustomTheme`. On a merge conflict in `mesh_theme.dart`, keep our values and take upstream's structure. `main.dart` also calls `registerPlexLicence()`.
- IBM Plex Sans (SIL OFL 1.1) bundled in `assets/fonts/` with its licence, declared in `pubspec.yaml`. Do not subset or modify the files.
- The affiliate banner is removed from the connect screen, and the unused node banner service and widget (DNS lookup) are deleted.
- The network map is off: the opt-in prompt call and the settings section are removed, and `main.dart` builds the upload service with `allowed: false`, so nothing is collected or sent.
- Android location permissions carry `maxSdkVersion="30"`: they are only needed for BLE scans on Android 11 and older.
- Bookmark export does not fetch ibb.co share pages while link images are off.
- Privacy defaults: link images and received GIFs are not loaded automatically, the GIF picker and Giphy key are gone, Stadia map tiles are used only when `MESHKEEP_MAP_TILE_KEY` is set (CI passes it from the `MAP_TILE_KEY` secret).
- `ITSAppUsesNonExemptEncryption` is `false` in `ios/Runner/Info.plist`.
- No seasonal content: the holiday presets, automatic holiday switch, holiday animations and bundled theme pictures are removed (`custom_theme.dart`, `themes_screen.dart`, `app_settings_screen.dart`, `theme_icons.dart` accepts no bundled picture path, the chat screens drop the holiday watcher). Upstream's `holiday_*` source files stay in the tree unused, so merges into them are clean.
- `test/screens/copy_messages_test.dart` is excluded in `scripts/meshkeep/test-excludes.txt`, which `meshkeep-ci.yml` reads through `scripts/meshkeep/test-files.sh`. Drop the exclusion once upstream's copy is green.
- Versioning: the `version:` line in `pubspec.yaml` stays upstream's (see `pubspec.yaml`; 99.0.4+30 at the fork) so merges do not conflict. The iOS and Android release workflows ignore it and pass `--build-name` from the `fieldtest-vX.Y.Z` tag (0.0.0 for manual runs) and `--build-number` from the run number. The About screen shows the platform's version name, so it shows the tag's version. Do not edit the `pubspec.yaml` version to release.
- The Rust core bridge ([bridge.md](bridge.md)): `flutter_rust_bridge` and `flutter_rust_bridge_hooks` in `pubspec.yaml`, the `integration_test` dev dependency, and `hook/build.dart`. If upstream adds its own root `hook/build.dart`, merge the two into one hook. `lib/main.dart` calls `initMeshkeepCore()` first thing (a failed load leaves the Meshkeep entry points hidden: `meshkeepCoreReady`), and `web/index.html` loads `pkg/meshkeep_bridge.js` (the core as WebAssembly). `web/index.html` has no inline script: upstream's inline loader-removal script moved to `web/meshkeep_loader.js` because the web console's CSP forbids inline scripts. On a merge conflict in `index.html`, keep the external script tag and take upstream's other changes; `check-fork.sh` fails on an inline script. `windows/CMakeLists.txt` installs `native_assets/windows/` unconditionally (upstream wraps it in `if(EXISTS)`, which drops native assets from a clean build).

## Upstream files we change

Against the fork point (upstream `0d460af6`, 2026-12-07). Everything else Meshkeep adds is in its own files. Each edit is needed unless the last column says otherwise; `check-fork.sh` guards the ones marked "checked".

| Files | Edit | Status |
|---|---|---|
| `.github/workflows/{build,fastlane,flutter_dart,pages}.yml` | `on:` reduced to `workflow_dispatch` | Needed, checked |
| `.gitignore` | `/web/pkg/` | Needed. One-line conflict with BETA-99.0.5: keep both |
| `README.md` | Meshkeep header above upstream's text | Needed |
| `documentation/app-name-and-icon.md` | Name and icon tables (read by `test/app_name_and_icon_test.dart`) | Needed. The rest of `documentation/` is upstream's and left as is |
| `lib/l10n/app_*.arb` (20 files) | `appTitle` is Meshkeep | Needed (About and device info show it), checked for `en` |
| Platform name, ID and icon files (`android/`, `ios/`, `macos/`, `windows/`, `linux/`, `web/index.html`, `web/manifest.json`, `metadata/en-US/title.txt`, `scripts/appimage/*.desktop`, `lib/services/notification_service.dart`) | Name, IDs, icon, splash, CSP, location `maxSdkVersion` | Needed, checked except the store title, desktop file and Windows notification name |
| `android/.../MainActivity.kt`, `AndroidManifest.xml`, `res/xml/network_security_config.xml` | Registers `m0lte/meshkeep/DepotWifiBinder.kt`; plain-text WebSocket to 192.168.4.1 only | Needed (depot Wi-Fi provisioning), checked |
| `windows/CMakeLists.txt` | Native assets installed unconditionally | Needed. Offer upstream |
| `pubspec.yaml` | Bridge dependencies, `integration_test`, IBM Plex Sans, no theme assets, icon config | Needed, checked |
| `lib/main.dart` | Core load, console home, vault gate, theme, licence, network map off, no date watch | Needed, checked |
| `lib/theme/mesh_theme.dart`, `lib/theme/theme_icons.dart` | Meshkeep values; no bundled theme pictures | Needed; `mesh_theme.dart` checked |
| `lib/screens/channels_screen.dart` | Meshkeep row, hidden Meshkeep slots, three Add Channel cards (`onActivate` on the card builder), no network map prompt | Needed, checked |
| `lib/screens/community_qr_scanner_screen.dart` | `MESHKEEP:` codes go to the join flow (`meshkeepHandlesScan`) | Needed, checked |
| `lib/screens/about_screen.dart` | Core version line | Needed, checked |
| `lib/screens/channel_message_path_screen.dart` | Hop badge uses `scheme.primary`/`onPrimary` in place of fixed palette colours | Needed (unreadable on plum). Offer upstream |
| `lib/screens/connect_screen.dart`, `lib/screens/app_settings_screen.dart`, `lib/screens/themes_screen.dart`, `lib/screens/chat_screen.dart`, `lib/screens/channel_chat_screen.dart`, `lib/widgets/chat_composer.dart`, `lib/models/custom_theme.dart` | Banner, network map section, GIF picker and holiday features removed | Needed, checked |
| `lib/models/app_settings.dart`, `lib/services/map_tile_cache_service.dart`, `lib/helpers/message_url_image_helper.dart`, `lib/widgets/gif_message.dart`, `lib/services/network_map/network_map_upload_service.dart` | Privacy defaults, build-time tile key, `allowed` flag | Needed, checked |
| Deleted: `lib/services/node_banner_service.dart`, `lib/widgets/get_node_banner.dart`, `lib/widgets/gif_picker.dart`, `android/.../drawable/ic_stat_notification.xml` and their tests | Removed features | Needed, checked |
| `web/flutter_bootstrap.js` (new), `web/meshkeep_loader.js`, `web/console_sw.js` | Loader without Flutter's service worker; external loader script; console worker | Needed. From BETA-99.0.5 it is upstream's file as is |
| Tests: `test/app_name_and_icon_test.dart`, `test/models/{model_changes,custom_theme}_test.dart`, `test/screens/{chat_composer_screens,routing_settings_screen,slider_semantics,connect_screen}_test.dart`, `test/theme/map_theme_test.dart`; deleted holiday, banner and GIF tests; new `test/models/{no_seasonal_content,theme_pictures}_test.dart`, `test/services/map_source_key_fallback_test.dart`, `test/utils/bookmark_markdown_export_test.dart`, `test/widgets/gif_message_privacy_test.dart` | Follow the edits above | Needed while those edits stand |

Meshkeep code lives in its own directories (`lib/meshkeep/` including `lib/meshkeep/brand/`, `rust/`, `test/meshkeep/`, `hook/`, `integration_test/meshkeep_bridge_test.dart`); touch upstream files as little as possible.

## Procedure

1. Check for a release: run the `meshkeep-upstream` workflow, or `scripts/meshkeep/upstream-status.sh`. Read the release notes.
2. Once per clone: `git remote add upstream https://github.com/zjs81/meshcore-open.git`. Then branch from `main`: `git fetch origin && git fetch upstream --tags && git switch -c upstream-BETA-x.y.z origin/main`. Use your own worktree, not a shared clone.
3. Merge the tag: `git merge BETA-x.y.z` (a merge, not a rebase, so history shows what came from upstream).
4. Resolve conflicts keeping our side of every item above. Then review what upstream changed in those areas even where git merged cleanly: `git diff origin/main -- .github ios/Runner/Info.plist android/app/src/main web/index.html`.
5. Re-apply any item upstream undid: new or changed workflows (including a reintroduced `pull_request` trigger), name, bundle ID, icon, banner, privacy defaults, encryption key. Run `scripts/meshkeep/check-fork.sh`.
6. Raise the Flutter pin only through upstream's `pubspec.yaml`; keep `scripts/appimage-tools.json` in step.
7. Open a PR against `main`. CI does not run on PRs: push the branch and start `meshkeep-ci` by hand from the Actions tab (Run workflow, pick the branch). Analyse, tests, Android debug build and web build must be green.
8. Check on a device or the web client that ordinary channels and direct messages behave as upstream: send and receive in a public channel and a private channel, send a direct message, check delivery and read state, contacts and adverts. Compare with the same release of upstream if in doubt.
9. Review by a separate agent, then merge. Merge, do not squash, so upstream commits stay reachable.
10. Release: tag `fieldtest-vX.Y.Z` for TestFlight ([testflight.md](testflight.md)); tag `vX.Y.Z` runs `meshkeep-ci`.
11. Offer fixes upstream would want as PRs to upstream.

## Status, 2026-12-17

`main` is upstream BETA-99.0.5 plus our changes. Merge notes: `web/flutter_bootstrap.js` is now upstream's (no service worker, fallback fonts from our own host, so nothing loads from fonts.gstatic.com at run time); `.gitignore` keeps both sides. The web builds in `meshkeep-ci.yml` and `meshkeep-web.yml` run `dart run scripts/web_fallback_fonts.dart` first to download those fonts (build time only). Upstream's `build.yml`, `flutter_dart.yml`, `pages.yml` and `fastlane.yml` still have `workflow_dispatch` as their only trigger.
