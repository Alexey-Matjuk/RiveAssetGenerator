#!/usr/bin/env bash
# Diagnostic-only runner: test the same newly built APK pair on each official image.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
app_apk="${1:?exact hosted app APK required}"
test_apk="${2:?exact hosted test APK required}"
image_tag="${3:?API 36 system image tag required}"
artifacts="${4:?diagnostic output directory required}"
api=36
gpu=swangle
[[ "${GITHUB_ACTIONS:-}" == true && "$(uname -s):$(uname -m)" == Linux:x86_64 ]]
case "$image_tag" in google_apis|default) ;; *) echo "Unsupported diagnostic image: $image_tag"; exit 1;; esac
mkdir -p "$artifacts"
failure_kind() { printf '%s\n' "$1" >> "$artifacts/failure-kind.txt"; }
(cd "$(dirname "$app_apk")" && sha256sum --check --strict verified-apks.sha256) | tee "$artifacts/apk-verify.txt"
sha256sum "$app_apk" "$test_apk" | tee "$artifacts/apk-hashes.txt"
if [[ ! -c /dev/kvm ]]; then failure_kind emulator_acceleration_unavailable; exit 1; fi
if [[ ! -r /dev/kvm || ! -w /dev/kvm ]]; then sudo chmod a+rw /dev/kvm; fi
source "$root/gradle-plugin/smoke/android-ui-sdk.sh"
prepare_android_sdk
# The APK-only runner omits the Ubuntu PulseAudio client library that QEMU
# links, even for the version query. Install the official host dependency.
# Nonessential version/help diagnostics never stand in for real boot checks.
if ! ldconfig -p | grep -F 'libpulse.so.0' >/dev/null; then
    sudo apt-get update -qq
    sudo apt-get install -y --no-install-recommends libpulse0 | tee "$artifacts/libpulse-install.txt"
fi
"$emulator" -no-window -no-audio -version > "$artifacts/emulator-version.txt" 2>&1 || true
"$emulator" -no-window -no-audio -help-gpu > "$artifacts/gpu-help.txt" 2>&1 || true
if ! "$emulator" -accel-check | tee "$artifacts/acceleration.txt"; then failure_kind emulator_acceleration_unavailable; exit 1; fi
image="system-images;android-$api;$image_tag;x86_64"
image_dir="$sdk/system-images/android-$api/$image_tag/x86_64"
if [[ ! -f "$image_dir/system.img" ]]; then
    if ! "$sdkmanager" --sdk_root="$sdk" --install "$image" > "$artifacts/sdkmanager.txt" 2>&1; then
        failure_kind android_sdk_setup_failed
        exit 1
    fi
fi
test -f "$image_dir/system.img"
"$sdkmanager" --sdk_root="$sdk" --list_installed | grep -F "$image" | tee "$artifacts/system-image.txt"
export ANDROID_SERIAL=emulator-5556
"$adb" devices -l | tee "$artifacts/devices-before.txt"
if "$adb" devices | awk 'NR>1 && NF>1 { found=1 } END { exit !found }'; then
    failure_kind emulator_preexisting_device; exit 1
fi
work="$(mktemp -d "${RUNNER_TEMP:-/tmp}/rive-diagnostic-avd.XXXXXX")"
export ANDROID_AVD_HOME="$work/avd"
mkdir -p "$ANDROID_AVD_HOME"
pid=""
app=example.riveassets.demo
extra="/sdcard/Android/media/$app/additional_test_output"
cleanup() {
    local status=$?
    trap - EXIT
    set +e
    if [[ -n "$pid" ]]; then
        timeout 15s "$adb" -s "$ANDROID_SERIAL" logcat -d > "$artifacts/logcat.txt" 2>&1
        timeout 15s "$adb" -s "$ANDROID_SERIAL" exec-out screencap -p > "$artifacts/last-screen.png"
        timeout 20s "$adb" -s "$ANDROID_SERIAL" pull "$extra" "$artifacts/test-screenshots" > "$artifacts/screenshot-pull.txt" 2>&1
        timeout 10s "$adb" -s "$ANDROID_SERIAL" emu kill >/dev/null 2>&1 || true
        for attempt in {1..10}; do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
        kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
    fi
    rm -rf -- "$work"
    exit "$status"
}
trap cleanup EXIT
if ! printf 'no\n' | "$avdmanager" create avd --name rive-diagnostic --package "$image" --device pixel_6; then
    failure_kind emulator_boot_failed; exit 1
fi
"$emulator" @rive-diagnostic -port 5556 -accel on -no-window -no-audio -no-boot-anim \
    -no-snapshot -gpu "$gpu" -camera-back none -camera-front none > "$artifacts/emulator.log" 2>&1 &
pid=$!
if ! timeout 120s "$adb" -s "$ANDROID_SERIAL" wait-for-device; then failure_kind emulator_boot_failed; exit 1; fi
deadline=$((SECONDS+180))
until [[ "$(timeout 5s "$adb" -s "$ANDROID_SERIAL" shell getprop sys.boot_completed | tr -d '\r' || true)" == 1 ]]; do
    if ! kill -0 "$pid" 2>/dev/null || ((SECONDS>=deadline)); then failure_kind emulator_boot_failed; exit 1; fi
    sleep 2
done
test "$("$adb" -s "$ANDROID_SERIAL" shell getprop ro.build.version.sdk | tr -d '\r')" = "$api"
test "$("$adb" -s "$ANDROID_SERIAL" shell getprop ro.product.cpu.abi | tr -d '\r')" = x86_64
"$adb" -s "$ANDROID_SERIAL" shell input keyevent 82
"$adb" -s "$ANDROID_SERIAL" shell wm size | tr -d '\r' | tee "$artifacts/viewport-size.txt"
"$adb" -s "$ANDROID_SERIAL" shell wm density | tr -d '\r' | tee "$artifacts/viewport-density.txt"
grep -Fx 'Physical size: 1080x2400' "$artifacts/viewport-size.txt"
grep -Fx 'Physical density: 420' "$artifacts/viewport-density.txt"
! grep -Fq 'Override' "$artifacts/viewport-size.txt"
! grep -Fq 'Override' "$artifacts/viewport-density.txt"
test "$("$adb" devices | awk 'NR>1 && $2=="device" { print $1 }')" = "$ANDROID_SERIAL"
"$adb" -s "$ANDROID_SERIAL" shell dumpsys SurfaceFlinger > "$artifacts/surfaceflinger.txt"
"$adb" -s "$ANDROID_SERIAL" install "$app_apk" | tee "$artifacts/install-app.txt"
"$adb" -s "$ANDROID_SERIAL" install -t "$test_apk" | tee "$artifacts/install-test.txt"
grep -Fx Success "$artifacts/install-app.txt"
grep -Fx Success "$artifacts/install-test.txt"
"$adb" -s "$ANDROID_SERIAL" shell mkdir -p "$extra"
# No Gradle or SDK wrapper can skip, rerun or swallow the real result.
set +e
timeout 420s "$adb" -s "$ANDROID_SERIAL" shell am instrument -w -r \
    -e additionalTestOutputDir "$extra" "$app.test/androidx.test.runner.AndroidJUnitRunner" 2>&1 | tee "$artifacts/instrumentation.txt"
instrument_status=${PIPESTATUS[0]}
set -e
printf '%s\n' "$instrument_status" > "$artifacts/instrumentation-exit.txt"
python3 - "$artifacts/instrumentation.txt" "$instrument_status" <<'PY'
import collections
import pathlib
import re
import sys
expected = {
    "initialAndTwoWayBindingAndIndependentPlayback",
    "authoredNaturalSizeRespectsParentConstraints",
    "namedPresetTriggerCallbacksDoNotReplayDisabledEvents",
}
statuses = collections.defaultdict(list)
fields = {}
terminal = None
for line in pathlib.Path(sys.argv[1]).read_text().splitlines():
    if line.startswith("INSTRUMENTATION_STATUS: "):
        key, _, value = line[len("INSTRUMENTATION_STATUS: "):].partition("=")
        fields[key] = value
    elif line.startswith("INSTRUMENTATION_STATUS_CODE: "):
        code = int(line.rsplit(" ", 1)[1])
        name = fields.get("test")
        if name: statuses[name].append(code)
        fields.clear()
    elif line.startswith("INSTRUMENTATION_CODE: "):
        terminal = int(line.rsplit(" ", 1)[1])
for name in sorted(expected):
    print(f"{name}: {statuses.get(name, [])}")
assert int(sys.argv[2]) == 0, f"Instrumentation process failed: {sys.argv[2]}"
assert terminal == -1, f"Instrumentation aborted: terminal={terminal}"
assert set(statuses) == expected, f"Unexpected/missing test cases: {set(statuses) ^ expected}"
assert all(codes == [1, 0] for codes in statuses.values()), "Required instrumentation cases failed"
print("Verified all three unchanged instrumentation tests started once and passed.")
PY
