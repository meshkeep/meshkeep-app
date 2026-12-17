#!/usr/bin/env bash
# After `flutter build web` for the console: lists the build's files in
# console_files.json and puts a version, the hash of those files, into
# console_sw.js (registered by meshkeep_loader.js). The same worker is also
# written over flutter_service_worker.js, which Flutter's bootstrap registers
# in the same scope and which would otherwise replace it with one that does
# not cache.
# Run from anywhere: console-sw-manifest.sh <build/web dir>.
set -euo pipefail
dir=${1:?usage: console-sw-manifest.sh <build/web dir>}
list=$(mktemp)
trap 'rm -f "$list"' EXIT
cd "$dir"
test -f console_sw.js
find . -type f ! -name console_sw.js ! -name flutter_service_worker.js ! -name console_files.json ! -name '*.map' | sed 's|^\./||' | LC_ALL=C sort > "$list"
version=$(while read -r f; do sha256sum "$f"; done < "$list" | sha256sum | cut -c1-16)
awk 'BEGIN{printf "["} {printf "%s\"%s\"", (NR>1?",":""), $0} END{print "]"}' "$list" > console_files.json
sed -i "s/__CONSOLE_VERSION__/$version/" console_sw.js
grep -q "'$version'" console_sw.js
cp console_sw.js flutter_service_worker.js
echo "console files: $(wc -l < "$list"), version $version"
