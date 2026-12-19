// Meshkeep: the meshkeep-core version this build uses, for the About screen
// and the export header. The app pins the core by commit in rust/Cargo.toml;
// Cargo does not fetch tags for a git dependency, so this stays the short
// commit even when the pin is a core tag.

const String meshkeepCoreRev = '26b7dd2223ec47a3cd69d748706a6ad3717b7a38';

/// `meshkeep-core ` and the first 7 characters of [meshkeepCoreRev]; a test
/// keeps the two together.
const String meshkeepCoreVersion = 'meshkeep-core 26b7dd2';
