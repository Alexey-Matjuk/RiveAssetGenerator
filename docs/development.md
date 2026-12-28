# Development and release

Requires Swift 6.2+, JDK 17+, and Gradle 8.14.1. Development uses the source
package and the pinned official Rive Runtime submodule.

```sh
git submodule update --init
python3 tools/check_rive_runtime.py
swift test
./Tests/Smoke/swiftpm-resources.sh
gradle -p gradle-plugin test validatePlugins
```

## Local distribution check

Build the host tool from a clean source checkout. For a Mac with Apple silicon:

```sh
stage="$(mktemp -d)"
swift build -c release --product rive-catalog
python3 tools/swiftpm_distribution.py host --host macos-aarch64 \
  --binary "$(swift build -c release --show-bin-path)/rive-catalog" --output "$stage/hosts"
python3 tools/swiftpm_distribution.py build --archives "$stage/hosts" \
  --output "$stage/kit" --version 0.0.0-local --test-host macos-aarch64
./Tests/Smoke/swiftpm-binary.sh "$stage/kit"
gradle -p gradle-plugin -PreleaseVersion=0.0.0-local \
  -PreleaseSourceCommit="$(git rev-parse HEAD)" -PreleaseSourceTree="$(git rev-parse 'HEAD^{tree}')" \
  -PcliArtifactsDir="$stage/hosts" -PcliHosts=macos-aarch64 \
  test validatePlugins publishAllPublicationsToLocalTestRepository
python3 tools/central_bundle.py --repository gradle-plugin/build/test-repository \
  --release "$stage/kit/package/RELEASE.json" --write-manifest "$stage/kit/MAVEN-SHA256SUMS"
./gradle-plugin/smoke/run.sh "file://$PWD/gradle-plugin/build/test-repository" 0.0.0-local
./gradle-plugin/smoke/kmp.sh "file://$PWD/gradle-plugin/build/test-repository" 0.0.0-local
```

With Android SDK 36 installed (`ANDROID_HOME` or `ANDROID_SDK_ROOT`), also run
`./gradle-plugin/smoke/android.sh "file://$PWD/gradle-plugin/build/test-repository" 0.0.0-local`.
The fixture compiles and checks APK resource packaging; it does not render.

## Release

The ordinary source history stays on `main`. Each release has two immutable
references: `source/<version>` for the reviewed source commit and
`<version>` for a small SwiftPM binary distribution commit. Neither contains
copies of the compiled host binaries.

1. Choose an unused semantic version. Run the read-only
   [release-artifacts workflow](../.github/workflows/release-artifacts.yml) on reviewed
   main. Download its release kit. All three host architectures must pass.
2. Verify the downloaded kit from the reviewed workflow, `RELEASE.json`, SHA-256 files, and source commit/tree. Create
   `source/<version>` at that exact source commit. Keep the kit's `package/`
   files unchanged; create a separate parentless distribution commit from
   that directory and push a new distribution branch so GitHub can target it.
3. For Maven Central, sign in to the [Central Portal](https://central.sonatype.com/)
   using GitHub and verify the namespace `io.github.alexey-matjuk`. Follow the
   [PGP key requirements](https://central.sonatype.org/publish/requirements/gpg/).
   Use the local signing key to prepare the Portal bundle:

   ```sh
   python3 tools/central_bundle.py --repository /path/to/release-kit/maven \
     --release /path/to/release-kit/package/RELEASE.json \
     --manifest /path/to/release-kit/MAVEN-SHA256SUMS \
     --key "$SIGNING_KEY_FINGERPRINT" --output central-upload.zip
   ```

   [Upload and validate the bundle](https://central.sonatype.org/publish/publish-portal-upload/).
   Confirm the namespace, version and all artifacts before publishing.
   The plugin marker is published together with the plugin and host CLI ZIPs;
   a separate Gradle Plugin Portal registration is optional.
4. Prepare a GitHub draft release for the new version, targeting the exact
   distribution commit. Attach every file in the kit's `assets/` directory
   and verify the asset checksums. Verify the tag target before making the
   release public. The published index and host ZIPs use the standard
   `releases/download/<version>/` URLs.
5. After both registries finish publishing, verify the source and distribution
   tags and run both remote consumer checks:

   ```sh
   ./Tests/Smoke/swiftpm-binary.sh https://github.com/Alexey-Matjuk/RiveAssetGenerator.git "$VERSION"
   ./gradle-plugin/smoke/run.sh https://repo.maven.apache.org/maven2 "$VERSION"
   ```
   Never overwrite an existing tag or version; a failed published release
   requires a new version.

Both distributions use identical verified host executable bytes. The release
kit records their SHA-256 hashes and exact source/runtime commits. Release
archives contain the project and upstream licenses; Linux archives also
include static SDK notices. No publishing credentials belong in the repo.

## Official Rive metadata reader

The host tool uses the [official Rive Runtime](https://github.com/rive-app/rive-runtime/tree/bf865e6df4cf57789504a84566627314322e210a)
as a pinned Git submodule. Its object reader and typed model decode authored
metadata without instantiating artboards, rendering, running scripts or
loading external assets. Only the platform-neutral core is compiled into the
host tool, never into the consuming app.

The three-file [metadata safety overlay](../tools/rive-metadata-safety.patch)
observes property presence and rejects malformed paths and duplicate authored
fields. Decoding uses the official binary reader; the upstream checkout is
untouched. Rive MIT and Skia notices are in [LICENSE.Rive](../LICENSE.Rive);
Linux static toolchain notices are in [LICENSE.StaticSDK](../LICENSE.StaticSDK).

For an upstream upgrade, review the submodule pin, patch and generated property
labels, regenerate the overlay with
`python3 tools/check_rive_runtime.py --sync-overlay`, and run the
[non-publishing native host CI](../.github/workflows/native-metadata.yml).
