// Meshkeep: the meshkeep-core version this build uses, for the About screen
// and the export header. The app pins the core by commit in rust/Cargo.toml;
// when the core is tagged (meshkeep-spec#108) this becomes the tag name.

const String meshkeepCoreRev = '20b1c8ef8256d3fb6189df6ba2a18eea68181f43';

/// `meshkeep-core ` and the first 7 characters of [meshkeepCoreRev]; a test
/// keeps the two together.
const String meshkeepCoreVersion = 'meshkeep-core 20b1c8e';
