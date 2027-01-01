#!/usr/bin/env bash
# Do not touch real SDK, emulator or KVM; exercise setup helpers using scratch SDKs.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
source "$root/gradle-plugin/smoke/android-ui-sdk.sh"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
export RUNNER_TEMP="$work"
export GITHUB_ENV="$work/env" GITHUB_PATH="$work/path" GITHUB_OUTPUT="$work/output"
failure_kind() { printf 'failure_kind=%s\n' "$1" >> "$GITHUB_OUTPUT"; }
make_managers() {
    local bin="$1"
    mkdir -p "$bin"
    cat > "$bin/sdkmanager" <<'MOCK'
#!/usr/bin/env bash
set -eu
sdk=${1#--sdk_root=}
test "$sdk" = "$ANDROID_HOME"
if [[ "$2" == --list_installed ]]; then
    [[ -f "$sdk/system-images/android-36/default/x86_64/system.img" ]] &&
        printf '%s\n' 'system-images;android-36;default;x86_64 | 1'
    exit 0
fi
test "$2" = --install
shift 2
printf '%s\n' "$*" >> "$sdk/install-log"
for pkg in "$@"; do
    case "$pkg" in
        emulator) mkdir -p "$sdk/emulator"; printf '#!/bin/sh\nexit 0\n' > "$sdk/emulator/emulator"; chmod +x "$sdk/emulator/emulator";;
        platform-tools) mkdir -p "$sdk/platform-tools"; printf '#!/bin/sh\nexit 0\n' > "$sdk/platform-tools/adb"; chmod +x "$sdk/platform-tools/adb";;
        platforms\;android-36) mkdir -p "$sdk/platforms/android-36"; touch "$sdk/platforms/android-36/android.jar";;
        system-images\;android-36\;default\;x86_64) mkdir -p "$sdk/system-images/android-36/default/x86_64"; touch "$sdk/system-images/android-36/default/x86_64/system.img";;
        *) exit 3;;
    esac
done
MOCK
    printf '#!/bin/sh\nexit 0\n' > "$bin/avdmanager"
    chmod +x "$bin/sdkmanager" "$bin/avdmanager"
}
# SDK manager isn't on PATH; official hosted image places it under latest.
export ANDROID_HOME="$work/installed sdk" ANDROID_SDK_ROOT="$work/installed sdk"
artifacts="$work/first"
make_managers "$ANDROID_HOME/cmdline-tools/latest/bin"
prepare_android_sdk
# A preinstalled Google APIs image must not substitute for the selected
# AOSP image. The helper requires the exact official package.
mkdir -p "$sdk/system-images/android-36/google_apis/x86_64"
touch "$sdk/system-images/android-36/google_apis/x86_64/system.img"
prepare_android_image
test "$sdkmanager" = "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager"
test "$(wc -l < "$sdk/install-log")" = 2
grep -Fx 'emulator platform-tools platforms;android-36' "$sdk/install-log"
grep -Fx 'system-images;android-36;default;x86_64' "$sdk/install-log"
grep -Fx "ANDROID_HOME=$sdk" "$GITHUB_ENV"
grep -Fx "$(dirname "$sdkmanager")" "$GITHUB_PATH"
artifacts="$work/repeat"
prepare_android_sdk
prepare_android_image
test "$(wc -l < "$sdk/install-log")" = 2
test ! -f "$artifacts/sdk-tools-install.txt"
test ! -f "$artifacts/sdkmanager.txt"
# Only versioned layout available.
mv "$ANDROID_HOME/cmdline-tools/latest" "$ANDROID_HOME/cmdline-tools/12.0"
artifacts="$work/versioned"
prepare_android_sdk
test "$sdkmanager" = "$ANDROID_HOME/cmdline-tools/12.0/bin/sdkmanager"
# Explicit invalid root is rejected rather than silently switching to another SDK.
export ANDROID_HOME="$work/missing" ANDROID_SDK_ROOT="$work/missing"
artifacts="$work/invalid"
if prepare_android_sdk; then echo "Invalid root unexpectedly accepted"; exit 1; fi
grep -Fx failure_kind=android_sdk_setup_failed "$GITHUB_OUTPUT"
test -f "$artifacts/sdk-tools-install.txt"
export ANDROID_HOME=/ ANDROID_SDK_ROOT=/
artifacts="$work/filesystem-root"
if prepare_android_sdk; then echo "Filesystem root unexpectedly accepted"; exit 1; fi
grep -F "Android SDK directory is invalid" "$artifacts/sdk-tools-install.txt"
# Corrupt official-download response cannot be extracted even in a conditional.
export ANDROID_HOME="$work/corrupt" ANDROID_SDK_ROOT="$work/corrupt"
mkdir -p "$ANDROID_HOME"
artifacts="$work/bad-archive"
curl() {
    local output="${@: -1}"
    printf 'not a zip' > "$output"
}
if prepare_android_sdk; then echo "Invalid checksum unexpectedly accepted"; exit 1; fi
test ! -e "$ANDROID_HOME/cmdline-tools/19.0"
grep -F 'FAILED' "$artifacts/sdk-bootstrap.txt"
unset -f curl
# Verify bootstrap recovery uses the newly installed paired tools. The real
# download/hash path is separate: it is tested above with a corrupt archive.
export ANDROID_HOME="$work/bootstrap" ANDROID_SDK_ROOT="$work/bootstrap"
mkdir -p "$ANDROID_HOME"
artifacts="$work/bootstrap-artifacts"
bootstrap_android_managers() { make_managers "$sdk/cmdline-tools/19.0/bin"; }
prepare_android_sdk
prepare_android_image
test "$sdkmanager" = "$ANDROID_HOME/cmdline-tools/19.0/bin/sdkmanager"
test "$(wc -l < "$sdk/install-log")" = 2
echo "Android SDK discovery/bootstrap, package reuse, and checksum fail-closed tests passed."
