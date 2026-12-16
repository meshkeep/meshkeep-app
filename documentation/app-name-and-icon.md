# App Name and Icon

Contributor reference: every file that holds the name users see ("Meshkeep") or the app icon. When the name or logo changes, update all of them in the same change. `test/app_name_and_icon_test.dart` fails when a platform shows a different name, when the macOS test host or scheme no longer matches the `.app` name, when the macOS or Windows copyright no longer matches `LICENSE`, or when the macOS or Windows icon is still Flutter's template icon.

## Shown name

| Platform | File | Where it shows |
|---|---|---|
| Android | `android/app/src/main/AndroidManifest.xml` (`android:label`) | Launcher, app info, notifications |
| iOS | `ios/Runner/Info.plist` (`CFBundleDisplayName`, `CFBundleName`) | Home screen, permission prompts, notifications |
| macOS | `macos/Runner/Configs/AppInfo.xcconfig` (`PRODUCT_NAME`) | `.app` file name (Finder, Launchpad, Spotlight, Dock), menu bar, app menu items, About panel, window title, app switcher, notifications, permission prompts |
| macOS | `macos/Runner.xcodeproj/project.pbxproj` (`TEST_HOST`, product reference), `macos/Runner.xcodeproj/xcshareddata/xcschemes/Runner.xcscheme` (`BuildableName`) | Xcode test host and scheme, must match `PRODUCT_NAME` |
| Windows | `windows/runner/main.cpp` (`window.Create`) | Window title, taskbar |
| Windows | `windows/runner/Runner.rc` (`FileDescription`) | File properties, Task Manager |
| Windows | `lib/services/notification_service.dart` (`appName`) | Notifications |
| Linux | `linux/runner/my_application.cc` (header bar and window title) | Window title |
| Linux | `scripts/appimage/com.meshcore.meshcore_open.desktop` (`Name`) | Launcher, for the AppImage |
| Web | `web/index.html` (`<title>`, `apple-mobile-web-app-title`) | Browser tab before start, iOS home screen |
| Web | `web/manifest.json` (`name`, `short_name`) | Installed web app |
| All | `lib/main.dart` (`MaterialApp` `title`) | Android recent apps, browser tab |
| All | `lib/l10n/app_*.arb` (`appTitle`) | About page and other screens |
| Store | `metadata/en-US/title.txt` | Store listing (fastlane metadata) |
| Store | `metadata/en-US/images/featureGraphic.png` | Store banner with the logo and the name |

On macOS, `PRODUCT_NAME` is the only source: `Info.plist` sets `CFBundleName` to `$(PRODUCT_NAME)`, and `macos/Runner/Base.lproj/MainMenu.xib` keeps Flutter's `APP_NAME` placeholder, which Flutter replaces at launch in the app menu items and the window title with `CFBundleDisplayName`, or `CFBundleName` when there is none. Keep `CFBundleDisplayName` out of `Info.plist`, or set it to `$(PRODUCT_NAME)` too. The `.app` file and its executable are both named `Meshkeep`. People who installed an older build by dragging `meshcore_open.app` into Applications keep that copy next to the new one until they delete it; settings and data stay, because they follow the bundle id.

Linux notifications show `meshcore_open`, because the notifications plugin takes the name from the `pubspec.yaml` package name. Changing it means renaming the Dart package, which is the maintainer's decision.

The macOS `PRODUCT_COPYRIGHT` and the Windows `LegalCopyright` name the copyright holder in `LICENSE`.

## Identifiers that stay the same

These look like names but identify the app, its data or its files. Changing one makes the stores treat it as a new app, loses saved data or breaks builds, packaging or old backups.

| Identifier | Value | Used for |
|---|---|---|
| `pubspec.yaml` `name` | `meshcore_open` | Dart package name in every `package:` import |
| Android `namespace` (`android/app/build.gradle.kts`) | `com.meshcore.meshcore_open` | Kotlin package, `R` class |
| Android `applicationId` (`android/app/build.gradle.kts`) | `m0lte.meshkeep` | Installed app identity, updates; Meshkeep's own, guarded by `check-fork.sh` |
| iOS `PRODUCT_BUNDLE_IDENTIFIER` (`ios/Runner.xcodeproj/project.pbxproj`) | `com.monitormx.meshcoreopen` | App Store identity, app data |
| macOS `PRODUCT_BUNDLE_IDENTIFIER` (`macos/Runner/Configs/AppInfo.xcconfig`) | `m0lte.meshkeep` | Sandbox container with the saved data |
| Windows and Linux `BINARY_NAME` (`windows/CMakeLists.txt`, `linux/CMakeLists.txt`) | `meshcore_open` | Executable name, AppImage `Exec` |
| Windows CMake `project` (`windows/CMakeLists.txt`) | `meshcore_open` | Build project name |
| `Runner.rc` `InternalName`, `OriginalFilename` | `meshcore_open`, `meshcore_open.exe` | Must match the executable |
| `Runner.rc` `CompanyName`, `ProductName` | `com.meshcore`, `meshcore_open` | Windows app data folder (`%APPDATA%\com.meshcore\meshcore_open`: settings, history database, images); changing either moves it and the app starts empty |
| Linux `APPLICATION_ID` (`linux/CMakeLists.txt`) | `com.meshcore.meshcore_open` | Matches the `.desktop` file and icon names, so desktops find the icon |
| Windows `appUserModelId`, `guid` (`notification_service.dart`) | `org.meshcore.open.app`, ... | Notification identity |
| App name sent to the radio (`buildAppStartFrame` in `lib/connector/meshcore_protocol.dart`) | `MeshCoreOpen` | `CMD_APP_START` |
| Backup formats (`lib/services/backup_service.dart`) | `meshcore-open-backup`, `meshcore-open-encrypted-backup` | Restoring older backup files |
| Method channel names | `meshcore_open/...` | Dart to native calls |
| AppImage file names | `meshcore-open-*.AppImage` | Release assets |

## Icon

The full set is rendered in meshkeep-spec (`docs/brand/icons/`, from `docs/brand/logo.svg` by `render.py`) and copied here as is. Do not run `flutter_launcher_icons`: it would rewrite the Android adaptive icon with an inset and drop the monochrome layer. `scripts/meshkeep/icons.sha256` records every file; regenerate it after changing an icon.

| Platform | Files | From the set |
|---|---|---|
| Android | `res/mipmap-*/ic_launcher.png`, `ic_launcher_round.png` | `android/mipmap-*` |
| Android | `res/drawable-*/ic_launcher_foreground.png`, `ic_launcher_monochrome.png`, `ic_stat_notification.png`, `splash_icon.png`; background colour in `values/colors.xml` (`#36283D`) | `android/drawable-*` |
| Android | `res/mipmap-anydpi-v26/ic_launcher.xml` (no inset, monochrome layer), `values-v31/styles.xml` and `values-night-v31/styles.xml` (Android 12 splash), `drawable/` and `drawable-v21/launch_background.xml` (older splash) | by hand |
| iOS | `ios/Runner/Assets.xcassets/AppIcon.appiconset/`, `LaunchImage.imageset/`; `LaunchScreen.storyboard` background `#36283D` | `ios/` |
| macOS | `macos/Runner/Assets.xcassets/AppIcon.appiconset/` | `macos/` |
| Windows | `windows/runner/resources/app_icon.ico` | `windows/app_icon.ico` |
| Linux | Window icon on X11 and the AppImage icon | `assets/images/mesh-icon.png` and `mesh-icon.png`, both `linux/meshkeep-512.png` |
| Web | `web/favicon.png`, `web/icons/*` (including `apple-touch-icon.png`) | `web/` |
| Source images | `mesh-icon.png`, `mesh-icon-macos.png`, `assets/icons/ic_foreground.png`, `assets/icons/ic_adaptive_foreground.png` | `linux/meshkeep-512.png`, `macos/app_icon_1024.png`, `ios/Icon-App-1024x1024@1x.png`, `android/drawable-xxxhdpi/ic_launcher_foreground.png` |
| Store | `metadata/en-US/images/icon.png` | `android/play-store-512.png` |
| Store | `metadata/en-US/images/featureGraphic.png` | The Meshkeep wordmark on a light background, see Shown name |

Windows and Linux notifications have no icon set: `WindowsInitializationSettings` has no `iconPath` and `LinuxInitializationSettings` no `defaultIcon` in `lib/services/notification_service.dart`.
