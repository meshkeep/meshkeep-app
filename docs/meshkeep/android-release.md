# Android release

The Android app is Meshkeep, application ID `m0lte.meshkeep`. The `meshkeep-android-release` workflow builds a release AAB and APK, signs them, attaches the APK to a GitHub Release and uploads the AAB to the Google Play internal testing track.

## Making a build

- Push a tag: `git tag -a fieldtest-v0.1.0 <sha> -m "Release notes here" && git push origin fieldtest-v0.1.0`. The tag also runs the iOS TestFlight build. The tag message becomes the GitHub Release notes and the Play release notes (first 500 characters, as en-US; make sure en-US is a language on the store listing, or it is the default). Use an annotated tag (`-a`) to give it a message.
- Or run the workflow by hand from the Actions tab. A manual run builds and keeps the files as a workflow artifact; it never makes a release or uploads to Play.

The version name comes from the tag (`fieldtest-vX.Y.Z` gives `X.Y.Z`; manual runs use `0.0.0`), not `pubspec.yaml`. The version code is the workflow run number, which only goes up. Play needs each upload to have a higher code than the last. The numbers restart if the workflow file is renamed or recreated, so keep the name. Re-running a tag run reuses its number, so Play refuses the upload if the first attempt got through; tag a new version instead.

Without the signing secrets the run builds an unsigned (debug-key) AAB and APK, keeps them as the `meshkeep-android-unsigned` artifact and logs a notice. Without `PLAY_SERVICE_ACCOUNT_JSON` it signs and releases but skips the Play upload, with a notice. Neither is a failure.

## Owner steps

1. Create the upload key (once, keep the file and passwords safe):

   ```
   keytool -genkeypair -v -keystore meshkeep-upload.jks -alias upload -keyalg RSA -keysize 2048 -validity 10000
   ```

2. In Play Console, open the `m0lte.meshkeep` app, Test and release, App integrity, and enrol in Play App Signing. Upload the first release signed with this key; Play then holds the app signing key and this one is only the upload key. If you already enrolled, register the new upload key under App signing, Upload key certificate.
3. Set these secrets at the meshkeep org (Settings, Secrets and variables, Actions), with access for `meshkeep-app`:
   - `ANDROID_UPLOAD_KEYSTORE_B64`: `base64 -w0 meshkeep-upload.jks`
   - `ANDROID_UPLOAD_KEYSTORE_PASSWORD`: the keystore password
   - `ANDROID_UPLOAD_KEY_ALIAS`: `upload` (or the alias you chose)
   - `ANDROID_UPLOAD_KEY_PASSWORD`: the key password
   - `PLAY_SERVICE_ACCOUNT_JSON`: the full JSON key of the service account in step 4
4. Create a Google Cloud service account, enable the Google Play Android Developer API in its project, and create a JSON key. In Play Console, Users and permissions, invite the service account's email and grant it access to the `m0lte.meshkeep` app only, with the release permissions (Release to testing tracks).
5. Under Testing, Internal testing, create the track and a tester list (emails or a Google Group). Testers opt in through the track's link.
6. If the app has never had a release, Play can reject the first API upload with "Only releases with status draft may be created on draft app". Upload the first AAB by hand from the Actions artifact, then tags work from then on.

To promote a build to closed testing, use Play Console, Internal testing, the release, Promote release, Closed testing. Production access for a new personal account needs a closed test with enough testers for a fixed period first.

Keep the keystore and passwords out of the repo. The workflow writes `android/key.properties` and the keystore on the runner only for the build and deletes them straight after; both are git-ignored.

The map tile key is compiled into the app by design (tiles are fetched on the phone), so anyone can extract it. Restrict it to the app in the Stadia dashboard (allowed domains or app identifiers) so it is useless elsewhere.
