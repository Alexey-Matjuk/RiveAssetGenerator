package android.util;

import java.util.ArrayList;
import java.util.List;

// Local JVM tests do not have Android's native logger. Record only the
// warning call used by the runtime; device builds still use android.util.Log.
public final class Log {
    public static final List<String> warnings = new ArrayList<>();

    public static int w(String tag, String message) {
        warnings.add(tag + ": " + message);
        return 0;
    }
}
