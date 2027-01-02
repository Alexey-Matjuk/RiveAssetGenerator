package android.util;

import java.util.ArrayList;
import java.util.List;

// Local JVM tests do not have Android's native logger. Record the
// log calls used by the runtime; device builds still use android.util.Log.
public final class Log {
    public static final List<String> warnings = new ArrayList<>();
    public static final List<String> errors = new ArrayList<>();

    public static int e(String tag, String message, Throwable error) {
        errors.add(tag + ": " + message + ": " + error.getMessage());
        return 0;
    }

    public static int w(String tag, String message) {
        warnings.add(tag + ": " + message);
        return 0;
    }
}
