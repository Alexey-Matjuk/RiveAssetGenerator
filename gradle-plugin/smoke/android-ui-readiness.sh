# Sourced by android-ui.sh only after selecting its disposable AOSP emulator.
# adb device/boot completion is not the same as WindowManager input readiness.
android_ui_focus() {
    local dump
    dump="$(timeout 5s "$adb" -s "$ANDROID_SERIAL" shell dumpsys window displays)" || return 1
    printf '%s\n' "$dump" | tr -d '\r' |
        awk '/^[[:space:]]*mCurrentFocus=/ { focus=$0; count++ }
             END { if (count == 1) print focus; else exit 1 }'
}

# AOSP AppNotRespondingDialog uses the process name in its window title.
# Match the actual focused dialog, never a localized button or historical ANR.
android_ui_launcher_anr() {
    [[ "$1" == *' Application Not Responding: com.android.launcher3}' ]]
}

android_ui_ready() {
    local deadline=$((SECONDS + 60)) focus="" stable=0 recovered=0
    # Dismiss the keyguard using WindowManager rather than sending an input
    # key event to an activity which may not yet have an input window.
    if ! timeout 5s "$adb" -s "$ANDROID_SERIAL" shell cmd window dismiss-keyguard; then
        failure_kind emulator_window_not_ready
        return 1
    fi
    while ((SECONDS < deadline)) && kill -0 "$pid" 2>/dev/null; do
        if ! focus="$(android_ui_focus)"; then focus=""; fi
        printf '%s\n' "${focus:-No focused window reported}" >> "$artifacts/window-readiness.txt"
        if android_ui_launcher_anr "$focus"; then
            stable=0
            if ((recovered == 0)); then
                recovered=1
                # Only a positively identified system launcher ANR, before any
                # app/instrumentation executes. Never stop the tested package.
                echo "Recovering the disposable emulator's focused launcher3 ANR before instrumentation."
                if ! timeout 5s "$adb" -s "$ANDROID_SERIAL" shell am force-stop --user current com.android.launcher3 ||
                   ! timeout 10s "$adb" -s "$ANDROID_SERIAL" shell am start -W --user current \
                       -a android.intent.action.MAIN -c android.intent.category.HOME -p com.android.launcher3; then
                    failure_kind emulator_launcher_anr
                    return 1
                fi
            fi
        elif [[ "$focus" == *' Application Not Responding: '* ]]; then
            # No blanket dismiss/force-stop for app or other system ANRs.
            echo "Unexpected ANR dialog before instrumentation: $focus" >&2
            failure_kind emulator_window_not_ready
            return 1
        elif [[ "$focus" == *' com.android.launcher3/'* ]]; then
            stable=$((stable + 1))
            if ((stable == 2)); then
                echo "Verified launcher window focus before instrumentation."
                return 0
            fi
        else
            stable=0
        fi
        sleep 2
    done
    if ((recovered)); then
        failure_kind emulator_launcher_anr
    else
        failure_kind emulator_window_not_ready
    fi
    echo "Emulator window did not become ready before the deadline." >&2
    return 1
}

# Capture current focus when instrumentation fails; do not dismiss anything or
# retry tests. An external modal is additional evidence, not a passing result.
android_ui_classify_failure() {
    local focus
    if ! focus="$(android_ui_focus)"; then focus=""; fi
    printf '%s\n' "${focus:-No focused window reported}" > "$artifacts/window-on-failure.txt"
    if android_ui_launcher_anr "$focus"; then
        failure_kind emulator_launcher_anr
    fi
}
