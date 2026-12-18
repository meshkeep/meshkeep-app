# TestFlight builds

The iOS app is Meshkeep, bundle ID `m0lte.meshkeep`. The `meshkeep-ios` workflow builds it, signs it with the org's App Store Connect API key and uploads it to TestFlight.

## Making a build

- Push a tag: `git tag fieldtest-v0.1.0 <sha> && git push origin fieldtest-v0.1.0`.
- Or run the workflow by hand from the Actions tab.

The version name comes from the tag (`fieldtest-vX.Y.Z` gives `X.Y.Z`; manual runs use `0.0.0`), not `pubspec.yaml`; the build number is the workflow run number. A tag run uploads the build, waits up to 30 minutes for App Store processing, then adds it to the external "Field test" group and submits it for beta app review. Manual runs sign and export only; they do not upload or submit.

If a run fails, its log says why. A missing secret is named in the first step.

## Testers

- Internal testers (up to 100): add them to the App Store Connect team first (Users and Access, any role that includes TestFlight), then add them to an internal group under TestFlight. They get each build as soon as it finishes processing, with no review.
- External testers: create an external group and enable its public link. The first build of each version needs Beta App Review before testers can install it, usually within a day. Later builds of the same version go straight out.

### Setting up external testing

Tag runs of `meshkeep-ios` do this automatically for the tag's version. To do it by hand, or to retry a version, run the `meshkeep-testflight-external` workflow with input `version` (for example `0.1.0`). The beta review contact comes from the org secrets `ASC_REVIEW_FIRST_NAME`, `ASC_REVIEW_LAST_NAME` and `ASC_REVIEW_PHONE` (phone with country code), so nothing personal is stored in the repo.

It waits up to 30 minutes, polling every minute, for the latest build of that version to finish processing. It creates the external group "Field test" with a public link, sets the beta app description, feedback email (app-support@tomfanning.name) and privacy policy (https://meshkeep.github.io/privacy.html), fills in the review details and notes, sets what to test, adds the latest processed build of that version to the group, submits it for beta app review and prints the public link. Rerunning is safe; it only changes what differs. It uses the same ASC secrets as `meshkeep-ios`, and the script is `scripts/meshkeep/testflight_external.py`.

Testers install with the TestFlight app and open the invitation or public link.
