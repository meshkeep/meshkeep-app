// Meshkeep: the meshkeep-core version this build uses, for the About screen
// and the export header. The app pins the core by commit in rust/Cargo.toml;
// when the core is tagged (meshkeep-spec#108) this becomes the tag name.

const String meshkeepCoreRev = '7c44f3cc4deeb045c1e3c196970c7260c6de8b3d';

const String meshkeepCoreVersion =
    'meshkeep-core ${meshkeepCoreRev.substring(0, 7)}';
