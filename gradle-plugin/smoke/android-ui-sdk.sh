# Sourced by android-ui.sh. No installs occur merely by sourcing this file.
# Exact Linux SDK archive from Google's repository2-1.xml: 13114758 (19.0).
# SHA-1 in that manifest is 5fdcc763663eefb86a5b8879697aa6088b041e70;
# SHA-256 independently verified against those bytes.
android_sdk_failure() {
    failure_kind android_sdk_setup_failed
    printf '%s\n' "$*" | tee -a "$artifacts/sdk-tools-install.txt" >&2
    return 1
}

# Find the paired commands within the chosen SDK, never prefer an unrelated PATH.
find_android_managers() {
    local candidate
    for candidate in "$sdk/cmdline-tools/latest/bin/sdkmanager" \
                     "$sdk/cmdline-tools/"*/bin/sdkmanager; do
        if [[ -x "$candidate" && -x "$(dirname "$candidate")/avdmanager" ]]; then
            sdkmanager="$candidate"
            avdmanager="$(dirname "$candidate")/avdmanager"
            return 0
        fi
    done
    return 1
}

bootstrap_android_managers() (
    set -euo pipefail
    local work archive checksum destination
    work="$(mktemp -d "${RUNNER_TEMP:-/tmp}/rive-sdk-tools.XXXXXX")" || exit 1
    trap 'rm -rf -- "$work"' EXIT
    archive="$work/cmdline.zip"
    checksum=7ec965280a073311c339e571cd5de778b9975026cfcbe79f2b1cdcb1e15317ee
    destination="$sdk/cmdline-tools/19.0"
    # Never overwrite a partial or pre-existing installation.
    [[ ! -e "$destination" ]] || exit 1
    curl --fail --location --silent --show-error --connect-timeout 20 --max-time 180 \
        --retry 2 --retry-max-time 240 \
        https://dl.google.com/android/repository/commandlinetools-linux-13114758_latest.zip -o "$archive" || exit 1
    printf '%s  %s\n' "$checksum" "$archive" | sha256sum --check --strict || exit 1
    unzip -q "$archive" -d "$work" || exit 1
    [[ -x "$work/cmdline-tools/bin/sdkmanager" && -x "$work/cmdline-tools/bin/avdmanager" ]] || exit 1
    mkdir -p "$sdk/cmdline-tools" || exit 1
    mv "$work/cmdline-tools" "$destination"
)

prepare_android_sdk() {
    mkdir -p "$artifacts"
    sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
    # Standard documented ubuntu-24.04 GitHub-hosted image SDK location.
    if [[ -z "$sdk" && -d /usr/local/lib/android/sdk ]]; then sdk=/usr/local/lib/android/sdk; fi
    if [[ -z "$sdk" ]]; then
        local from_path manager_path
        from_path="$(command -v sdkmanager || true)"
        manager_path="$(readlink -f "$from_path" 2>/dev/null || true)"
        if [[ "$manager_path" =~ ^(.+)/cmdline-tools/[^/]+/bin/sdkmanager$ ]]; then
            sdk="${BASH_REMATCH[1]}"
        else
            android_sdk_failure "Cannot locate Android SDK root"; return 1
        fi
    fi
    sdk="$(realpath -e "$sdk" 2>/dev/null || true)"
    if [[ -z "$sdk" || "$sdk" == / || ! -d "$sdk" ]]; then
        android_sdk_failure "Android SDK directory is invalid"; return 1
    fi
    export ANDROID_HOME="$sdk" ANDROID_SDK_ROOT="$sdk"
    if ! find_android_managers; then
        echo "SDK has no executable command line tools pair; bootstrapping pinned 19.0"
        if ! bootstrap_android_managers > "$artifacts/sdk-bootstrap.txt" 2>&1 || ! find_android_managers; then
            android_sdk_failure "Pinned command-line tools provisioning failed; inspect sdk-bootstrap.txt"; return 1
        fi
    fi
    adb="$sdk/platform-tools/adb"
    emulator="$sdk/emulator/emulator"
    local missing=()
    [[ -x "$emulator" ]] || missing+=(emulator)
    [[ -x "$adb" ]] || missing+=(platform-tools)
    [[ -f "$sdk/platforms/android-36/android.jar" ]] || missing+=(platforms\;android-36)
    if ((${#missing[@]})); then
        echo "Installing missing official Android SDK packages: ${missing[*]}"
        if ! "$sdkmanager" --sdk_root="$sdk" --install "${missing[@]}" > "$artifacts/sdk-tools-install.txt" 2>&1; then
            cat "$artifacts/sdk-tools-install.txt" >&2
            android_sdk_failure "SDK tool installation failed"; return 1
        fi
    fi
    if [[ ! -x "$adb" || ! -x "$emulator" || ! -x "$avdmanager" || ! -f "$sdk/platforms/android-36/android.jar" ]]; then
        android_sdk_failure "Required Android SDK tools remain missing after provisioning"; return 1
    fi
    printf 'SDK=%s\nsdkmanager=%s\navdmanager=%s\nemulator=%s\nadb=%s\n' \
        "$sdk" "$sdkmanager" "$avdmanager" "$emulator" "$adb" | tee "$artifacts/sdk-tools.txt"
    if [[ -n "${GITHUB_ENV:-}" ]]; then
        printf 'ANDROID_HOME=%s\nANDROID_SDK_ROOT=%s\n' "$sdk" "$sdk" >> "$GITHUB_ENV"
    fi
    if [[ -n "${GITHUB_PATH:-}" ]]; then
        printf '%s\n%s\n%s\n' "$(dirname "$sdkmanager")" "$(dirname "$adb")" "$(dirname "$emulator")" >> "$GITHUB_PATH"
    fi
}

prepare_android_image() {
    # The examples do not depend on Google Play services. Use the official
    # AOSP image proven to render and pass the same three instrumentation
    # tests at the same API, architecture and viewport as Google APIs.
    image="system-images;android-36;default;x86_64"
    local image_dir="$sdk/system-images/android-36/default/x86_64"
    if [[ ! -f "$image_dir/system.img" ]]; then
        if ! "$sdkmanager" --sdk_root="$sdk" --install "$image" > "$artifacts/sdkmanager.txt" 2>&1; then
            android_sdk_failure "Required system image provisioning failed; inspect sdkmanager.txt"; return 1
        fi
    fi
    if [[ ! -f "$image_dir/system.img" ]] ||
       ! "$sdkmanager" --sdk_root="$sdk" --list_installed | grep -F "$image" | tee "$artifacts/system-image.txt"; then
        android_sdk_failure "Required API 36 x86_64 system image not installed"; return 1
    fi
}
