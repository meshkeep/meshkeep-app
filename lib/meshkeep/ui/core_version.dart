// Meshkeep: the meshkeep-core version this build uses, for the About screen
// and the export header. The app pins the core by commit in rust/Cargo.toml;
// when the core is tagged (meshkeep-spec#108) this becomes the tag name.

const String meshkeepCoreRev = '804f42660f25ede390b8748f7456a0d7741ce09d';

/// `meshkeep-core ` and the first 7 characters of [meshkeepCoreRev]; a test
/// keeps the two together.
const String meshkeepCoreVersion = 'meshkeep-core 804f426';
