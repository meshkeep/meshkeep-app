// Meshkeep: the meshkeep-core version this build uses, for the About screen
// and the export header. The app pins the core by commit in rust/Cargo.toml;
// when the core is tagged (meshkeep-spec#108) this becomes the tag name.

const String meshkeepCoreRev = '6123d9363ba8351f589d2da9d9f352152ecc56ea';

/// `meshkeep-core ` and the first 7 characters of [meshkeepCoreRev]; a test
/// keeps the two together.
const String meshkeepCoreVersion = 'meshkeep-core 6123d93';
