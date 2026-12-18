#!/usr/bin/env bash
# Builds the Rust core (rust/) for the browser into web/pkg/: the WebAssembly
# module and its JavaScript glue, which web/index.html loads. Run from anywhere;
# `flutter build web` then copies web/pkg into the build.
#
# Needs the pinned toolchain with the wasm32-unknown-unknown target
# (rust/rust-toolchain.toml) and wasm-bindgen-cli at the exact version in
# rust/Cargo.lock. wasm-opt is used when it is on the PATH.
set -euo pipefail
cd "$(dirname "$0")/../.."

want=$(grep -A1 '^name = "wasm-bindgen"$' rust/Cargo.lock | sed -n 's/^version = "\(.*\)"$/\1/p')
have=$(wasm-bindgen --version 2>/dev/null | awk '{print $2}' || true)
if [ -z "$want" ] || [ "$have" != "$want" ]; then
  echo "need wasm-bindgen-cli $want (have: ${have:-none}): cargo install wasm-bindgen-cli --version $want --locked" >&2
  exit 1
fi

# Size over speed for the browser; set here so the native builds keep the
# crate's own release profile.
export CARGO_PROFILE_RELEASE_OPT_LEVEL=s
export CARGO_PROFILE_RELEASE_LTO=true
export CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1
export CARGO_PROFILE_RELEASE_PANIC=abort

target_dir="${CARGO_TARGET_DIR:-$PWD/rust/target}"
# From rust/, so rustup picks the pinned toolchain (rust-toolchain.toml).
(cd rust && cargo build --locked --release --target wasm32-unknown-unknown --lib)

out=web/pkg
rm -rf "$out"
wasm-bindgen --target no-modules --no-typescript --out-dir "$out" --out-name meshkeep_bridge \
  "$target_dir/wasm32-unknown-unknown/release/meshkeep_bridge.wasm"

# A classic script's top-level `let` is not a property of the global object,
# and flutter_rust_bridge and the plan worker look the glue up there. Set it
# here so neither needs `new Function`, which a CSP without 'unsafe-eval'
# blocks. globalThis works in the page and in a worker.
printf '\nglobalThis.wasm_bindgen = wasm_bindgen;\n' >> "$out/meshkeep_bridge.js"

if command -v wasm-opt >/dev/null 2>&1; then
  wasm-opt -Os --all-features \
    "$out/meshkeep_bridge_bg.wasm" -o "$out/meshkeep_bridge_bg.wasm"
fi

ls -l "$out"
echo "gzip: $(gzip -9 -c "$out/meshkeep_bridge_bg.wasm" | wc -c) bytes"
