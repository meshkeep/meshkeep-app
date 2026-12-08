#!/usr/bin/env bash
# Checks that the deliberate Meshkeep changes survived an upstream merge.
# Run from the repo root. Exits non-zero and lists each failure.
set -u
fail=0
bad() { echo "FAIL: $*"; fail=1; }

# Upstream workflows must only be manually triggered.
for f in .github/workflows/*.yml; do
  case "$f" in */meshkeep-*.yml) continue ;; esac
  if grep -Eq '^\s+(pull_request|pull_request_target|push|schedule|release|workflow_run):' "$f"; then
    bad "$f has an automatic trigger"
  fi
  grep -q 'workflow_dispatch' "$f" || bad "$f lacks workflow_dispatch"
done
for f in .github/workflows/meshkeep-*.yml; do
  if grep -Eq '^\s+(pull_request|pull_request_target|schedule):' "$f"; then
    bad "$f has a pull_request or schedule trigger"
  fi
done

# Name and identifiers.
grep -A1 -E 'CFBundle(Display)?Name' ios/Runner/Info.plist | grep -q '<string>Meshkeep</string>' || bad "iOS app name is not Meshkeep"
grep -q 'android:label="Meshkeep"' android/app/src/main/AndroidManifest.xml || bad "Android label is not Meshkeep"
grep -q '<title>Meshkeep</title>' web/index.html || bad "web title is not Meshkeep"
grep -q 'PRODUCT_BUNDLE_IDENTIFIER = m0lte.meshkeep;' ios/Runner.xcodeproj/project.pbxproj || bad "iOS bundle ID is not m0lte.meshkeep"
grep -A1 ITSAppUsesNonExemptEncryption ios/Runner/Info.plist | grep -q '<false/>' || bad "ITSAppUsesNonExemptEncryption is not false"

# Privacy.
grep -rqiI 'api\.giphy\.com\|giphy_api\|GIPHY_API_KEY' lib && bad "Giphy API use is back"
grep -rqiI 'affiliate' lib/screens/connect*.dart lib/screens/scanner*.dart 2>/dev/null && bad "affiliate banner is back on the connect screen"

# Meshkeep CI and the known-red test exclusion.
test -f .github/workflows/meshkeep-ci.yml || bad "meshkeep-ci.yml is missing"
test -f .github/workflows/meshkeep-ios.yml || bad "meshkeep-ios.yml is missing"
grep -q 'copy_messages_test.dart' .github/workflows/meshkeep-ci.yml || bad "copy_messages_test.dart exclusion is gone from meshkeep-ci.yml"
test -f docs/meshkeep/upstream.md || bad "docs/meshkeep/upstream.md is missing"

[ "$fail" = 0 ] && echo "ok: Meshkeep changes intact"
exit "$fail"
