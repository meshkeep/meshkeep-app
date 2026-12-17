# Web console release

The console is the app's web build, published at `https://meshkeep.github.io/console/` ([web console, hosting](https://github.com/meshkeep/meshkeep-spec/blob/main/docs/web-console.md#hosting)).

- `.github/workflows/meshkeep-web.yml` builds it on tags `fieldtest-vX.Y.Z` and on manual runs: the Rust core as WebAssembly, `flutter build web --release --no-web-resources-cdn --base-href /console/ --dart-define=MESHKEEP_CONSOLE=true`. The flag makes the app open on the Organiser section with the app and core version in a footer (`lib/meshkeep/organiser/console_home.dart`).
- `web/index.html` carries the Content-Security-Policy as a meta tag; `scripts/meshkeep/check-fork.sh` checks it is there. Only same-origin requests are allowed: nothing is fetched from another origin.
- The build is tested in headless Chrome (`scripts/meshkeep/web-smoke.cjs ... console`) against a plain static server with no policy header: the passphrase is set, the Organiser section and footer render, there is no request to another origin and no policy violation, a service worker scoped to `/console/` holds the build, and the console reopens offline.
- On a tag the job attaches `meshkeep-console-<tag>.tar.gz` (the `build/web` tree at the archive root) and `meshkeep-console-<tag>.tar.gz.sha256` to the GitHub Release. A manual run uploads the same files as the `meshkeep-console` workflow artifact and releases nothing.
- The website pins the tag and hash in its `console.lock` and deploys the archive with its own Pages workflow; a different hash fails its run.
