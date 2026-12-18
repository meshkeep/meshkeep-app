// Meshkeep: the meshkeep-core version this build uses, for the About screen
// and the export header. The app pins the core by commit in rust/Cargo.toml;
// Cargo does not fetch tags for a git dependency, so this stays the short
// commit even when the pin is a core tag.

const String meshkeepCoreRev = 'f7cc509be215d9e67195bbaa9a21e833e989502f';

/// `meshkeep-core ` and the first 7 characters of [meshkeepCoreRev]; a test
/// keeps the two together.
const String meshkeepCoreVersion = 'meshkeep-core f7cc509';
