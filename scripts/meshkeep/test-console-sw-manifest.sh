#!/usr/bin/env bash
# Tests console-sw-manifest.sh: fallback fonts stay out of the precache list,
# the version still hashes the whole build, and the worker template is filled in.
set -eu
here=$(cd "$(dirname "$0")/../.." && pwd)
script="$here/scripts/meshkeep/console-sw-manifest.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0

fail_msg() { echo "FAIL $*"; fail=1; }

build() {
  rm -rf "$tmp/web"
  mkdir -p "$tmp/web/fallback-fonts/notosans/v37" "$tmp/web/canvaskit"
  cp "$here/web/console_sw.js" "$tmp/web/console_sw.js"
  printf '<html></html>\n' > "$tmp/web/index.html"
  printf 'shell\n' > "$tmp/web/main.dart.js"
  printf 'font\n' > "$tmp/web/fallback-fonts/notosans/v37/test.woff2"
  printf 'licence\n' > "$tmp/web/fallback-fonts/LICENSE.txt"
  printf 'engine\n' > "$tmp/web/canvaskit/canvaskit.js"
  printf 'map\n' > "$tmp/web/main.dart.js.map"
}

version() {
  sed -n "s/^const VERSION = '\([0-9a-f]\{16\}\)';/\1/p" "$tmp/web/console_sw.js"
}

build
"$script" "$tmp/web" >/dev/null
json=$(cat "$tmp/web/console_files.json")
case "$json" in *fallback-fonts*) fail_msg "precache list includes fallback fonts: $json" ;; esac
for f in index.html main.dart.js canvaskit/canvaskit.js; do
  printf '%s' "$json" | grep -qF "\"$f\"" || fail_msg "precache list misses $f: $json"
done
case "$json" in *main.dart.js.map*) fail_msg "precache list includes a map" ;; esac
first=$(version)
[ -n "$first" ] || fail_msg "worker version was not filled in"
grep -q '__CONSOLE_VERSION__' "$tmp/web/console_sw.js" && fail_msg "version placeholder left in worker"

# Changing a fallback font changes the worker version.
cp "$here/web/console_sw.js" "$tmp/web/console_sw.js"
printf 'other font\n' > "$tmp/web/fallback-fonts/notosans/v37/test.woff2"
"$script" "$tmp/web" >/dev/null
second=$(version)
[ -n "$second" ] || fail_msg "worker version was not filled in on the second run"
[ "$first" != "$second" ] || fail_msg "version did not change when a fallback font changed"

# Changing a precached file changes the worker version too.
cp "$here/web/console_sw.js" "$tmp/web/console_sw.js"
printf 'new shell\n' > "$tmp/web/main.dart.js"
"$script" "$tmp/web" >/dev/null
third=$(version)
[ "$second" != "$third" ] || fail_msg "version did not change when a shell file changed"

if [ "$fail" = 0 ]; then echo "ok: console-sw-manifest"; fi
exit "$fail"
