# Rust core bridge

The app calls the Meshkeep protocol core, written in Rust ([ADR 0015](https://github.com/meshkeep/meshkeep-spec/blob/main/docs/adr/0015-rust-core.md)), through [flutter_rust_bridge](https://github.com/fzyzcjy/flutter_rust_bridge) ([core interface](https://github.com/meshkeep/meshkeep-spec/blob/main/docs/core-interface.md#app-and-browser)).

## Layout

- `rust/`: the bridge crate `meshkeep_bridge`. `src/api/` is what Dart sees; `src/frb_generated.rs` is generated.
- `lib/meshkeep/bridge/`: the generated Dart. Do not edit it.
- `hook/build.dart`: a Dart build hook that builds `rust/` for the target being built and bundles the library (Flutter native assets). There is no per-platform glue in `android/`, `ios/`, `linux/` and so on.
- `rust/rust-toolchain.toml`: the exact Rust version and the targets. The hook needs rustup.
- `test/meshkeep/bridge_test.dart`: calls the core on the host VM. `integration_test/meshkeep_bridge_test.dart`: the same calls inside the Linux desktop app.

## Versions

- meshkeep-core: commit `a87b17f48f9c6dee26f84900e46bb164d11f2ff0` on main, with features `std` and `raptorq` (`rust/Cargo.toml`). Move to a tag once meshkeep-core tags releases.
- flutter_rust_bridge 2.13.0: the same version in `rust/Cargo.toml`, `pubspec.yaml` (both packages) and `FRB_VERSION` in `meshkeep-ci.yml`.

## What it exposes

A thin mapping of meshkeep-core: invites and region names, channel keys, record build, seal and open, the outbox and per-depot member sync (`Member`), the channel view (`ChannelView`), outbox records and snapshots and sync records for persistence. Every call is synchronous. Time is always an argument (`monoMs`, `unixS`); randomness comes from an `MkRng`, `MkRng.os()` in the app and `MkRng.seeded` in tests. Errors are thrown as `MkError` with the core's error name and a detail.

Nothing is routed between the core's machines in the bridge: until meshkeep-core has its `Node` facade and `meshkeep-api` crate, the caller passes an outbox `EpochConfirmed` to member sync, a sync `Deliver` to the view, and so on. When `meshkeep-api` lands, `rust/` depends on it instead and this surface follows the core interface.

## Changing the Rust API

After editing `rust/src/api/`, regenerate from the repo root with the codegen of the pinned version and `cargo-expand` installed:

```
flutter_rust_bridge_codegen generate --config-file rust/flutter_rust_bridge.yaml
```

Commit the result. CI regenerates and fails if the committed code differs.

## Updating meshkeep-core

Change `rev` in `rust/Cargo.toml` and the commit above, run `cargo update -p meshkeep-core` in `rust/`, then `cargo test` there. The vectors in `rust/tests/vectors` and `test/meshkeep/bridge_cases.dart` change only if the core's wire format does.

## Web

The web build compiles the generated web bindings but does not load the core yet (meshkeep-spec#81).
