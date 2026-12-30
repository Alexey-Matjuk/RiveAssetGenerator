#!/usr/bin/env bash
# Start a fresh, disposable emulator only on a hosted Linux Actions runner.
# The real example uses the already-published local CLI/plugin/runtime artifacts.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
repository="${1:?local Maven repository URL required}"
version="${2:?test version required}"
artifacts="${3:?failure artifact directory required}"
failure_kind() {
    # Fixed evidence labels only; never export logs or arbitrary messages.
    if [[ -n "${GITHUB_OUTPUT:-}" ]]; then printf 'failure_kind=%s\n' "$1" >> "$GITHUB_OUTPUT"; fi
}
[[ "${GITHUB_ACTIONS:-}" == true && "$(uname -s):$(uname -m)" == Linux:x86_64 ]] || {
    echo "This runner provisioning script is Linux GitHub Actions only. For local tests use connectedDebugAndroidTest on an existing device."
    exit 1
}
mkdir -p "$artifacts"
sdkmanager="$(command -v sdkmanager || true)"
if [[ -z "$sdkmanager" ]]; then
    failure_kind android_sdk_setup_failed
    echo "Android sdkmanager is missing from the hosted runner." | tee "$artifacts/sdk-tools-install.txt" >&2
    exit 1
fi
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
# Hosted runners may expose sdkmanager on PATH without setting the SDK variables.
if [[ -z "$sdk" ]]; then
    manager_path="$(readlink -f "$sdkmanager")"
    if [[ "$manager_path" =~ ^(.+)/cmdline-tools/[^/]+/bin/sdkmanager$ ]]; then
        sdk="${BASH_REMATCH[1]}"
    else
        failure_kind android_sdk_setup_failed
        echo "Cannot infer Android SDK root from sdkmanager path: $manager_path" | tee "$artifacts/sdk-tools-install.txt" >&2
        exit 1
    fi
fi
if [[ "$sdk" == / || ! -d "$sdk" || ! -d "$sdk/cmdline-tools" ]]; then
    failure_kind android_sdk_setup_failed
    echo "Android SDK directory is invalid: $sdk" | tee "$artifacts/sdk-tools-install.txt" >&2
    exit 1
fi
export ANDROID_HOME="$sdk" ANDROID_SDK_ROOT="$sdk"
avdmanager="$(command -v avdmanager || true)"
if [[ -z "$avdmanager" ]]; then
    avdmanager="$(dirname "$(readlink -f "$sdkmanager")")/avdmanager"
fi
adb="$sdk/platform-tools/adb"
emulator="$sdk/emulator/emulator"
missing=()
[[ -x "$emulator" ]] || missing+=(emulator)
[[ -x "$adb" ]] || missing+=(platform-tools)
if ((${#missing[@]})); then
    echo "Installing missing official Android SDK packages: ${missing[*]}"
    if ! "$sdkmanager" --sdk_root="$sdk" --install "${missing[@]}" > "$artifacts/sdk-tools-install.txt" 2>&1; then
        failure_kind android_sdk_setup_failed
        cat "$artifacts/sdk-tools-install.txt" >&2
        exit 1
    fi
fi
if [[ ! -x "$adb" || ! -x "$emulator" || ! -x "$avdmanager" ]]; then
    failure_kind android_sdk_setup_failed
    echo "Required Android SDK tools remain missing after provisioning." | tee -a "$artifacts/sdk-tools-install.txt" >&2
    exit 1
fi
printf 'SDK=%s\nsdkmanager=%s\navdmanager=%s\nemulator=%s\nadb=%s\n' \
    "$sdk" "$sdkmanager" "$avdmanager" "$emulator" "$adb" | tee "$artifacts/sdk-tools.txt"
work="$(mktemp -d "${RUNNER_TEMP:-/tmp}/rive-android-ui-avd.XXXXXX")"
export ANDROID_AVD_HOME="$work/avd"
mkdir -p "$ANDROID_AVD_HOME"
export ANDROID_SERIAL=emulator-5556
pid=""
app=example.riveassets.demo

# No user device, snapshot or unrelated process is ever touched.
cleanup() {
    local status=$?
    trap - EXIT
    set +e
    if [[ $status != 0 && -n "$pid" ]]; then
        timeout 15s "$adb" -s "$ANDROID_SERIAL" logcat -d > "$artifacts/logcat.txt" 2>&1
        timeout 10s "$adb" -s "$ANDROID_SERIAL" exec-out screencap -p > "$artifacts/last-screen.png"
        timeout 15s "$adb" -s "$ANDROID_SERIAL" pull \
            "/sdcard/Android/data/$app/files/ui-test-failures" "$artifacts/test-screenshots" > "$artifacts/screenshot-pull.txt" 2>&1
        local results="$root/Examples/Android/app/build/outputs/androidTest-results"
        local reports="$root/Examples/Android/app/build/reports/androidTests"
        if [[ -d "$results" ]]; then cp -R "$results" "$artifacts/"; fi
        if [[ -d "$reports" ]]; then cp -R "$reports" "$artifacts/"; fi
    fi
    if [[ -n "$pid" ]]; then
        timeout 10s "$adb" -s "$ANDROID_SERIAL" emu kill >/dev/null 2>&1 || true
        for attempt in {1..10}; do
            kill -0 "$pid" 2>/dev/null || break
            sleep 1
        done
        # The PID is the emulator started by this script, never a global kill.
        kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
    fi
    rm -rf -- "$work"
    exit "$status"
}
trap cleanup EXIT

if [[ ! -c /dev/kvm ]]; then
    failure_kind emulator_acceleration_unavailable
    echo "Hosted Linux runner does not expose KVM acceleration." >&2
    exit 1
fi
if [[ ! -r /dev/kvm || ! -w /dev/kvm ]]; then
    sudo chmod a+rw /dev/kvm
fi
if ! "$emulator" -accel-check | tee "$artifacts/acceleration.txt"; then
    failure_kind emulator_acceleration_unavailable
    exit 1
fi
# Avoid silently testing a different or unaccelerated device.
"$adb" devices -l | tee "$artifacts/devices-before.txt"
if "$adb" devices | awk 'NR>1 && NF>1 { found=1 } END { exit !found }'; then
    failure_kind emulator_preexisting_device
    echo "Unexpected pre-existing Android device; refusing to provision a test AVD." >&2
    exit 1
fi

image="system-images;android-36;google_apis;x86_64"
if ! "$sdkmanager" --sdk_root="$sdk" --install "$image" > "$artifacts/sdkmanager.txt" 2>&1 ||
   ! "$sdkmanager" --sdk_root="$sdk" --list_installed | grep -F "$image" | tee "$artifacts/system-image.txt"; then
    failure_kind android_sdk_setup_failed
    echo "Required Android SDK system image provisioning failed; inspect sdkmanager.txt." >&2
    exit 1
fi
# AVDFiles are isolated underneath the fresh temp dir. No snapshot cache.
if ! printf 'no\n' | "$avdmanager" create avd --name rive-ui --package "$image" --device pixel_6; then
    failure_kind emulator_boot_failed
    exit 1
fi
"$emulator" @rive-ui -port 5556 -accel on -no-window -no-audio -no-boot-anim \
    -no-snapshot -gpu swiftshader_indirect -camera-back none -camera-front none \
    > "$artifacts/emulator.log" 2>&1 &
pid=$!
if ! timeout 120s "$adb" -s "$ANDROID_SERIAL" wait-for-device; then
    failure_kind emulator_boot_failed
    exit 1
fi
deadline=$((SECONDS + 180))
until [[ "$(timeout 5s "$adb" -s "$ANDROID_SERIAL" shell getprop sys.boot_completed | tr -d '\r' || true)" == 1 ]]; do
    if ! kill -0 "$pid" 2>/dev/null || ((SECONDS >= deadline)); then
        failure_kind emulator_boot_failed
        echo "Android emulator failed to boot within the deadline." >&2
        exit 1
    fi
    sleep 2
done
test "$("$adb" -s "$ANDROID_SERIAL" shell getprop ro.build.version.sdk | tr -d '\r')" = 36
test "$("$adb" -s "$ANDROID_SERIAL" shell getprop ro.product.cpu.abi | tr -d '\r')" = x86_64
"$adb" -s "$ANDROID_SERIAL" shell input keyevent 82
"$adb" devices -l | tee "$artifacts/devices-ready.txt"
# connectedDebugAndroidTest must run against this emulator, never silently skip.
test "$("$adb" devices | awk 'NR>1 && $2=="device" { print $1 }')" = "$ANDROID_SERIAL"

gradle -p "$root/Examples/Android" --no-daemon --console=plain \
    -PriveExampleRepository="$repository" -PriveExamplePluginVersion="$version" \
    -PriveExampleUiTests=true :app:connectedDebugAndroidTest 2>&1 | tee "$artifacts/gradle-ui.txt"
python3 - "$root/Examples/Android/app/build/outputs/androidTest-results" <<'PY'
import pathlib
import sys
import xml.etree.ElementTree as ET

# A green Gradle task can be NO-SOURCE or SKIPPED; require all real named cases.
expected = {
    "initialAndTwoWayBindingAndIndependentPlayback",
    "authoredNaturalSizeRespectsParentConstraints",
    "namedPresetTriggerCallbacksDoNotReplayDisabledEvents",
}
cases = {}
for result in pathlib.Path(sys.argv[1]).rglob("*.xml"):
    for case in ET.parse(result).iter("testcase"):
        if case.attrib.get("name") in expected:
            cases.setdefault(case.attrib["name"], []).append(case)
assert set(cases) == expected, f"Missing UI test cases: {expected - set(cases)}"
for name, found in cases.items():
    assert len(found) == 1, f"Expected exactly one execution of {name}"
    assert not any(found[0].find(tag) is not None for tag in ("failure", "error", "skipped")), name
print("Verified all three required Android instrumentation cases executed and passed.")
PY
