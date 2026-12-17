#!/usr/bin/env bash
# After `flutter build web` for the console: lists the build's files in
# console_files.json and puts a version, the hash of those files, into
# console_sw.js (registered by meshkeep_loader.js, the only worker: web/flutter_bootstrap.js
# leaves Flutter's own out). Fallback fonts stay out of console_files.json so
# the worker caches each one on first use; the version hashes the whole build.
# Run from anywhere: console-sw-manifest.sh <build/web dir>.
set -euo pipefail
dir=${1:?usage: console-sw-manifest.sh <build/web dir>}
all=$(mktemp)
list=$(mktemp)
trap 'rm -f "$all" "$list"' EXIT
cd "$dir"
test -f console_sw.js
find . -type f ! -name console_sw.js ! -name flutter_service_worker.js ! -name console_files.json ! -name '*.map' | sed 's|^\./||' | LC_ALL=C sort > "$all"
version=$(while read -r f; do sha256sum "$f"; done < "$all" | sha256sum | cut -c1-16)
awk '!/^fallback-fonts\//' "$all" > "$list"
awk 'BEGIN{printf "["} {printf "%s\"%s\"", (NR>1?",":""), $0} END{print "]"}' "$list" > console_files.json
sed -i "s/__CONSOLE_VERSION__/$version/" console_sw.js
grep -q "'$version'" console_sw.js
echo "console files: $(wc -l < "$list"), version $version"
