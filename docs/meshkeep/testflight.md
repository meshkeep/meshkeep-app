# TestFlight builds

The iOS app is Meshkeep, bundle ID `m0lte.meshkeep`. The `meshkeep-ios` workflow builds it, signs it with the org's App Store Connect API key and uploads it to TestFlight.

## Making a build

- Push a tag: `git tag fieldtest-v0.1.0 <sha> && git push origin fieldtest-v0.1.0`.
- Or run the workflow by hand from the Actions tab.

The version name comes from the tag (`fieldtest-vX.Y.Z` gives `X.Y.Z`; manual runs use `0.0.0`), not `pubspec.yaml`; the build number is the workflow run number. A green run means Apple has the build. It shows in App Store Connect under TestFlight as Processing for 10 to 30 minutes.

If a run fails, its log says why. A missing secret is named in the first step.

## Testers

- Internal testers (up to 100): add them to the App Store Connect team first (Users and Access, any role that includes TestFlight), then add them to an internal group under TestFlight. They get each build as soon as it finishes processing, with no review.
- External testers: create an external group and enable its public link. The first build of each version needs Beta App Review before testers can install it, usually within a day. Later builds of the same version go straight out.

Testers install with the TestFlight app and open the invitation or public link.
