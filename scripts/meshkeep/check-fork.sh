#!/usr/bin/env bash
# Checks that the deliberate Meshkeep changes survived an upstream merge.
# Run from the repo root. Exits non-zero and lists each failure.
# Not checked: Actions-settings disablement of deploy.yml and pages.yml, and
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
      if [ "$(printf '%s\n' "$body" | sed 's/[ \t]//g')" != "workflow_dispatch:" ] &&
         [ "$(printf '%s\n' "$body" | sed 's/[ \t]//g')" != "workflow_dispatch" ]; then
        bad "$f is not workflow_dispatch only"
      fi ;;
  esac
done
for f in meshkeep-ci meshkeep-ios meshkeep-upstream; do
  test -f ".github/workflows/$f.yml" || bad "$f.yml is missing"
done
has .github/workflows/meshkeep-ci.yml '! -path test/screens/copy_messages_test.dart' "copy_messages_test.dart exclusion missing"
has .github/workflows/meshkeep-ci.yml 'flutter build web' "web build missing"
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

# Rust core through flutter_rust_bridge (docs/meshkeep/bridge.md).
has pubspec.yaml '  flutter_rust_bridge: ' "flutter_rust_bridge dependency is gone"
has pubspec.yaml '  flutter_rust_bridge_hooks: ' "flutter_rust_bridge_hooks dependency is gone"
has hook/build.dart "cratePath: 'rust'" "build hook does not build rust/"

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
