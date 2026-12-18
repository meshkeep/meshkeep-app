#!/usr/bin/env bash
# Checks that the deliberate Meshkeep changes survived an upstream merge.
# Run from the repo root. Exits non-zero and lists each failure.
# Not checked: Actions-settings disablement of pages.yml, and
# the repository secrets. See docs/meshkeep/upstream.md.
set -u
fail=0
bad() { echo "FAIL: $*"; fail=1; }
# has FILE FIXED_STRING MESSAGE: the string must be in the file.
has() { grep -qF -- "$2" "$1" 2>/dev/null || bad "$3 ($1)"; }
# lacks FILE FIXED_STRING MESSAGE: the string must not be in the file.
lacks() { ! grep -qF -- "$2" "$1" 2>/dev/null || bad "$3 ($1)"; }

# The body of the top-level `on:` block, comments removed, one line each.
on_block() {
  awk '
    /^on:/ { inon = 1; sub(/^on:[ \t]*/, ""); if ($0 != "") print; next }
    inon && /^[^ \t#]/ { inon = 0 }
    inon { print }
  ' "$1" | sed 's/#.*//' | grep -v '^[ \t]*$'
}

# Workflows: upstream ones may only be manually triggered; ours never run on
# pull requests or a schedule.
for f in .github/workflows/*.yml .github/workflows/*.yaml; do
  [ -e "$f" ] || continue
  body=$(on_block "$f")
  [ -n "$body" ] || { bad "$f has no on: block"; continue; }
  case "$f" in
    */meshkeep-*)
      if printf '%s\n' "$body" | grep -Eq 'pull_request|schedule'; then
        bad "$f triggers on pull_request or schedule"
      fi ;;
    *)
      # Trigger names only (the first indent level); workflow_dispatch may carry inputs.
      keys=$(printf '%s\n' "$body" | grep -E '^ {0,2}["'"'"']?[A-Za-z_]' | sed "s/[ \t:\"']//g" | sort -u)
      [ -z "$keys" ] && keys=$(printf '%s\n' "$body" | sed 's/[ \t:]//g')
      if [ "$keys" != "workflow_dispatch" ]; then
        bad "$f is not workflow_dispatch only"
      fi ;;
  esac
done
for f in meshkeep-ci meshkeep-web meshkeep-ios meshkeep-android-release meshkeep-testflight-external meshkeep-upstream meshkeep-flake-audit; do
  test -f ".github/workflows/$f.yml" || bad "$f.yml is missing"
done
test -f scripts/meshkeep/test-excludes.txt || bad "scripts/meshkeep/test-excludes.txt is missing"
has scripts/meshkeep/test-excludes.txt 'test/screens/copy_messages_test.dart' "copy_messages_test.dart exclusion missing"
if grep -Eq '^[[:space:]]*test/meshkeep/' scripts/meshkeep/test-excludes.txt 2>/dev/null; then
  bad "test-excludes.txt excludes a Meshkeep test"
fi
has .github/workflows/meshkeep-ci.yml 'scripts/meshkeep/test-files.sh' "meshkeep-ci does not use test-files.sh"
has scripts/meshkeep/test-files.sh 'scripts/meshkeep/test-excludes.txt' "test-files.sh does not read test-excludes.txt"
has .github/workflows/meshkeep-flake-audit.yml 'scripts/meshkeep/test-files.sh' "flake audit does not use test-files.sh"
has .github/workflows/meshkeep-flake-audit.yml 'scripts/meshkeep/flake_failures.py' "flake audit does not collect failing test names"
has .github/workflows/meshkeep-ci.yml 'flutter build web' "web build missing"
# The flake audit workflow is manual only.
audit_on=$(on_block .github/workflows/meshkeep-flake-audit.yml | grep -E '^ {0,2}["'"'"']?[A-Za-z_]' | sed "s/[ \t:\"']//g" | sort -u)
[ "$audit_on" = "workflow_dispatch" ] || bad "meshkeep-flake-audit.yml is not workflow_dispatch only"
test -f docs/meshkeep/upstream.md || bad "docs/meshkeep/upstream.md is missing"

# App name on every platform.
has ios/Runner/Info.plist '<key>CFBundleDisplayName</key>' "CFBundleDisplayName missing"
if ! tr -d '\n\t ' < ios/Runner/Info.plist | grep -q '<key>CFBundleDisplayName</key><string>Meshkeep</string>'; then
  bad "iOS display name is not Meshkeep (ios/Runner/Info.plist)"
fi
if ! tr -d '\n\t ' < ios/Runner/Info.plist | grep -q '<key>CFBundleName</key><string>Meshkeep</string>'; then
  bad "iOS CFBundleName is not Meshkeep (ios/Runner/Info.plist)"
fi
has android/app/src/main/AndroidManifest.xml 'android:label="Meshkeep"' "Android label is not Meshkeep"
has web/index.html '<title>Meshkeep</title>' "web title is not Meshkeep"
has web/index.html "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; connect-src 'self'; object-src 'none'; base-uri 'self'" "web console Content-Security-Policy is missing"
has lib/main.dart 'meshkeepConsole' "the console entry flag is not wired into main.dart"
has web/manifest.json '"name": "Meshkeep"' "web manifest name is not Meshkeep"
has web/manifest.json '"short_name": "Meshkeep"' "web manifest short name is not Meshkeep"
has macos/Runner/Configs/AppInfo.xcconfig 'PRODUCT_NAME = Meshkeep' "macOS product name is not Meshkeep"
has windows/runner/main.cpp 'L"Meshkeep"' "Windows window title is not Meshkeep"
has windows/runner/Runner.rc '"FileDescription", "Meshkeep"' "Windows file description is not Meshkeep"
has linux/runner/my_application.cc 'gtk_window_set_title(window, "Meshkeep")' "Linux window title is not Meshkeep"
has linux/runner/my_application.cc 'gtk_header_bar_set_title(header_bar, "Meshkeep")' "Linux header title is not Meshkeep"

# iOS bundle ID: the three app configurations, and none left on upstream's.
pbx=ios/Runner.xcodeproj/project.pbxproj
n=$(grep -cF 'PRODUCT_BUNDLE_IDENTIFIER = m0lte.meshkeep;' "$pbx")
[ "$n" = 3 ] || bad "expected 3 Runner bundle IDs m0lte.meshkeep, found $n ($pbx)"
lacks "$pbx" 'PRODUCT_BUNDLE_IDENTIFIER = com.monitormx.meshcoreopen;' "a Runner bundle ID is back on upstream's"

# Android installed app ID (the namespace stays upstream's on purpose).
has android/app/build.gradle.kts 'applicationId = "m0lte.meshkeep"' "Android applicationId is not m0lte.meshkeep"
lacks android/app/build.gradle.kts 'applicationId = "com.meshcore.meshcore_open"' "Android applicationId is back on upstream's"

has macos/Runner/Configs/AppInfo.xcconfig 'PRODUCT_BUNDLE_IDENTIFIER = m0lte.meshkeep' "macOS bundle ID is not m0lte.meshkeep"

# Encryption declaration.
if ! tr -d '\n\t ' < ios/Runner/Info.plist | grep -q '<key>ITSAppUsesNonExemptEncryption</key><false/>'; then
  bad "ITSAppUsesNonExemptEncryption is not false (ios/Runner/Info.plist)"
fi

# Icon: committed files must match the recorded hashes.
sha256sum --quiet -c scripts/meshkeep/icons.sha256 2>&1 | sed 's/^/FAIL: icon: /' | grep . && fail=1

# Visual identity (meshkeep-spec docs/brand/app-identity.md): the default theme
# is Meshkeep's, no upstream icon or splash ships, the font is bundled.
has lib/main.dart 'settingsService.chosenCustomTheme;' "main.dart does not use the chosen theme (holiday themes would switch on)"
lacks lib/main.dart 'settingsService.activeCustomTheme' "main.dart uses the automatic holiday theme"
has lib/theme/mesh_theme.dart 'static const bg = Color(0xFF1A1320);' "dark surface is not Meshkeep plum"
has lib/theme/mesh_theme.dart 'static const lightBg = Color(0xFFFBF8FB);' "light surface is not Meshkeep's"
has lib/theme/mesh_theme.dart 'primary: Color(0xFF36283D),' "light primary is not plum"
has lib/theme/mesh_theme.dart 'primary: Color(0xFFFFB39B),' "dark primary is not peach"
has lib/theme/mesh_theme.dart 'static const meBorder = Color(0xFF8E6470);' "dark own-bubble colours are not Meshkeep's"
lacks lib/theme/mesh_theme.dart 'static const bg = Color(0xFF0B1220);' "upstream slate surface is back"
lacks lib/theme/mesh_theme.dart 'static const blue = Color(0xFF0EA5E9);' "upstream sky-blue accent is back"
lacks lib/theme/mesh_theme.dart 'InkSparkle' "upstream ink sparkle is back"
has lib/theme/mesh_theme.dart "static const sans = 'IBM Plex Sans';" "default font is not IBM Plex Sans"
has pubspec.yaml '    - family: IBM Plex Sans' "IBM Plex Sans is not declared in pubspec.yaml"
for w in Regular Italic Medium SemiBold; do
  has pubspec.yaml "assets/fonts/IBMPlexSans-$w.ttf" "IBM Plex Sans $w is not listed in pubspec.yaml"
  test -s "assets/fonts/IBMPlexSans-$w.ttf" || bad "IBM Plex Sans $w font file is missing (assets/fonts/IBMPlexSans-$w.ttf)"
done
has assets/fonts/IBMPlexSans-OFL.txt 'SIL OPEN FONT LICENSE Version 1.1' "IBM Plex Sans licence file is missing or not the OFL"
has lib/main.dart 'registerPlexLicence();' "IBM Plex Sans licence is not listed in the app's licences"
has lib/meshkeep/brand/font_licence.dart 'assets/fonts/IBMPlexSans-OFL.txt' "licence registration does not read the OFL file"
# Icons: every platform file is in icons.sha256 (checked above), and the old
# template pieces stay out.
for f in android/app/src/main/res/drawable-xxxhdpi/ic_launcher_monochrome.png \
  android/app/src/main/res/drawable-xxxhdpi/splash_icon.png \
  android/app/src/main/res/mipmap-xxxhdpi/ic_launcher_round.png \
  web/icons/apple-touch-icon.png windows/runner/resources/app_icon.ico; do
  grep -qF -- " $f" scripts/meshkeep/icons.sha256 || bad "icon is not recorded in icons.sha256 ($f)"
done
test ! -e android/app/src/main/res/drawable/ic_stat_notification.xml || bad "upstream notification icon vector is back (android/app/src/main/res/drawable/ic_stat_notification.xml)"
has android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml '<monochrome android:drawable="@drawable/ic_launcher_monochrome"/>' "adaptive icon has no monochrome layer"
lacks android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml '<inset' "adaptive icon foreground is inset again"
has android/app/src/main/res/values-v31/styles.xml 'windowSplashScreenBackground' "Android 12 splash is missing"
has android/app/src/main/res/values-night-v31/styles.xml 'windowSplashScreenBackground' "Android 12 night splash is missing"
has android/app/src/main/res/drawable/launch_background.xml '@drawable/splash_icon' "launch background has no mark"
has android/app/src/main/res/drawable-v21/launch_background.xml '@drawable/splash_icon' "launch background (v21) has no mark"
if ! tr -d '\n\t ' < ios/Runner/Base.lproj/LaunchScreen.storyboard | grep -q 'red="0.21176470588235294"green="0.15686274509803921"blue="0.23921568627450981"'; then
  bad "iOS launch screen is not plum (ios/Runner/Base.lproj/LaunchScreen.storyboard)"
fi
has web/manifest.json '"theme_color": "#36283D"' "web manifest theme colour is not plum"
has web/manifest.json '"background_color": "#36283D"' "web manifest background colour is not plum"
has web/index.html 'content="#FBF8FB"' "web light theme-color is not Meshkeep's"
has web/index.html 'content="#1A1320"' "web dark theme-color is not Meshkeep's"
has web/index.html 'background: #36283D;' "web loading background is not plum"

# Affiliate banner off the connect screen.
lacks lib/screens/connect_screen.dart 'GetNodeBanner' "affiliate banner is back on the connect screen"
lacks lib/screens/connect_screen.dart 'get_node_banner' "affiliate banner is imported on the connect screen"

# No third-party lookups: node banner DNS, network map prompt, section and upload.
test ! -e lib/services/node_banner_service.dart || bad "node banner service is back (lib/services/node_banner_service.dart)"
test ! -e lib/widgets/get_node_banner.dart || bad "node banner widget is back (lib/widgets/get_node_banner.dart)"
# Only the widget definitions may mention these; any other file in lib/ is a call site.
if grep -rqI 'maybeShowNetworkMapOptInDialog' lib --include='*.dart' --exclude=network_map_opt_in_dialog.dart; then bad "network map prompt is called from lib"; fi
if grep -rqI 'NetworkMapSettingsSection' lib --include='*.dart' --exclude=network_map_settings_section.dart; then bad "network map settings section is used in lib"; fi
if ! tr -d '\n\t ' < lib/main.dart | grep -qF 'NetworkMapUploadService(connector:connector,settings:appSettingsService,allowed:false,)'; then
  bad "network map upload service is not built with allowed: false (lib/main.dart)"
fi
has android/app/src/main/AndroidManifest.xml 'android.permission.ACCESS_FINE_LOCATION" android:maxSdkVersion="30"' "fine location is not limited to Android 11 and older"
has android/app/src/main/AndroidManifest.xml 'android.permission.ACCESS_COARSE_LOCATION" android:maxSdkVersion="30"' "coarse location is not limited to Android 11 and older"
has lib/helpers/message_url_image_helper.dart 'including for callers that skip the load setting' "ibb.co pages are fetched while link images are off"

# Privacy defaults.
has lib/models/app_settings.dart 'this.loadLinkImages = false,' "link images default is not off"
has lib/models/app_settings.dart "json['load_link_images'] as bool? ?? false" "stored link images fallback is not off"
has lib/widgets/gif_message.dart '_requested = MessageUrlImageHelper.loadLinkImages.value;' "received GIFs auto-load"
has lib/widgets/gif_message.dart 'bool _isLoading = false;' "received GIFs start loading"
test ! -e lib/widgets/gif_picker.dart || bad "GIF picker is back (lib/widgets/gif_picker.dart)"
if grep -rqI 'gif_picker' lib; then bad "GIF picker is referenced in lib"; fi
if grep -rqIiE 'api\.giphy\.com|giphy_api|GIPHY_API_KEY' lib --include='*.dart'; then bad "Giphy API key or call is back in lib"; fi
if grep -rqI '51bd0381-4685-4666-bae8-48940f6d77c0' lib; then bad "Stadia demo key is back in lib"; fi
has lib/models/app_settings.dart "'MESHKEEP_MAP_TILE_KEY'" "map tile key is not taken from MESHKEEP_MAP_TILE_KEY"
has lib/models/app_settings.dart 'return mapTileBuildKey;' "Stadia key is not the build key"

# Meshkeep hooks in upstream files (docs/meshkeep/upstream.md, Upstream files we change).
has lib/screens/channels_screen.dart 'const MeshkeepEntry(),' "Meshkeep entry is not on the channels screen"
has lib/screens/channels_screen.dart 'meshkeepVisibleChannels(connector.channels)' "Meshkeep channels are not hidden from the channels list"
has lib/screens/channels_screen.dart 'openMeshkeepJoin(context);' "Add Channel sheet does not offer joining a Meshkeep channel"
has lib/screens/channels_screen.dart 'openMeshkeepProvision(context);' "Add Channel sheet does not offer depot setup"
has lib/screens/channels_screen.dart 'openMeshkeepOrganiser(context);' "Add Channel sheet does not offer the Organiser"
has lib/screens/community_qr_scanner_screen.dart 'meshkeepHandlesScan(data)' "QR scanner does not hand Meshkeep invites to the join flow"
has lib/screens/about_screen.dart 'meshkeepCoreVersion' "About screen does not show the core version"
has lib/main.dart 'meshkeepVaultGate(child)' "web console vault gate is not wired into main.dart"
has lib/l10n/app_en.arb '"appTitle": "Meshkeep"' "appTitle is not Meshkeep"
has android/app/src/main/kotlin/com/meshcore/meshcore_open/MainActivity.kt 'm0lte.meshkeep.DepotWifiBinder(' "depot Wi-Fi channel is not registered in MainActivity"
has android/app/src/main/AndroidManifest.xml 'android:networkSecurityConfig="@xml/network_security_config"' "depot plain-text WebSocket is not allowed (network security config)"

# Rust core through flutter_rust_bridge (docs/meshkeep/bridge.md).
has pubspec.yaml '  flutter_rust_bridge: ' "flutter_rust_bridge dependency is gone"
has pubspec.yaml '  flutter_rust_bridge_hooks: ' "flutter_rust_bridge_hooks dependency is gone"
has hook/build.dart "cratePath: 'rust'" "build hook does not build rust/"
# Web: the core as WebAssembly (docs/meshkeep/bridge.md, Web).
has lib/main.dart 'await initMeshkeepCore();' "main.dart does not load the Rust core"
has web/index.html 'pkg/meshkeep_bridge.js' "web/index.html does not load the WebAssembly core"
has .github/workflows/meshkeep-ci.yml 'scripts/meshkeep/build-web-core.sh' "web CI does not build the WebAssembly core"
has web/index.html 'src="meshkeep_loader.js"' "web/index.html does not load meshkeep_loader.js"
# No inline script: the web console's CSP has no 'unsafe-inline' for scripts.
if grep -oE '<script[^>]*>' web/index.html | grep -vq 'src='; then bad "web/index.html has an inline script (CSP)"; fi
test -x scripts/meshkeep/build-web-core.sh || bad "scripts/meshkeep/build-web-core.sh is missing"

# No seasonal content: no bundled theme assets, no preset list, no entry points.
# The upstream holiday_* files stay in the tree unused; nothing else may use them.
if grep -qE '^[[:space:]]*-[[:space:]]+assets/(themes/.*)?[[:space:]]*$' pubspec.yaml; then bad "theme assets are bundled (pubspec.yaml)"; fi
lacks lib/models/custom_theme.dart 'holidayPresets' "holiday theme presets are back"
lacks lib/models/custom_theme.dart '_HolidayIcons' "holiday theme icons are back"
lacks lib/main.dart 'startDateWatch' "automatic holiday theme check is back in main.dart"
lacks lib/screens/app_settings_screen.dart 'olidayAnimations' "holiday animations toggle is back in settings"
lacks lib/screens/themes_screen.dart 'olidayAuto' "automatic holiday themes are back in the theme picker"
seasonal_refs=$(grep -rlIE 'holiday_triggers\.dart|holiday_animations\.dart|holiday_schedule\.dart|HolidayTrigger|startDateWatch|autoHoliday' lib --include='*.dart' \
  | grep -vxE 'lib/(helpers/holiday_triggers|widgets/holiday_animations|models/holiday_schedule|services/app_settings_service)\.dart' || true)
[ -z "$seasonal_refs" ] || bad "seasonal code is used outside its own files: $(echo $seasonal_refs)"

[ "$fail" = 0 ] && echo "ok: Meshkeep changes intact"
exit "$fail"
