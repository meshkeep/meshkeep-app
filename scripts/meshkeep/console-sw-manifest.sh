#!/usr/bin/env bash
# After `flutter build web` for the console: lists the build's files in
# console_files.json and installs web/console_sw.js as flutter_service_worker.js
# (the name Flutter's bootstrap registers; its own worker only clears caches),
# with a version, the hash of those files, in place of the placeholder.
# Run from anywhere: console-sw-manifest.sh <build/web dir>.
set -euo pipefail
dir=${1:?usage: console-sw-manifest.sh <build/web dir>}
list=$(mktemp)
trap 'rm -f "$list"' EXIT
cd "$dir"
test -f console_sw.js
mv console_sw.js flutter_service_worker.js
find . -type f ! -name flutter_service_worker.js ! -name console_files.json ! -name '*.map' | sed 's|^\./||' | LC_ALL=C sort > "$list"
version=$(while read -r f; do sha256sum "$f"; done < "$list" | sha256sum | cut -c1-16)
awk 'BEGIN{printf "["} {printf "%s\"%s\"", (NR>1?",":""), $0} END{print "]"}' "$list" > console_files.json
sed -i "s/__CONSOLE_VERSION__/$version/" flutter_service_worker.js
grep -q "'$version'" flutter_service_worker.js
echo "console files: $(wc -l < "$list"), version $version"
