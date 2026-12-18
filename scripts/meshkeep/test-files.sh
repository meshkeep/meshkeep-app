#!/usr/bin/env bash
# Lists the app test files meshkeep-ci runs, in sorted order, leaving out the
# paths in scripts/meshkeep/test-excludes.txt. Run from the repo root.
set -euo pipefail
cd "$(dirname "$0")/../.."
args=()
while IFS= read -r line || [ -n "$line" ]; do
  path=${line%%#*}
  path=$(printf '%s' "$path" | tr -d '[:space:]')
  [ -n "$path" ] || continue
  case "$path" in
    test/meshkeep/*)
      echo "refusing to exclude a Meshkeep test: $path" >&2
      exit 1
      ;;
  esac
  if [ ! -e "$path" ]; then
    echo "excluded test file does not exist: $path" >&2
    exit 1
  fi
  args+=(! -path "$path")
done < scripts/meshkeep/test-excludes.txt
find test -name '*_test.dart' "${args[@]}" | sort
