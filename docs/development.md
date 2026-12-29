# Development & releases

## Local checks

The source build requires Swift 6.2+, Python 3, Git, JDK 17+, Gradle 8.14.1,
and an initialized Rive Runtime submodule. Clone with `--recurse-submodules`,
or initialize an existing checkout with `git submodule update --init`.

```sh
./tools/test.sh
./tools/check-distribution.sh build
```

[Source checks](../tools/test.sh) verify the runtime pin, Swift tests, target
resource discovery, and Gradle tests. [Distribution checks](../tools/check-distribution.sh)
build and stage a local-only host executable, then test an actual binary SwiftPM
consumer and a local Maven publication. The script prints the kit and Maven
directory paths; reuse them with the `local` mode. Local checks use the
verified host archive directly; `remote` exercises the published HTTPS
host ZIP and Maven registry. Both scripts accept `--offline` for cached
Gradle dependencies and `--help` for usage.
Add `--android` to the distribution check to include Android compilation and
APK resource packaging (Android SDK 36 required).

## CI

The [CI workflow](../.github/workflows/native-metadata.yml) selects its
validation scope automatically on pull requests and pushes to `main`.
The [change classifier](../tools/ci_change_scope.py) reads the Git diff using
the trusted base commit's classifier; missing or ambiguous history defaults
to full validation.

| Mode | When | Native hosts |
| --- | --- | --- |
| Fast | Only README/docs Markdown or allowlisted publication workflows, signing/publishing scripts and their offline tests | None |
| Standard | Generator, Swift/Kotlin, dependencies, build recipes, CI rules, unknown paths or mixed changes | macOS arm64, Linux x86_64 |
| Full | Manual CI or release artifact preparation | macOS arm64, macOS x86_64, Linux x86_64 |

Every CI run checks documentation links, Python tests and the classifier.
Fast validation also checks diff whitespace. The final required `CI` job
verifies that all selected checks succeeded. Release builds always use
reviewed source and do not reuse compiler caches.

Native validation can reuse a bounded Clang compilation cache. Each host and
debug/release configuration first proves a cache hit in a tiny SwiftPM fixture;
unsupported toolchains or failed cached builds use a fresh uncached build.
Cache identity includes the exact compiler/SDK, host, runtime gitlink and C++
build inputs. PRs and manual validation restore only; successful trusted main
pushes can save. Each entry is capped at 1.5 GiB, within GitHub's ordinary cache
eviction limit. No source build directory, credentials or release artifacts
are cached.

### Smoke tests

Each smoke test creates a disposable consumer with synthetic .riv fixtures.

| Test | Verifies |
| --- | --- |
| [SwiftPM resources](../Tests/Smoke/swiftpm-resources.sh) | Declared resources, generated source and incremental builds from the source package |
| [SwiftPM binary](../Tests/Smoke/swiftpm-binary.sh) | A consuming app compiles and runs against the staged or released binary plugin |
| [Gradle JVM](../gradle-plugin/smoke/run.sh) | Maven plugin resolution, generated Kotlin API, configuration cache and resource changes |
| [Gradle KMP](../gradle-plugin/smoke/kmp.sh) | Shared resource discovery and compiled multiplatform catalog |
| [Android](../gradle-plugin/smoke/android.sh) | Native raw/asset ownership, Compose compilation and APK packaging (no device rendering) |

## Release

Source history stays on `main`. A release has two immutable references:
`source/<version>` for the reviewed source commit and `<version>` for a
small SwiftPM package commit. Host binaries are release archives, not Git files.

1. Keep immutable releases enabled and the `main` and `source/*` protections
   active. As the repository owner, manually run
   [Build and Publish Release](../.github/workflows/build-and-publish-release.yml)
   on `main` with an unused stable version. All three host builds must pass
   before the exact assembled kit can be published. No publication is
   triggered by ordinary CI, and no Mac is required after the one-time Maven credential setup below.
2. To prepare and publish separately, run
   [Build Release Artifacts](../.github/workflows/release-artifacts.yml), then
   [Publish GitHub Release](../.github/workflows/publish-release.yml) with that
   successful build's version, run ID, and exact reviewed source SHA.
   Both publication paths verify the same kit, create or verify the exact
   protected source tag first, upload all eight assets to a draft at the exact
   thin commit, publish once, verify the immutable release and signed
   attestations, and remove the temporary release branch only after the stable
   tag is confirmed.
   If main's workflows have changed since a separate build, GitHub may require
   the owner to create the exact lightweight source tag using authorization
   with Workflows permission. No draft or release branch is created if that
   source tag cannot be created or verified. Rerun failed jobs if only the
   matching source tag exists (or no release refs exist); inspect any existing
   draft, stable tag, or temporary branch first. The publisher never replaces
   existing refs/releases and accepts a source tag only at the exact source.
3. Maven Central publication runs after GitHub release verification. Configure
   the `maven-central` GitHub environment to allow deployments only from `main`.
   Run [Configure Maven Signing Key](../.github/workflows/configure-maven-signing.yml)
   on `main` with a short-lived fine-grained token scoped to this repository
   (`Environments: write`) in the environment secret `MAVEN_SETUP_TOKEN`.
   It creates a dedicated PGP key, publishes and checks its public key, and
   stores the encrypted private key, passphrase and fingerprint in one
   `MAVEN_SIGNING_CREDENTIALS` secret. Select `rotate` to replace an existing
   signing key. After success, revoke the temporary token in GitHub settings.
   Existing release artifacts remain immutable.
   Set the environment secrets `MAVEN_CENTRAL_USERNAME` and
   `MAVEN_CENTRAL_PASSWORD` from the [Central Portal user token](https://central.sonatype.org/publish/generate-portal-token/);
   replace these secrets when that token expires. No credentials are workflow inputs.
   Never commit these values. The release job signs the exact verified kit and
   publishes via the Central Portal API. Ordinary CI does not use the secrets.
   To publish only Maven for an existing immutable GitHub release, run
   [Publish Maven Central](../.github/workflows/publish-maven.yml) with the
   version, successful build run ID and exact source SHA. If upload or
   validation fails, inspect the deployment in Central Portal before starting
   a new run; never re-upload a pending deployment. Already published matching
   artifacts are verified and skipped. A different or incomplete publication
   stops the workflow. The Maven plugin marker and host ZIPs are published together.
4. Once both distributions are published, verify with
   `./tools/check-distribution.sh remote <version>`. Never overwrite an
   existing tag or version.
5. Once the repository is public and has a working semantic-version release,
   submit its HTTPS `.git` URL to the [Swift Package Index](https://swiftpackageindex.com/add-a-package)
   if desired. Add its dynamic compatibility badges after indexing.

Both distributions use identical verified host executable bytes and record
SHA-256 hashes and exact source/runtime commits. Release archives retain
all required license notices. Publishing credentials never belong in the repo.

## Official Rive metadata reader

The host tool uses the [official Rive Runtime](https://github.com/rive-app/rive-runtime/tree/bf865e6df4cf57789504a84566627314322e210a)
as a pinned Git submodule. Its object reader and typed model decode authored
metadata without instantiating artboards, rendering, running scripts or
loading external assets. Only the platform-neutral core is compiled into the
host tool, never into the consuming app.

The official runtime is compiled unmodified from its pinned submodule. The
catalog reads typed objects directly; it does not patch the binary reader,
interpret bindings or replay transitions. Property type names come from the
pinned official generated headers. Rive MIT and Skia notices are in
[LICENSE.Rive](../LICENSE.Rive); Linux static toolchain notices are in
[LICENSE.StaticSDK](../LICENSE.StaticSDK).

For an upstream upgrade, review the submodule pin, update the pin check and
regenerate the property labels with
`python3 tools/check_rive_runtime.py --sync-labels`, then run the
[non-publishing native host CI](../.github/workflows/native-metadata.yml).
