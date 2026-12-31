#!/usr/bin/env bash
# Check locally staged artifacts or published consumers. Never publish or tag.
set -euo pipefail

usage() {
    cat <<'EOF'
Usage:
  tools/check-distribution.sh build [--offline] [--android]
  tools/check-distribution.sh local <release-kit> <maven-directory> [--offline] [--android]
  tools/check-distribution.sh remote <version> [--android]

build: build and stage the current host and compiled libraries from a clean source checkout (Android SDK 36 required).
local: verify and consume an existing release kit and local Maven repository.
remote: consume an already published stable version from GitHub and Maven Central.
--offline: use cached Gradle dependencies for local checks.
--android: also compile and check packaged Android resources (SDK 36 required).
EOF
}
die() { echo "$*" >&2; usage >&2; exit 2; }
[[ "$#" -gt 0 ]] || { usage; exit 0; }
case "$1" in -h|--help) usage; exit 0 ;; esac
mode="$1"; shift
case "$mode" in
    build) ;;
    local)
        [[ "$#" -ge 2 && -d "$1" && -d "$2" ]] || die "Provide the kit and Maven directories."
        kit="$(cd "$1" && pwd)"; maven="$(cd "$2" && pwd)"; shift 2 ;;
    remote)
        [[ "$#" -ge 1 && "$1" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || die "Provide a published stable version."
        version="$1"; shift ;;
    *) die "Unknown mode: $mode" ;;
esac
offline=false
android=false
while [[ "$#" -gt 0 ]]; do
    case "$1" in
        --offline) [[ "$mode" != remote ]] || die "Remote checks require registry access."; offline=true ;;
        --android) android=true ;;
        *) die "Unknown option: $1" ;;
    esac
    shift
done
if "$offline"; then set -- --offline; else set --; fi

repo="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo"
if [[ "$mode" == build ]]; then
    case "$(uname -s):$(uname -m)" in
        Darwin:arm64) host=macos-aarch64 ;;
        Darwin:x86_64) host=macos-x86_64 ;;
        Linux:x86_64) host=linux-x86_64 ;;
        *) die "Unsupported host architecture." ;;
    esac
    # Build mode produces a local-only prerelease; CI builds the portable
    # Linux static binary and all host architectures for a real release.
    [[ -z "$(git status --porcelain)" ]] || die "Build mode requires a clean source checkout."
    python3 tools/check_rive_runtime.py
    stage="$(mktemp -d)"
    version="0.2.0-local.$(git rev-parse --short=12 HEAD)"
    swift build -c release --product rive-catalog
    python3 tools/swiftpm_distribution.py host --host "$host" \
        --binary "$(swift build -c release --show-bin-path)/rive-catalog" --output "$stage/hosts"
    kit="$stage/kit"
    python3 tools/swiftpm_distribution.py build --archives "$stage/hosts" \
        --output "$kit" --version "$version" --test-host "$host"
    sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
    [[ -d "$sdk/platforms/android-36" ]] || die "Android SDK 36 required to stage the Android runtime AAR."
    "${GRADLE:-gradle}" -p android-libraries "$@" -PreleaseVersion="$version" \
        -PreleaseSourceCommit="$(git rev-parse HEAD)" -PreleaseSourceTree="$(git rev-parse 'HEAD^{tree}')" \
        :rive-asset-core:jvmTest :rive-asset-runtime:testReleaseUnitTest publishAllPublicationsToLocalTestRepository
    "${GRADLE:-gradle}" -p gradle-plugin "$@" -PreleaseVersion="$version" \
        -PreleaseSourceCommit="$(git rev-parse HEAD)" -PreleaseSourceTree="$(git rev-parse 'HEAD^{tree}')" \
        -PcliArtifactsDir="$stage/hosts" -PcliHosts="$host" \
        test validatePlugins publishAllPublicationsToLocalTestRepository
    maven="$repo/gradle-plugin/build/test-repository"
    python3 tools/central_bundle.py --repository "$maven" \
        --release "$kit/package/RELEASE.json" --write-manifest "$kit/MAVEN-SHA256SUMS"
    echo "Local release kit: $kit"
    echo "Local Maven repository: $maven"
fi

if [[ "$mode" == remote ]]; then
    python3 -c 'import sys; v=tuple(map(int,sys.argv[1].split("."))); sys.exit(v < (0,2,0))' "$version" || die "Use the matching source tag to verify a legacy 0.1.x release."
    ./Tests/Smoke/swiftpm-binary.sh https://github.com/Alexey-Matjuk/RiveAssetGenerator.git "$version"
    repository=https://repo.maven.apache.org/maven2
else
    python3 tools/central_bundle.py --repository "$maven" \
        --release "$kit/package/RELEASE.json" --manifest "$kit/MAVEN-SHA256SUMS"
    version="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$kit/package/RELEASE.json")"
    python3 -c 'import sys; v=tuple(map(int,sys.argv[1].split("-",1)[0].split("."))); sys.exit(v < (0,2,0))' "$version" || die "Legacy Maven kit integrity verified; use the matching source tag for 0.1.x consumer smoke."
    ./Tests/Smoke/swiftpm-binary.sh "$kit"
    repository="$(python3 -c 'from pathlib import Path; import sys; print(Path(sys.argv[1]).resolve().as_uri())' "$maven")"
fi
./gradle-plugin/smoke/run.sh "$repository" "$version" "$@"
./gradle-plugin/smoke/kmp.sh "$repository" "$version" "$@"
if "$android"; then
    ./gradle-plugin/smoke/android.sh "$repository" "$version" "$@"
fi
