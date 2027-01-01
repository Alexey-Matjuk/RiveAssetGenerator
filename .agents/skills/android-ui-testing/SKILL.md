---
name: android-ui-testing
description: Use when writing, changing, debugging or reviewing Android instrumentation/UI tests or their hosted emulator runner in RiveAssetGenerator.
---

# Android UI testing

- Run real example instrumentation tests through `gradle-plugin/smoke/android-ui.sh` on the disposable hosted API 36 x86_64 AOSP emulator. For an existing local device, use the documented Gradle `:app:connectedDebugAndroidTest` command.
- Build the app and test APKs before emulator startup; verify KVM, unique emulator serial, completed boot, dismissed keyguard and stable launcher window focus before instrumentation. ADB connectivity alone does not establish UI readiness.
- A system Quickstep/launcher3 ANR can obscure the correctly rendered app and cause text, tag and pixel assertions to time out together. Inspect the per-test screenshots, logcat, and window-focus artifacts rather than treating every timeout as an SDK or test bug.
- Only on the freshly created hosted emulator, a focused ANR window explicitly naming `com.android.launcher3` permits one targeted launcher recovery **before** instrumentation. Require restored focus, or fail. Never force-stop the tested app, dismiss another process's ANR, disable error dialogs globally, skip tests, retry failed instrumentation, or inflate assertion timeouts to mask failures.
- If a modal appears during instrumentation, keep the failure and diagnostics; the exact launcher ANR classification is additional evidence, not a pass. Require every named test to run and pass exactly once. Maintain product assertions for binding, rendering, input and layout.
- When altering emulator readiness, add deterministic fake-ADB tests covering clean startup, delayed focus, targeted recovery, unrecoverable launcher ANR, unrelated/app ANR, and error/missing focus, then let normal hosted CI verify the real device path.
