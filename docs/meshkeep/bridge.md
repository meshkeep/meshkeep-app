# Rust core bridge

The app calls the Meshkeep protocol core, written in Rust ([ADR 0015](https://github.com/meshkeep/meshkeep-spec/blob/main/docs/adr/0015-rust-core.md)), through [flutter_rust_bridge](https://github.com/fzyzcjy/flutter_rust_bridge) ([core interface](https://github.com/meshkeep/meshkeep-spec/blob/main/docs/core-interface.md#app-and-browser)).

## Layout

- `rust/`: the bridge crate `meshkeep_bridge`. `src/api/` is what Dart sees; `src/frb_generated.rs` is generated.
- `lib/meshkeep/bridge/`: the generated Dart. Do not edit it.
- `hook/build.dart`: a Dart build hook that builds `rust/` for the target being built and bundles the library (Flutter native assets). There is no per-platform glue in `android/`, `ios/`, `linux/` and so on.
- `rust/rust-toolchain.toml`: the exact Rust version and the targets. The hook needs rustup.
- `test/meshkeep/bridge_test.dart`: calls the core on the host VM. `integration_test/meshkeep_bridge_test.dart`: the same calls inside the Linux desktop app.

## Versions

- meshkeep-core: commit `6ee625d204f0ca010061f1d6d22f194190024c99` (tag `fieldtest-core-v15`), with features `std`, `raptorq` and `seal` (`rust/Cargo.toml`). Move to a tag once meshkeep-core tags releases ([release runbook](https://github.com/meshkeep/meshkeep-spec/blob/main/docs/release.md)): `rev` stays the full SHA of the tag's commit.
- flutter_rust_bridge 2.13.0: the same version in `rust/Cargo.toml`, `pubspec.yaml` (both packages) and `FRB_VERSION` in `meshkeep-ci.yml`.

## What it exposes

A thin mapping of meshkeep-core: invites and region names, channel keys, record build, seal and open, the channel view (`ChannelView`), and the core's member facade (`Member`). Every call is synchronous. Time is always an argument (`monoMs`, `unixS`); randomness comes from an `MkRng`, `MkRng.os()` in the app and `MkRng.seeded` in tests. Errors are thrown as `MkError` with the core's error name and a detail.

`Member` is the only surface for running a channel. It composes the outbox, member sync and the view, routes between them and owns durability ordering ([core interface, rules](https://github.com/meshkeep/meshkeep-spec/blob/main/docs/core-interface.md#rules)): `pollTransmit` gives nothing while an output waits or a `Persist` is unanswered, a failed write is retried and then reported as a storage fault, and a record of a newer format makes `start` refuse. Records are keyed `RecordKey { class, id }`. Nothing is routed in the bridge.

`Member.depotObservation(depot)` gives what the member has heard from a pinned depot (last announcement times, epoch, oldest held age, zero-hop, path known, last reply), in RAM only; the organiser's Health tab (`lib/meshkeep/organiser/health/`) reads it through `ChannelRunner`.

`testkit*` functions build what other stations send (a flood heard repeated, a depot announcement, a confirmed member sync record) for the app's tests. The app does not call them. `testkitDepot*` runs a real core depot with an in-memory store, which `test/meshkeep/e2e_test.dart` puts behind a fake mesh with two engines on one fake clock (the same cases run in Rust in `rust/tests/depot_e2e.rs`).

## Channel engine

`lib/meshkeep/engine/` runs one Meshkeep channel over a stock companion through the app's connection ([meshkeep-spec#84](https://github.com/meshkeep/meshkeep-spec/issues/84)):

- `PUSH_CODE_LOG_RX_DATA` frames go to `Member.onRx`, and `RESP_CODE_CHANNEL_DATA_RECV` frames of Meshkeep's data type from the channel's slot to `onChannelRecord`. `PUSH_CODE_RAW_DATA` is not used, a deviation from [meshkeep-spec#84](https://github.com/meshkeep/meshkeep-spec/issues/84) which listed it: the same packet arrives whole in `PUSH_CODE_LOG_RX_DATA`, which is what the core takes.
- Each connect puts the channel secret in a companion slot with `CMD_SET_CHANNEL`: the slot already holding it, else the lowest slot that answered empty. A slot that did not answer the read may hold someone's channel and is never written; with no slot left the engine reports `noSlot` and its one-line message. `companionConnected` is called once per connection.
- Outputs are handled in order. A `Heard`, `Queued` or `State` event is appended to the message history and made durable before it is passed on and before the next output is taken; a failed history write is retried (1 s, 10 s, 60 s, then every 10 minutes) and holds everything after it. Each record is written and acknowledged with `persistDone` only once durable. Then every packet `pollTransmit` releases goes out with `CMD_SEND_RAW_PACKET` while connected, if its raw length is at most `maxFrameSize - 2` (170 bytes); longer ones are dropped and counted in `txOversize`.
- At start the engine restores the records, replays the history into the view (`replayHeard`, `replayOwn`, last known states), then starts the core.
- `tick` runs at `nextDeadline` on an injected `EngineClock`. Sent comes only from the own flood heard repeated or a depot listing it.

### Storage

`ChannelStore` (`rust/src/api/store.rs`, over `rust/src/durable.rs`) keeps one channel's records and history in a directory, one per radio and channel. Dart cannot sync a directory, so this is done in Rust: a record is written to a temp file, synced, renamed, and the directory synced; a delete is followed by a directory sync; a directory created on the way is synced into its parent. On Apple platforms syncs use `F_FULLFSYNC`. Windows has no directory sync; NTFS journals renames. History is an append-only log of checked entries, each synced; it keeps the newest 1000 entries (`historyEntriesKept`), rewritten that way once the log holds 2000. On open, and before the next append after a failed one, the log is cut back durably to its last whole acknowledged entry, so nothing is ever appended after a torn one. The Rust tests stop a simulated filesystem at every step and check that every acknowledged write survives.

`ConnectorCompanionLink` adapts `MeshCoreConnector` and `BridgeRecordStore` wraps `ChannelStore`.

Tests: `test/meshkeep/engine_test.dart`, with a fake companion, a fake clock and the real core.

## Changing the Rust API

After editing `rust/src/api/`, regenerate from the repo root with the codegen of the pinned version and `cargo-expand` installed:

```
flutter_rust_bridge_codegen generate --config-file rust/flutter_rust_bridge.yaml
```

Commit the result. CI regenerates and fails if the committed code differs.

## Updating meshkeep-core

Change `rev` in `rust/Cargo.toml` and the commit above, run `cargo update -p meshkeep-core` in `rust/`, then `cargo test` there. The vectors in `rust/tests/vectors` and `test/meshkeep/bridge_cases.dart` change only if the core's wire format does; refresh `rust/tests/vectors/api.json` from the core's `vectors/v1.json` when the API vectors change. Then regenerate the bindings.

## Web

The web build runs the same core as WebAssembly ([meshkeep-spec#81](https://github.com/meshkeep/meshkeep-spec/issues/81)).

- `scripts/meshkeep/build-web-core.sh` builds `rust/` for `wasm32-unknown-unknown` (size profile, set in the script, not in `Cargo.toml`) and runs `wasm-bindgen --target no-modules` into `web/pkg/` (git-ignored). It needs the `wasm32-unknown-unknown` target (`rust/rust-toolchain.toml`) and `wasm-bindgen-cli` at the exact version in `rust/Cargo.lock`; it stops with the install command if that differs. Run it before `flutter build web`; Flutter copies `web/pkg/` into the build, so the service worker caches it too.
- `web/index.html` loads `pkg/meshkeep_bridge.js`. The script appends `globalThis.wasm_bindgen = wasm_bindgen;` to it: flutter_rust_bridge reads the glue from `globalThis`, and its own loader would do that with `new Function`, which a CSP without `'unsafe-eval'` blocks ([web console, hosting](https://github.com/meshkeep/meshkeep-spec/blob/main/docs/web-console.md#hosting)). `lib/meshkeep/bridge_init.dart` (`initMeshkeepCore`, called from `main`) starts the module itself on the web; only `'wasm-unsafe-eval'` is needed. Native builds load the library the build hook bundles, as before. Nothing is fetched from another origin.
- The browser has no filesystem: `ChannelStore` (`rust/src/api/store.rs`) throws `Storage` on the web. The web build uses `SealedSessionStore` and `SealedEventStore` ([web-vault.md](web-vault.md)). `MkRng.os()` uses `crypto.getRandomValues` (`getrandom` with `js` on wasm targets).
- The `seal` feature of meshkeep-core is enabled. `api/seal.rs` exposes `seal_plan` and `open_plan` (sync); both zero their passphrase and plaintext after use, and the core does the NFC normalisation. `testkit_seal_plan` takes an iteration count (100000 at least) for tests. It builds for `wasm32-unknown-unknown` at the pinned commit.
- Plan file seal and open run off the page's main thread in `web/meshkeep_plan_worker.js`, served from our own origin. The worker loads `pkg/meshkeep_bridge.js` and the wasm module itself and calls the raw wasm exports `plan_worker_seal` and `plan_worker_open` (`rust/src/plan_worker.rs`), which use the same core functions. This works under the console CSP (`script-src 'self' 'wasm-unsafe-eval'`); flutter_rust_bridge's own web worker pool uses blob workers and needs cross-origin isolation, so it is not used. The console vault's own passphrase check (`vault.dart`) is outside this issue and still runs on the main thread ([meshkeep-spec#252](https://github.com/meshkeep/meshkeep-spec/issues/252) covers plan files only).
- `lib/meshkeep/web/smoke_main.dart` is a web entry point of its own for the browser test: it starts the core, parses an invite, seals and opens a record, takes a random secret from the browser, opens a channel as a member on fixed times, and seals and opens a plan file through the worker. `scripts/meshkeep/web-smoke.cjs` serves its build under `/console/` with the console's CSP, opens it in headless Chrome (playwright-core), and fails on a failed check, a request to another origin, a CSP violation or a page error. CI job `web` in `meshkeep-ci.yml` runs both builds and the test.
- The wasm module is built without threads, which is enough because every bridge call is synchronous.

## Channel screens

`lib/meshkeep/ui/` is the field-test channel ([meshkeep-spec#99](https://github.com/meshkeep/meshkeep-spec/issues/99)). `MeshkeepSession` holds the one channel the app is in: it joins from an invite parsed by the core, refuses when `pickSlot` finds no free companion slot (nothing is sent), keeps the invite and the results log in the app support directory (`meshkeep/`), and starts the engine once the radio is ready. The slot is named `MK ` plus the event name, cut to 31 bytes, and cleared on leave. `MeshkeepHidden` keeps the slot out of the ordinary channel list.

- Scope: the engine is given the companion's flood scope as the invite's region key: the app's default region if set, else the radio's default scope, else none. The invite's own region is not used in the field test.
- Results log: `export/export_log.dart`. One CSV row per sent message, state change, received message, gap, gap filled, companion connect and disconnect, with a `# meshkeep-core <rev>` first line. No message text. "How received" is the core's receive source for that message: `live` (the flood heard on air), `depot`, or `companion_queue` (channel data from the companion). SNR and RSSI are those of the exact packet and only for `live`.
- Core version: `meshkeepCoreVersion` (`ui/core_version.dart`) is `meshkeep-core ` plus the first 7 characters of the pinned commit; a test checks it against `rust/Cargo.toml`. Cargo does not fetch tags for a git dependency, so it stays a short SHA even when the pin is a core tag ([release runbook](https://github.com/meshkeep/meshkeep-spec/blob/main/docs/release.md#versions)).
- Message order: `ui/message_order.dart` shows messages in sent-time order so a late depot arrival slots into place; a sender timestamp more than 24 h ahead of arrival falls back to arrival time.
- Upstream files touched: `lib/screens/channels_screen.dart` (the joined-channel row, the filtered list, and the "Join a Meshkeep channel" card in the Add Channel sheet), `lib/screens/community_qr_scanner_screen.dart` (hands a `MESHKEEP:` code to the join flow) and `lib/screens/about_screen.dart` (version line). The row at the top of the channels list shows only once joined; joining starts from the Add Channel sheet.

Tests: `test/meshkeep/ui_test.dart`.

## Depot provisioning

`lib/meshkeep/provision/` provisions a depot ([meshkeep-spec#88](https://github.com/meshkeep/meshkeep-spec/issues/88), [wire format, depot provisioning](https://github.com/meshkeep/meshkeep-spec/blob/main/docs/wire-format.md#8-depot-provisioning)). The one entry point is `provision.dart` (`openMeshkeepProvision`); the Add Channel sheet in `lib/screens/channels_screen.dart` opens it.

- `client.dart`: a loop around the core's `proto::client` `Exchange` (opaque `ProvExchange`, built by `ProvClient`): it writes each frame the exchange asks for and reports the 2 s timeout on the injected clock. Chunking, resend, restart after `BAD_SEQUENCE`, reply parsing and the repeater-build deframer (`ProvDeframer`) are the core's; passwords are wiped in Rust when an exchange is dropped, and the Dart copies are zeroed. `frames.dart`: names for ops and statuses, hex input. `provisioner.dart`: the flow (read every channel, reuse a pinned or left-over depot ID, else draw 4 bytes, send the record, check the digest, pin D in the reissued invite, end with `HELLO`). `controller.dart` and `provision_screen.dart`: the screen (password fields are cleared on every submit). `links.dart`: USB and Bluetooth.
- The record, its digest and `Invite.with_depot` come from the core (`rust/src/api/provision.rs`, which also mirrors the client).
- `Invite` carries the ESP-NOW channel. A channel other than 1 set from the screen goes into the reissued invite.
- `rust/src/api/test_depot.rs` wraps the core's `proto::Server` over a small node that holds records by the provisioning rules. Only tests use it.
- Links: USB opens its own port, so the app's radio connection is left alone; the stock `CMD_DEVICE_QUERY` tells a companion build (`DEVICE_INFO`) from a repeater build (`RESP_CODE_ERR`). Bluetooth uses the radio the app is connected to over Bluetooth (the system's passkey pairing makes the link trusted), at F = 64 because the MTU is not read. Native apps also reach an ESP32 depot over its Wi-Fi access point with the `/mk` WebSocket ([web interface, WebSocket](https://github.com/meshkeep/meshkeep-spec/blob/main/docs/web-interface.md#websocket)) and bind Android traffic to that network. The depot's TCP companion server is not used.
- Platforms: USB and Bluetooth on Android, Windows, macOS and Linux; iOS Bluetooth only, and says a repeater-built depot (no Bluetooth) needs Android or a computer. Native apps also offer Depot WiFi. The web build offers USB over Web Serial in Chromium and no Bluetooth or Depot WiFi; other browsers have neither. `DEPOT_RESET` is offered only when the depot reports the USB transport, behind a confirmation, and no `HELLO` follows it because the depot reboots.

Tests: `test/meshkeep/provision_test.dart`, on a fake clock against `TestDepot`.

## Radio client

`rust/src/api/radio.rs` mirrors the core's format 2 commands and events for the companion radio protocol ([companion protocol](https://github.com/meshkeep/meshkeep-spec/blob/main/docs/companion-protocol.md#commands-and-events-format-2)). `RadioCommand` and `RadioEvent` are owned, flat types: a kind enum plus optional fields, with only the fields of the kind set. `encodeCommand` encodes a command at a peer event version (`0x81` format 1 or `0x82` format 2); `decodeEvent` decodes format 1 or 2 and returns null for an unknown kind. The test vectors are the `api-*` entries of meshkeep-core's `vectors/v1.json` at the pinned tag, copied to `rust/tests/vectors/api.json`; `test/meshkeep/bridge_test.dart` checks every command and event against them.

The member ops from the core's protocol client are on `ProvClient` (`status`, `setClock`, `configureInvite`, `configureRemove`, `command`, `readEvents`), with `parseStatusReply` and `parseReadEventsReply` for their reply bodies. `RadioEventReader` wraps the core's `EventReader`: feed it each Meshkeep frame read from the radio and it yields the sequence and encoded event bytes once a complete event has arrived. `radioMayResend` is the core's resend rule for a `Send` whose `OK` was lost. All calls are synchronous; a timed-out `command` exchange reports `ProvFailure.lostReply` when the radio may have taken a non-idempotent command, and `configureInvite` and `configureRemove` report it when their last frame is lost. `ProvHelloReply.needsAppUpdate` mirrors the core's `HelloReply::needs_app_update` for S22.

## Invites

`lib/meshkeep/invite/` creates and reissues invites ([meshkeep-spec#85](https://github.com/meshkeep/meshkeep-spec/issues/85)); the organiser console ([#213](https://github.com/meshkeep/meshkeep-spec/issues/213)) reuses it.

- `invite_builder.dart`: pure functions over the bridge (`createInvite`, `reissueInvite`, `newSecretInvite`, `inviteWithDepot`, `inviteWithoutDepot`, `checkDraft`). Randomness is an `MkRng` argument and the clock a Unix-seconds argument. A reissue keeps the secret, name and region and raises the version by one; New secret is version 1 under a new secret.
- `invite_form.dart`: `InviteForm` (the form alone, for any pane). Region is generated by the core from the event name and editable; ESP-NOW channel 1 is the default and is not encoded.
- `invite_qr.dart`, `invite_share.dart`: the QR code at error correction M in alphanumeric mode (built from `QrCode` directly, since `QrImageView` picks byte mode), and the share view. The invite is a password: its text is hidden until asked for, never copied to the clipboard by the app, and goes only to the platform share sheet.

The Add Channel sheet's "Create an event invite" card is now the Organiser entry (below); the form and share screens are reached from there.

## Organiser

`lib/meshkeep/organiser/` is the Organiser section ([meshkeep-spec#213](https://github.com/meshkeep/meshkeep-spec/issues/213), [web console](https://github.com/meshkeep/meshkeep-spec/blob/main/docs/web-console.md#events), [ADR 0035](https://github.com/meshkeep/meshkeep-spec/blob/main/docs/adr/0035-organiser-console.md)). The one entry point is `organiser_entry.dart` (`openMeshkeepOrganiser`); the card in the Add Channel sheet of `lib/screens/channels_screen.dart` opens it, and that card replaces "Create an event invite" rather than adding a second upstream edit.

- `plan.dart`: `EventPlan` and `PlannedDepot`, JSON with `"format": 1` first; unknown fields are kept on a round trip. A depot's `areaPaths` are hex `path_len || path`. `lastVisit` is opaque JSON for #215 (provisioning writes `at` and `info`). `visitDue` marks a Provisioned depot whose area paths changed.
- `plan_ops.dart`: the actions as pure functions: create, reissue (pins only Provisioned depots), retire depot, New secret (old plan Replaced and read-only, copies labels, area paths and notes, depots back to Planned), add, edit and remove depots, record a provisioning visit. Randomness is an `MkRng`, the clock a Unix-seconds argument.
- `event_store.dart`: the `EventStore` interface (list, get, put, delete), `FileEventStore` (one file per plan under `meshkeep/plans/` in the app support directory, written then renamed) and `MemEventStore`. The web build uses the sealed store ([web-vault.md](web-vault.md)); plan files and the dashboard read and write through the interface and `EventPlan.toJson`.
- `plan_file.dart`, `plan_sealer.dart`, `plan_file_worker.dart`, `plan_file_worker_io.dart`, `plan_file_worker_web.dart`, `plan_file_ui.dart`, `plan_file_io.dart` (and `plan_file_save_io.dart` or `plan_file_save_web.dart`): sealed `.mkplan` export and import ([meshkeep-spec#214](https://github.com/meshkeep/meshkeep-spec/issues/214)). Export asks for the passphrase twice, seals the plan JSON through the core and hands the file to the share sheet, a save dialog or a browser download. Import opens the file and takes the plan in through `OrganiserController.importPlan`: a plan with the same channel secret is replaced after asking, refused when the file's invite version is lower, otherwise a new plan is added. The passphrase lives in a dialog's text controller only and is never stored or logged. The file name is the event name lower-cased, spaces to hyphens, anything outside `a-z0-9-` dropped. Seal and open run in a fresh isolate on native (`Isolate.run`) and in `web/meshkeep_plan_worker.js` on web, so PBKDF2 does not block the UI; tests replace `PlanSealer.sealNow`/`openNow` to lower the iteration count, and `test/meshkeep/plan_file_test.dart` checks the work runs off the calling isolate on native.
- `organiser_controller.dart`: plans in memory over a store. `organiser_screen.dart`: event list and detail, two panes from 900 dp wide. Create, reissue and New secret reuse `InviteForm`; Update invite also pastes or scans an invite whose only change is an added depot and takes it without questions; share reuses `InviteShareScreen`.
- Provisioning from a plan: `MeshkeepProvisionScreen` takes `initialInvite` and `initialPaths`; `ProvisionController` exposes `lastAdded` and `addCount`, and `openProvisionForPlan` reports each channel added back to the plan.

Tests: `test/meshkeep/organiser_test.dart` (fake clock, seeds 0x5eed0213 and 0x5eed0214), `test/meshkeep/add_sheet_test.dart`.
