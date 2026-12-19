// Meshkeep: the meshkeep-core version this build uses, for the About screen
// and the export header. The app pins the core by commit in rust/Cargo.toml;
// Cargo does not fetch tags for a git dependency, so this stays the short
// commit even when the pin is a core tag.

const String meshkeepCoreRev = '34136fd51f83b8df869eaf629ad61aa46f52d570';

/// `meshkeep-core ` and the first 7 characters of [meshkeepCoreRev]; a test
/// keeps the two together.
const String meshkeepCoreVersion = 'meshkeep-core 34136fd';
