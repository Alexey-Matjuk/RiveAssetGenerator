# TypeRive development guidance

## Runtime failures and platform parity

- A TypeRive convenience view must not terminate the host application for recoverable resource, configuration, binding, trigger, or initialization failures. Use the platform's standard logger by default (`OSLog.Logger` on Apple, `android.util.Log` on Android); report each failure once, retain the app's ability to present its own error UI, and do not use unconditional throws or deliberate process termination as default handling.
- Distinguish initial preparation failures from diagnostics in a ready view. Preserve the existing renderer and unaffected bindings when possible; report diagnostics without replacing a successfully prepared animation. Propagate cancellation rather than misreporting it as a failure. Never add retry loops or suppress genuine failures to make tests pass.
- Keep SwiftUI and Jetpack Compose semantically equivalent for library-owned features, using each toolkit's native conventions. Do not invent APIs unsupported by the official SDK or claim to catch fatal failures inside it or in application-supplied code.
- Add tests for failure, success, single notification, continued readiness after diagnostics, and any new cross-platform public contract. Follow `.agents/skills/android-ui-testing/SKILL.md` for instrumentation changes.
