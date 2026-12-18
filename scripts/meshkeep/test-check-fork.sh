#!/usr/bin/env bash
# Tests check-fork.sh: it must pass on this tree and fail on each simulated
# regression, applied one at a time to a temporary copy. Run from the repo root.
set -u
src=$(pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
tar --exclude=.git -cf - . | tar -xf - -C "$tmp"
cd "$tmp" || exit 1
failures=0

run_check() { ./scripts/meshkeep/check-fork.sh >/dev/null 2>&1; }

if run_check; then echo "ok   unmodified tree passes"; else echo "FAIL unmodified tree does not pass"; failures=$((failures + 1)); fi

# regress NAME FILE...: run the mutation in $MUT (a shell function), expect
# check-fork.sh to fail, then restore the files from the source tree.
regress() {
  local name=$1; shift
  "$MUT"
  if run_check; then echo "FAIL not detected: $name"; failures=$((failures + 1)); else echo "ok   detected: $name"; fi
  for f in "$@"; do
    if [ -e "$src/$f" ]; then cp -p "$src/$f" "$tmp/$f"; else rm -f "$tmp/$f"; fi
  done
}
t() { # t NAME FILE SED-OR-PERL-EXPR (perl -0pe)
  local name=$1 file=$2 expr=$3
  MUT=_m; _m() { perl -0pi -e "$expr" "$tmp/$file"; }
  regress "$name" "$file"
}

t "banner back on connect screen" lib/screens/connect_screen.dart 's/\n}\s*$/\n  \/\/ bottomNavigationBar: const GetNodeBanner(),\n}\n/'
t "banner import back" lib/screens/connect_screen.dart 's/^/import "..\/widgets\/get_node_banner.dart";\n/'
t "Stadia demo key back" lib/models/app_settings.dart 's/return mapTileBuildKey;/return "51bd0381-4685-4666-bae8-48940f6d77c0";/'
t "map tile key define renamed" lib/models/app_settings.dart "s/'MESHKEEP_MAP_TILE_KEY'/'MAP_TILE_KEY'/"
t "link images default on" lib/models/app_settings.dart 's/this\.loadLinkImages = false,/this.loadLinkImages = true,/'
t "stored link images fallback on" lib/models/app_settings.dart 's/(load_link_images.\] as bool\? \?\? )false/${1}true/'
t "GIFs auto-load" lib/widgets/gif_message.dart 's/_requested = MessageUrlImageHelper\.loadLinkImages\.value;/_requested = true;/g'
t "copy_messages exclusion removed" scripts/meshkeep/test-excludes.txt 's/^test\/screens\/copy_messages_test\.dart[^\n]*\n//m'
t "meshkeep-ci stops using test-excludes" .github/workflows/meshkeep-ci.yml 's/scripts\/meshkeep\/test-files\.sh/true/'
t "test-files.sh stops reading test-excludes" scripts/meshkeep/test-files.sh 's/scripts\/meshkeep\/test-excludes\.txt/scripts\/meshkeep\/other.txt/g'
t "Meshkeep test excluded" scripts/meshkeep/test-excludes.txt 's/^/test\/meshkeep\/brand_test.dart  # bad\n/'
t "flake audit push trigger added" .github/workflows/meshkeep-flake-audit.yml 's/on:\n  workflow_dispatch:/on:\n  workflow_dispatch:\n  push:/'
t "web build removed" .github/workflows/meshkeep-ci.yml 's/flutter build web/flutter doctor/g'
t "iOS CFBundleName reverted" ios/Runner/Info.plist 's/(<key>CFBundleName<\/key>\s*<string>)Meshkeep/${1}meshcore_open/'
t "iOS display name reverted" ios/Runner/Info.plist 's/(<key>CFBundleDisplayName<\/key>\s*<string>)Meshkeep/${1}MeshCore Open/'
t "one iOS bundle ID reverted" ios/Runner.xcodeproj/project.pbxproj 's/PRODUCT_BUNDLE_IDENTIFIER = m0lte\.meshkeep;/PRODUCT_BUNDLE_IDENTIFIER = com.monitormx.meshcoreopen;/'
t "Android applicationId reverted" android/app/build.gradle.kts 's/applicationId = "m0lte\.meshkeep"/applicationId = "com.meshcore.meshcore_open"/'
t "macOS bundle ID reverted" macos/Runner/Configs/AppInfo.xcconfig 's/PRODUCT_BUNDLE_IDENTIFIER = m0lte\.meshkeep/PRODUCT_BUNDLE_IDENTIFIER = com.meshcore.meshcoreOpen/'
t "encryption key true" ios/Runner/Info.plist 's/(ITSAppUsesNonExemptEncryption<\/key>\s*)<false\/>/${1}<true\/>/'
t "Android label reverted" android/app/src/main/AndroidManifest.xml 's/android:label="Meshkeep"/android:label="meshcore_open"/'
t "web title reverted" web/index.html 's/<title>Meshkeep/<title>MeshCore Open/'
t "web manifest name reverted" web/manifest.json 's/"name": "Meshkeep"/"name": "meshcore_open"/'
t "macOS name reverted" macos/Runner/Configs/AppInfo.xcconfig 's/PRODUCT_NAME = Meshkeep/PRODUCT_NAME = meshcore_open/'
t "Windows title reverted" windows/runner/main.cpp 's/L"Meshkeep"/L"meshcore_open"/'
t "Windows description reverted" windows/runner/Runner.rc 's/"FileDescription", "Meshkeep"/"FileDescription", "meshcore_open"/'
t "Linux title reverted" linux/runner/my_application.cc 's/gtk_window_set_title\(window, "Meshkeep"\)/gtk_window_set_title(window, "meshcore_open")/'
t "upstream workflow block style pull_request" .github/workflows/flutter_dart.yml 's/on:\n  workflow_dispatch:/on:\n  workflow_dispatch:\n  pull_request:/'
t "upstream workflow flow style on" .github/workflows/build.yml 's/on:\n  workflow_dispatch:/on: [push, pull_request, workflow_dispatch]/'
t "upstream workflow quoted pull_request key" .github/workflows/flutter_dart.yml 's/on:\n  workflow_dispatch:/on:\n  workflow_dispatch:\n  "pull_request":/'
t "meshkeep-ci pull_request added" .github/workflows/meshkeep-ci.yml 's/on:\n/on:\n  pull_request:\n/'
t "meshkeep-upstream schedule added" .github/workflows/meshkeep-upstream.yml 's/  workflow_dispatch:/  workflow_dispatch:\n  schedule:\n    - cron: "0 0 * * 1"/'

t "theme assets bundled again" pubspec.yaml 's/(    - assets\/fonts\/\n)/${1}    - assets\/themes\/christmas\/\n/'
t "blanket assets entry in pubspec" pubspec.yaml 's/(    - assets\/fonts\/\n)/${1}    - assets\/\n/'
t "holiday presets back" lib/models/custom_theme.dart 's/(static CustomTheme\? presetById)/static const List<CustomTheme> holidayPresets = [];\n  $1/'
t "date watch back in main" lib/main.dart 's/(await appSettingsService\.loadSettings\(\);)/$1\n  appSettingsService.startDateWatch();/'
t "holiday toggle back in settings" lib/screens/app_settings_screen.dart 's/(\n  Widget build)/\n  \/\/ appSettings_holidayAnimations\n$1/'
t "holiday auto switch back in theme picker" lib/screens/themes_screen.dart 's/(\n  Widget build)/\n  \/\/ themes_holidayAutoSwitch\n$1/'
t "chat screen uses the holiday watcher" lib/screens/chat_screen.dart 's/^/import "..\/widgets\/holiday_animations.dart";\n/'

t "holiday theme back in main" lib/main.dart 's/settingsService\.chosenCustomTheme;/settingsService.activeCustomTheme;/'
t "upstream slate surface back" lib/theme/mesh_theme.dart 's/static const bg = Color\(0xFF1A1320\);/static const bg = Color(0xFF0B1220);/'
t "upstream blue accent back" lib/theme/mesh_theme.dart 's/static const blue = Color\(0xFFFFB39B\);/static const blue = Color(0xFF0EA5E9);/'
t "light primary reverted" lib/theme/mesh_theme.dart 's/primary: Color\(0xFF36283D\),/primary: Color(0xFF2F6EA8),/'
t "ink sparkle back" lib/theme/mesh_theme.dart 's/InkRipple\.splashFactory/InkSparkle.splashFactory/'
t "font reverted to Inter" lib/theme/mesh_theme.dart "s/'IBM Plex Sans'/'Inter'/"
t "font family removed from pubspec" pubspec.yaml 's/    - family: IBM Plex Sans/    - family: Plex/'
t "font file unlisted" pubspec.yaml 's/assets\/fonts\/IBMPlexSans-SemiBold\.ttf/assets\/fonts\/Other.ttf/'
t "font licence not registered" lib/main.dart 's/registerPlexLicence\(\);//'
t "adaptive icon inset back" android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml 's/<foreground android:drawable="[^"]*"\/>/<foreground><inset android:drawable="\@drawable\/ic_launcher_foreground" android:inset="16%" \/><\/foreground>/'
t "monochrome layer removed" android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml 's/<monochrome[^>]*>//'
t "Android 12 splash removed" android/app/src/main/res/values-v31/styles.xml 's/windowSplashScreenBackground/windowSplashX/'
t "launch background white" android/app/src/main/res/drawable/launch_background.xml 's/\@drawable\/splash_icon/\@android:color\/white/'
t "iOS launch screen white" ios/Runner/Base.lproj/LaunchScreen.storyboard 's/red="0\.21176470588235294" green="0\.15686274509803921" blue="0\.23921568627450981"/red="1" green="1" blue="1"/'
t "web manifest theme colour reverted" web/manifest.json 's/"theme_color": "#36283D"/"theme_color": "#0B1220"/'
t "web theme-color reverted" web/index.html 's/content="#FBF8FB"/content="#F4F6F8"/'
_m() { printf '<vector/>' > android/app/src/main/res/drawable/ic_stat_notification.xml; }
MUT=_m regress "upstream notification icon vector back" android/app/src/main/res/drawable/ic_stat_notification.xml
_m() { printf 'x' >> android/app/src/main/res/drawable-xxxhdpi/ic_launcher_monochrome.png; }
MUT=_m regress "monochrome icon changed" android/app/src/main/res/drawable-xxxhdpi/ic_launcher_monochrome.png
_m() { rm -f assets/fonts/IBMPlexSans-OFL.txt; }
MUT=_m regress "font licence removed" assets/fonts/IBMPlexSans-OFL.txt
_m() { rm -f assets/fonts/IBMPlexSans-Medium.ttf; }
MUT=_m regress "font file removed" assets/fonts/IBMPlexSans-Medium.ttf

t "Meshkeep entry off the channels screen" lib/screens/channels_screen.dart 's/const MeshkeepEntry\(\),//'
t "Organiser card removed" lib/screens/channels_screen.dart 's/openMeshkeepOrganiser\(context\);//'
t "QR scanner hand-over removed" lib/screens/community_qr_scanner_screen.dart 's/meshkeepHandlesScan\(data\)/false/g'
t "depot Wi-Fi binder unregistered" android/app/src/main/kotlin/com/meshcore/meshcore_open/MainActivity.kt 's/m0lte\.meshkeep\.DepotWifiBinder\([^\n]*\n//'
t "appTitle reverted" lib/l10n/app_en.arb 's/"appTitle": "Meshkeep"/"appTitle": "MeshCore Open"/'
_m() { rm -f .github/workflows/meshkeep-web.yml; }
MUT=_m regress "meshkeep-web.yml removed" .github/workflows/meshkeep-web.yml
t "bridge dependency removed" pubspec.yaml 's/  flutter_rust_bridge: [^\n]*\n//'
t "bridge hooks dependency removed" pubspec.yaml 's/  flutter_rust_bridge_hooks: [^\n]*\n//'
t "core not loaded at start" lib/main.dart 's/await initMeshkeepCore\(\);//'
t "web page does not load the core" web/index.html 's/pkg\/meshkeep_bridge\.js/x.js/'
t "inline script in index.html" web/index.html 's/<script src="meshkeep_loader\.js"><\/script>/<script src="meshkeep_loader.js"><\/script><script>x()<\/script>/'
t "web CI does not build the core" .github/workflows/meshkeep-ci.yml 's/scripts\/meshkeep\/build-web-core\.sh/true/g'

# Mutations that add or corrupt files.
_m() { printf 'on:\n  pull_request:\n' > .github/workflows/new.yaml; }
MUT=_m regress "new upstream .yaml workflow on pull_request" .github/workflows/new.yaml
_m() { rm -f hook/build.dart; }
MUT=_m regress "build hook removed" hook/build.dart
_m() { printf 'x' >> assets/images/mesh-icon.png; }
MUT=_m regress "icon file changed" assets/images/mesh-icon.png
_m() { printf 'x' >> windows/runner/resources/app_icon.ico; }
MUT=_m regress "Windows icon changed" windows/runner/resources/app_icon.ico
_m() { cp "$tmp/lib/models/app_settings.dart" "$tmp/lib/widgets/gif_picker.dart"; }
MUT=_m regress "GIF picker file restored" lib/widgets/gif_picker.dart

echo "$failures failure(s)"
[ "$failures" = 0 ]
