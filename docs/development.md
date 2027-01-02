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

The [CI workflow](../.github/workflows/native-metadata.yml) selects the
validation scope of ordinary pull requests automatically. The
[change classifier](../tools/ci_change_scope.py) reads the Git diff using
the trusted base commit's classifier; missing or ambiguous history defaults
to both platforms. A pull request from `release/*` into `main` always runs
both platforms, even for documentation-only changes. A push to `main`
runs full standard validation unless the exact release merge has verified
already-passing CI.

| Mode | When | Native hosts / app checks |
| --- | --- | --- |
| Fast | Only root README, example READMEs, docs Markdown, or allowlisted publication workflows, signing/publishing scripts and their offline tests | None |
| Apple | Only Apple runtime, iOS example/tests and Apple-only smoke tests | macOS arm64; native tests, Apple integration and iOS UI |
| Android | Only Kotlin libraries, Gradle plugin, Android example/tests and Android-only smoke tests | Linux x86_64; native host tests, Kotlin/Android integration and Android UI |
| Standard (both) | Common generator, metadata/native runtime, SwiftPM Core/plugin, shared dependencies/fixtures, CI rules, unknown paths, or mixed platform changes | macOS arm64 and Linux x86_64; both platform suites |
| Release PR | `release/*` → `main`, regardless of changes | macOS arm64 and Linux x86_64; both platform suites |
| Main push | No matching proof of passing release CI | macOS arm64 and Linux x86_64; both platform suites |
| Verified release merge | Main push with the exact fully validated release tree and base | None; required CI reports the previous complete run |
| Full | Manual CI | macOS arm64 and Linux x86_64; both platform suites plus source-backed SwiftPM consumers |

The classifier routes only explicitly platform-owned paths, never individual
tests. Shared files include the Swift CLI, C++ runtime, Package.swift, the
SwiftPM metadata-only product/plugin (also used on Linux), and the generated
fixture script used by both Apple and Android smoke tests. A change of file
type/mode, symlink, malformed diff, unknown path, or release administration
mixed with platform code requires Standard validation. Docs alongside
platform code do not broaden the selected platform. Both old and new sides
of a rename are classified.

Every non-reused CI run checks tracked relative Markdown links (not external
links), Python tests for the CI/release tools, and the classifier. Fast also
checks diff whitespace. The tests execute the actual workflow scope shell and
gate using temporary Git histories for Fast, Apple, Android, shared, release
and manual changes.

Each selected host runs two independent validation jobs in parallel, using the
same [reusable native workflow](../.github/workflows/native-validation.yml).
The debug lane builds and tests the generator, verifies SwiftPM consumers and,
on macOS, runs Apple SDK integration and iOS UI tests from the locally built
test bundle. The release lane independently builds and exercises the release
host executable, then runs its Kotlin/Gradle consumer checks (including Android
packaging and UI on Linux). No binary, simulator state or local Maven repository
is shared between the runners. Within each lane, dependent steps run in order
and consume the artifacts built there. Only full/manual validation runs the
macOS Gradle consumer; Apple-only validation still checks the release executable.

The final required `CI` job waits for all four named results. It validates the
exact selected host plan and requires every selected debug/release job to pass
and every unselected job to be explicitly skipped. Cancellation, failure,
incomplete results and unexpected skips never pass. The only reuse exception
is a verified release merge to `main`: the gate requires all four jobs to be
explicitly skipped in the new run and links to the earlier fully passing run. The final Markdown table
and log lines always list these four lanes in the same order (Apple debug,
Apple release, Linux debug, Linux release), regardless of which job finished
first; each lane's stage report also follows a fixed order. The platform jobs
have independent log streams; GitHub may display live jobs as they finish.

Each selected runner writes a concise GitHub Actions Job Summary identifying
the platform, lane and failed stage, distinguishing verified toolchain transfer
interruptions from validation stages and unclassified causes. A recovered
Swift transfer retry is a warning, not a failed test converted to success.
If the runner can finish its reporting step, UI failures include instructions
for finding the seven-day diagnostic artifact and the precise job log.
For a runner that disappears before reporting, the final gate still reports
incomplete/cancelled validation and links to the run. No raw step output or
credentials are copied into the summary. Android consumer builds include
Gradle stack traces in the job log for underlying packaging and compiler errors.

The successful full standard release PR gate records a small immutable
Actions artifact containing the actual tested merge tree, base and head
commits, PR and run/attempt identity. On a push to `main`,
[release CI proof verification](../tools/ci_release_proof.py) checks the
merged same-repository release PR, the exact CI workflow, its completed
successful run and all six successful jobs, the artifact digest and its
contents. The recorded base must equal the pre-push main commit, and the
recorded Git tree must equal the pushed tree (including workflow files,
submodule references and modes). Merge and squash commits may have different
commit SHAs without changing their trees. Missing, expired, invalid or
unavailable evidence, a newer base, or any differing tree results in full
standard CI, not a skipped or failed verification gate. Manual CI always
runs fully and never uses this proof. Real release publication is not used
to test the routing: disposable local Git repositories and mocked GitHub
responses cover both the reuse and full-fallback paths.

Release artifact preparation remains an independent comprehensive two-host
build and consumer/package validation, with no classifier or compiler cache.
Publish only after the release PR's complete CI and either verified reuse or
full standard CI on the merged main commit. Full manual CI remains available
when additional source-backed SwiftPM validation is needed.

The pinned Swift toolchain setup validates the exact requested version.
A verified transient Swift download failure can retry setup once; the
pinned setup action checksum and Linux signing-key validation still apply.
This infrastructure retry does not repeat compilation or tests, and never
accepts checksum/signature mismatches or other non-transfer errors.

CI uses the native SwiftPM backend for cached compilation (the default backend
does not honor the compiler wrapper), but tests consumer resources with the
default backend and the freshly built host executable. This preserves actual
asset-catalog compilation on macOS. Full manual validation also exercises
the original source-backed SwiftPM consumer. Linux native test discovery still
requires Swift index data; CI enables it for the Swift compiler only, leaving
C/C++ compiler indexing disabled for object-cache compatibility.

Native validation uses the SwiftPM native build backend to reuse compiled
C/C++ objects through ccache when a
fresh-build probe proves the pinned toolchain supports it. SwiftPM still
rebuilds changed sources and links and tests a fresh executable. The cache key
includes the runtime gitlink, build recipe, compiler/SDK and host/configuration,
not the generator commit. A missing or unsupported cache simply compiles from
source; a cached build failure retries once without caching. Each cache is
limited to 1 GiB (with a 1.5 GiB save guard). CI logs object hits, misses and
elapsed build time.

[GitHub's cache access rules](https://docs.github.com/en/actions/reference/workflows-and-actions/dependency-caching)
allow the default-branch cache to be restored by all branches and PRs with
the same compatible key; PRs can also restore their target base branch's cache.
GitHub deliberately isolates caches created by a PR to that PR's merge ref.
Successful trusted main pushes that execute native validation save to the
shared default-branch cache. A verified release merge does not launch extra
native runners solely to seed caches; the existing manual warmer can seed
the default branch if its compiler cache is cold.
The [cache warming workflow](../.github/workflows/warm-compiler-cache.yml)
also seeds trusted `release/*` base branches on push, so PRs against a
release branch can share its cache without re-running the full UI suite
after every merge. A maintainer can run it manually on main or a release
base when needed. It checks the exact cache key and skips redundant native
compilation only on a verified restore hit (or if the optional cache probe
cannot support warming). A miss builds/tests the debug generator or builds
and exercises the release executable before saving. The cache report
distinguishes restored, save-completed and not-seeded; it is not a CI gate.
Normal CI always builds/tests even on a cache hit.

The Linux key uses a stable distro/machine/libc ABI identity rather than
the hosted VM's kernel release (which differs across cloud providers even for
the same image). It still includes the exact runner image and toolchain,
SDK checksum, configuration, manifest/runtime gitlink, and compilation
recipe. ccache also checks compiler contents and individual compilation
inputs. macOS retains its exact platform and Xcode/SDK identity.
The v2 key is intentionally new, so its first cache fill is cold.
Each lane logs its fingerprint and actual hits/misses. No cross-host or
cross-configuration restore keys are used.

Owner PRs from this repository can save in their isolated PR merge ref for a
repeat-run benchmark, without writing a shared base cache. Forks and ordinary
manual validation restore only. Only push/manual events on main or a
release base can run the cache-only mode; it never checks out PR code from
a privileged base-ref event. No Swift build directory, credentials or public
release artifacts are cached. Cache warming's four lane outcomes are reported
in the same fixed order as CI.

### Test matrix

Consumer smoke tests use disposable consumers and synthetic .riv fixtures.
Example UI tests exercise the real authored Rive samples. The two supported
generator hosts are macOS arm64 (Apple Silicon) and Linux x86_64 (Intel/AMD).
Hosted CI treats project-owned Swift compiler warnings as errors for debug and
release builds, generated consumers, plugin compilation and positive Apple SDK
compile checks. Function-body and expression type-check diagnostics use 150 ms
for production and example code, and 300 ms for unit, integration and UI test
targets. All project-owned Swift compiler warnings remain errors in both cases.
A frontend timing failure is not retried
through the optional object-cache fallback. The current Apple dependency is a pinned
binary XCFramework. C/C++ and Gradle warnings retain their existing behavior.
The resource smoke proves its intentional unhandled-file diagnostics in a
separate build before excluding only those files in the disposable strict
fixture. Intentionally failing compiler checks retain their original diagnostics.
The policy is CI-only and is not part of the published SwiftPM manifest or
normal consumer builds.

| Test group | macOS arm64 | Linux x86_64 | Verifies |
| --- | :---: | :---: | --- |
| CI tools and documentation | — | ✓ (non-reused runs) | Python tests for scope, gate, cache, toolchain setup, release packaging and publication; tracked relative Markdown links |
| Generator unit tests | ✓ | ✓ | Swift Testing: metadata reader, typed source emitters, CLI |
| [SwiftPM resources](../Tests/Smoke/swiftpm-resources.sh) | ✓ | ✓ | Swift Testing checks metadata and resource ownership in a real generated consumer; incremental plugin builds use the freshly built executable; manual CI also tests source-backed SwiftPM |
| Release-mode generator | ✓ | ✓ | Build and run the CLI and validate host architecture, size and dynamic dependencies (static Linux binary) |
| [Apple bindings](../Tests/Smoke/apple-bindings.sh) | ✓ | — | 13 Swift Testing cases for binding channels, native Trigger and isolated resources; positive/negative compiler checks against the pinned SDK |
| [Apple target compilation](../Tests/Smoke/apple-platforms.sh) | ✓ | — | iOS, macOS, tvOS, visionOS and Mac Catalyst API availability at their deployment floors; device and simulator SDK slices where applicable |
| [iOS example](../Tests/Smoke/ios-example.sh) | ✓ | — | Build the example/test bundle, then require four Swift Testing UI cases covering SwiftUI Binding, Observation, UIKit and layout |
| Kotlin and Gradle unit tests | — | ✓ | Kotlin Core, Android Runtime and Gradle plugin tests; plugin validation |
| [Gradle macOS host](../gradle-plugin/smoke/run.sh) | ✓ (full/manual) | — | Resolve the local Maven plugin marker and exact staged ARM release CLI archive, generate and compile/run a portable Kotlin/JVM consumer without Android SDK |
| [Gradle JVM](../gradle-plugin/smoke/run.sh) and [KMP](../gradle-plugin/smoke/kmp.sh) | — | ✓ | Local Maven plugin resolution, Kotlin generation, resource discovery, compilation and configuration-cache reuse |
| [Android Compose](../gradle-plugin/smoke/android.sh) | — | ✓ | Raw/asset ownership, typed API compilation, binding checks and APK packaging |
| Android example package | — | ✓ | Build the debug APK and verify the exact Rive sample bytes and notice |
| [Android example UI](../gradle-plugin/smoke/android-ui.sh) | — | ✓ | Three real instrumentation cases: initial/two-way binding and independent playback, natural sizing and Trigger delivery on a hosted API 36 emulator |
| [SwiftPM binary](../Tests/Smoke/swiftpm-binary.sh) | Release / local | Release / local | Compile, launch and run a Swift Testing catalog assertion against the staged or published binary plugin |

The Apple SDK compilation checks are not UI executions on each target OS.
The release artifact workflow additionally stages both host binaries and
verifies the complete SwiftPM distribution and matching Maven package inventory.

The hosted Apple validation uses the ARM-only `xcode-27` image and selects
Xcode 27.3 explicitly for Swift Testing UI support, independently of the
application/library deployment floors. The iOS example builds for testing
once, then selects an ordinary iPhone on standard iOS 27.3 (or standard 27.2
when 27.3 is unavailable), waits for boot readiness and runs all four UI cases
without rebuilding. CI verifies that automatic system screen capture is off
and each case’s explicit PNG attachments are retained on failure. The result
bundle is checked for the exact named passing cases; missing/failed/skipped tests
(including a missing Metal device) do not count as a pass. Failed result bundles
and their explicit diagnostic attachments are retained for seven days. The independent
layout probe does not require Metal and checks both SwiftUI geometry and
UIKit intrinsic size.

Compiler-positive and compiler-negative probes invoke real builds and
typechecks from the shell: valid API usage must typecheck, while invalid usage
(e.g. a wrong SwiftUI Binding or Observation model value type, or a property
key owned by another asset) must produce a nonzero compiler exit and the
expected diagnostic. Code that
must not compile cannot be a runtime Swift Testing case. The cache capability
probe likewise runs a standalone
C++/Swift executable twice (including the static Linux SDK) and verifies
real cache misses/hits; it is not a unit test.
The Android UI check discovers the hosted runner's SDK tools (even if they
are not on PATH), provisions missing official tools and an API 36 image, and
verifies KVM before expensive release-mode native compilation on the Android
lane. It later boots a disposable
API 36 x86_64 AOSP emulator on that same runner using Google's supported
[`swangle` graphics mode](https://developer.android.com/studio/run/emulator-acceleration)
(SwiftShader with ANGLE), installs the example and its instrumentation test APK,
and retains per-test screenshots, sampled pixel diagnostics and logs for seven
days. Before instrumentation, it requires stable launcher window focus and may
recover only a verified launcher3 ANR once on the disposable emulator; unresolved
readiness or any failing test still fails CI. The AOSP image omits unused Google
Play services and passed all three unchanged tests in a same-APK comparison at
the same API and viewport.
This graphics mode was selected by actual hosted rendering comparisons; direct and
deprecated indirect SwiftShader both produced blank Rive scenes in the stock
SDK and generated adapter on the tested runner. Neither UI suite requires a
personal Mac or phone; emulator/simulator results are not physical-device claims.

## Release

Source history stays on `main`. A release has two immutable references:
`source/<version>` for the reviewed source commit and `<version>` for a
small SwiftPM package commit. Host binaries are release archives, not Git files.
Both distributions use identical verified host executable bytes and record
SHA-256 hashes and exact source/runtime commits. Release archives retain
all required license notices.

### Release Workflows

Keep immutable releases enabled and the `main` and `source/*` protections
active. The repository owner runs these workflows on protected `main`:

| Workflow | Inputs | Purpose |
| --- | --- | --- |
| [Build and Publish Release](../.github/workflows/build-and-publish-release.yml) | Unused stable version | Build, publish to GitHub, verify, then publish to Maven Central |
| [Build Release Artifacts](../.github/workflows/release-artifacts.yml) | Unused stable version | Build and assemble a release kit without publishing |
| [Publish GitHub Release](../.github/workflows/publish-release.yml) | Version, successful build run ID, exact source SHA | Publish and verify a prepared SwiftPM release |
| [Publish Maven Central](../.github/workflows/publish-maven.yml) | Version, verified release kit run ID, exact source SHA; confirmation for Maven-only recovery | Publish the matching Maven artifacts for an existing immutable GitHub release |
| [Configure Maven Signing Key](../.github/workflows/configure-maven-signing.yml) | `initialize` or `rotate` | Set up or replace Maven signing credentials |
| Check Maven Signing Key | None (weekly or manual) | Open a reminder issue before the signing key expires |

Use **Build and Publish Release** for new versions after configuring Maven
credentials below. Both host builds must pass before publication.
Ordinary CI never publishes releases or uses the publishing credentials.
The hosted workflows do not require a local Mac. Android SDK 36 is required for the compiled Kotlin runtime AAR release staging (provided by hosted Linux Actions).

For separate GitHub publication, use the successful build's run ID and exact
reviewed source SHA, not the current main SHA. Both GitHub publication paths
verify the same kit, create or verify the exact protected source tag first,
upload all verified assets to a draft at the exact thin commit, publish once,
verify the immutable release and signed attestations, then remove the
temporary release branch only after confirming the stable tag.

If main's workflows have changed since a separate build, GitHub may require
the owner to create the exact lightweight source tag with authorization that
has Workflows permission. No draft or release branch is created if that tag
cannot be created or verified. Rerun failed GitHub publication jobs only if no
release refs exist or only the matching source tag exists; inspect any existing
draft, stable tag, or temporary branch first. The publisher never replaces
existing refs or releases and accepts a source tag only at the exact source.

For Maven-only recovery, use the original release kit run ID, version and
source SHA with **Publish Maven Central** while the release kit is available.
A failed combined run is eligible only when both host builds, assembly,
GitHub publication and its verification succeeded, and only Maven publication
failed. Confirm that no Central deployment is pending before dispatching,
using `confirm_no_pending_deployment` for this case. Never re-run the combined
workflow against an existing immutable release. It validates the immutable GitHub release, signs the exact verified kit,
publishes the plugin marker, implementation, host ZIPs, matching Kotlin core/JVM modules and Android runtime AAR together (0.2+), and verifies the public
artifacts. Already published matching artifacts are verified and skipped; a
different or incomplete publication stops the workflow. If upload or
validation fails, inspect the [Central Portal deployments](https://central.sonatype.com/publishing/deployments)
before starting a new run. Never re-upload a pending deployment.

After both distributions are published, verify with
`./tools/check-distribution.sh remote <version>`. Never overwrite an existing
tag or version. The [Swift Package Index](https://swiftpackageindex.com/add-a-package)
is a catalog: submit the repository once, and it discovers subsequent tags.

### Maven Central Token

In GitHub **Settings → Environments → maven-central**, restrict deployment to
`main` only. Generate a [Central Portal user token](https://central.sonatype.org/publish/generate-portal-token/)
and save its username and password as environment secrets
`MAVEN_CENTRAL_USERNAME` and `MAVEN_CENTRAL_PASSWORD`, respectively.

These credentials are used only for Maven publication. Replace both secrets
when the token expires or when rotating it; a non-expiring token can still be
rotated or revoked. No GitHub personal access token is needed for this update.

### Maven Signing Key

The PGP key is separate from the Central Portal user token. CI generates a
dedicated RSA 3072-bit key valid for two years. The key and its randomly
generated passphrase are stored together with its fingerprint in the
`MAVEN_SIGNING_CREDENTIALS` environment secret.

To initialize or replace it:

1. Create a short-lived [fine-grained GitHub personal access token](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens#creating-a-fine-grained-personal-access-token)
   restricted to this repository, with **Environments: Read and write**.
   Save it as the `MAVEN_SETUP_TOKEN` environment secret in `maven-central`.
   This access is required only to manage the signing-credentials secret,
   not to publish releases.
2. Run **Configure Maven Signing Key** on `main`, choosing `initialize`
   for first setup or `rotate` to replace the existing key before expiry.
   The workflow publishes the public key and verifies retrieval before
   writing the new signing credentials. It records the verified public
   fingerprint and expiration in `MAVEN_SIGNING_KEY_METADATA`, then removes
   the setup-token secret after success.
3. Revoke the temporary PAT itself in
   [GitHub settings](https://github.com/settings/personal-access-tokens).
   Deleting the secret does not revoke its token.

There is no independent backup of the private key. Replacing the signing
credentials does not change existing immutable releases, and the old private
key cannot be restored from CI. If setup stops after saving the signing secret,
check its output before retrying. If the metadata write failed, set the
`MAVEN_SIGNING_KEY_METADATA` environment variable to the exact public JSON
(`fingerprint` and `expires_at`, a UTC Unix timestamp) printed by the workflow.
Remove `MAVEN_SETUP_TOKEN` from the environment and revoke the PAT itself.
Do not generate another key just to finish cleanup. If the key is compromised
or lost, rotate it for future releases.

**Check Maven Signing Key** runs weekly and opens one issue assigned to the
repository owner when the verified expiration is within 60 days (or already
past). It avoids duplicates even if a reminder issue is closed, uses only the
public environment variable, and never rotates the key. GitHub can pause
scheduled workflows after inactivity; run the check manually if necessary.

Never put publishing credentials in Git, workflow inputs, or artifacts.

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
