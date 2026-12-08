// Meshkeep: builds the Rust core (rust/) as a native asset for the target
// being built. Needs rustup; the toolchain is pinned in
// rust/rust-toolchain.toml.
import 'package:flutter_rust_bridge_hooks/flutter_rust_bridge_hooks.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    await const FlutterRustBridgeNativeAssetsBuilder(
      assetName: 'meshkeep/bridge/frb_generated.io.dart',
      cratePath: 'rust',
    ).run(input: input, output: output);
  });
}
