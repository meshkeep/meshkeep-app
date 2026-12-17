#!/usr/bin/env bash
# Installs wasm-bindgen-cli at the version in rust/Cargo.lock into $1 (a directory
# put on PATH by the caller) after checking the download against the SHA-256
# recorded in scripts/meshkeep/wasm-bindgen.sha256 ("<version> <sha256>" lines).
# A new wasm-bindgen version needs its line added in the same change.
set -euo pipefail
cd "$(dirname "$0")/../.."
dest=${1:?usage: install-wasm-bindgen.sh <dir>}
v=$(grep -A1 '^name = "wasm-bindgen"$' rust/Cargo.lock | sed -n 's/^version = "\(.*\)"$/\1/p')
test -n "$v"
want=$(awk -v v="$v" '$1 == v {print $2}' scripts/meshkeep/wasm-bindgen.sha256)
[ -n "$want" ] || { echo "no recorded SHA-256 for wasm-bindgen $v in scripts/meshkeep/wasm-bindgen.sha256" >&2; exit 1; }
f=$(mktemp)
trap 'rm -f "$f"' EXIT
curl -sSfL -o "$f" "https://github.com/rustwasm/wasm-bindgen/releases/download/$v/wasm-bindgen-$v-x86_64-unknown-linux-musl.tar.gz"
got=$(sha256sum "$f" | cut -d' ' -f1)
[ "$got" = "$want" ] || { echo "wasm-bindgen $v: SHA-256 is $got, expected $want" >&2; exit 1; }
tar xzf "$f" -C "$dest"
echo "$dest/wasm-bindgen-$v-x86_64-unknown-linux-musl"
