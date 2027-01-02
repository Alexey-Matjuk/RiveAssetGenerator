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
mode="${4:-}"
if [[ -n "$mode" && "$mode" != --prepare-only ]]; then
    echo "Unknown Android UI smoke mode: $mode" >&2
    exit 1
fi
mkdir -p "$artifacts"
# Fail early before native Swift compilation when runner acceleration is missing.
if [[ ! -c /dev/kvm ]]; then
    failure_kind emulator_acceleration_unavailable
    echo "Hosted Linux runner does not expose KVM acceleration." | tee "$artifacts/acceleration.txt" >&2
    exit 1
fi
if [[ ! -r /dev/kvm || ! -w /dev/kvm ]]; then
    if ! sudo chmod a+rw /dev/kvm; then
        failure_kind emulator_acceleration_unavailable
        exit 1
    fi
fi
# QEMU links Ubuntu's PulseAudio client library even on a headless host.
# Replicate the actual successful hosted backend probe's prerequisites.
if ! ldconfig -p | grep -F 'libpulse.so.0' >/dev/null; then
    if ! sudo apt-get update -qq ||
       ! sudo apt-get install -y --no-install-recommends libpulse0 > "$artifacts/libpulse-install.txt" 2>&1; then
        failure_kind android_sdk_setup_failed
        echo "Required hosted emulator library provisioning failed." >&2
        exit 1
    fi
fi
# shellcheck source=android-ui-sdk.sh
source "$root/gradle-plugin/smoke/android-ui-sdk.sh"
prepare_android_sdk
if ! "$emulator" -accel-check | tee "$artifacts/acceleration.txt"; then
    failure_kind emulator_acceleration_unavailable
    exit 1
fi
prepare_android_image
if [[ "$mode" == --prepare-only ]]; then
    echo "Verified Android SDK, accelerated emulator and API 36 x86_64 image."
    exit 0
fi
export ANDROID_SERIAL=emulator-5556
# Build the app/test APKs before booting the emulator, so the readiness check
# immediately precedes installation and instrumentation instead of compilation.
gradle_args=(-p "$root/Examples/Android" --no-daemon --console=plain
    -PriveExampleRepository="$repository" -PriveExamplePluginVersion="$version"
    -Pandroid.enableAdditionalTestOutput=true -PriveExampleUiTests=true)
gradle "${gradle_args[@]}" :app:assembleDebug :app:assembleDebugAndroidTest 2>&1 | tee "$artifacts/gradle-ui-build.txt"

# Avoid silently testing a different or unaccelerated device.
"$adb" devices -l | tee "$artifacts/devices-before.txt"
if "$adb" devices | awk 'NR>1 && NF>1 { found=1 } END { exit !found }'; then
    failure_kind emulator_preexisting_device
    echo "Unexpected pre-existing Android device; refusing to provision a test AVD." >&2
    exit 1
fi
work="$(mktemp -d "${RUNNER_TEMP:-/tmp}/rive-android-ui-avd.XXXXXX")"
export ANDROID_AVD_HOME="$work/avd"
mkdir -p "$ANDROID_AVD_HOME"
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
            "/sdcard/Android/media/$app/additional_test_output" "$artifacts/test-screenshots" > "$artifacts/screenshot-pull.txt" 2>&1
        local results="$root/Examples/Android/app/build/outputs/androidTest-results"
        local reports="$root/Examples/Android/app/build/reports/androidTests"
        local extra="$root/Examples/Android/app/build/outputs/connected_android_test_additional_output"
        if [[ -d "$extra" ]]; then cp -R "$extra" "$artifacts/"; fi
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

# AVDFiles are isolated underneath the fresh temp dir. No snapshot cache.
if ! printf 'no\n' | "$avdmanager" create avd --name rive-ui --package "$image" --device pixel_6; then
    failure_kind emulator_boot_failed
    exit 1
fi
# API 36 hosted x86_64: direct/indirect SwiftShader rendered blank for
# both the stock SDK and generated adapter. The supported swangle mode
# (SwiftShader via ANGLE) rendered and passed all three strict UI cases.
# https://developer.android.com/studio/run/emulator-acceleration
"$emulator" @rive-ui -port 5556 -accel on -no-window -no-audio -no-boot-anim \
    -no-snapshot -gpu swangle -camera-back none -camera-front none \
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
"$adb" devices -l | tee "$artifacts/devices-ready.txt"
# connectedDebugAndroidTest must run against this emulator, never silently skip.
test "$("$adb" devices | awk 'NR>1 && $2=="device" { print $1 }')" = "$ANDROID_SERIAL"

# shellcheck source=android-ui-readiness.sh
source "$root/gradle-plugin/smoke/android-ui-readiness.sh"
android_ui_ready
if ! gradle "${gradle_args[@]}" :app:connectedDebugAndroidTest 2>&1 | tee "$artifacts/gradle-ui.txt"; then
    android_ui_classify_failure
    exit 1
fi
python3 - "$root/Examples/Android/app/build/outputs/androidTest-results" <<'PY'
import pathlib
import sys
import xml.etree.ElementTree as ET

# A green Gradle task can be NO-SOURCE or SKIPPED; require all real named cases.
expected = {
    "initialAndTwoWayBindingAndIndependentPlayback",
    "authoredNaturalSizeRespectsParentConstraints",
    "namedPresetTriggerCallbacksDoNotReplayDisabledEvents",
    "loadingFailuresAreNonfatalAndReportedOnce",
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
print(f"Verified all {len(expected)} required Android instrumentation cases executed and passed.")
PY
