package example.riveassets.demo

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Rect
import android.graphics.RectF
import android.os.SystemClock
import android.util.Log
import android.view.accessibility.AccessibilityNodeInfo
import androidx.test.core.app.ActivityScenario
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import java.io.File
import kotlin.math.roundToInt
import org.junit.Assert.assertTrue
import org.junit.Assert.fail

/**
 * Exercise actual pointer input and rendered pixels, not a mocked Rive instance
 * or only initial Compose labels. Wait for real UI state with bounded deadlines.
 */
internal class RiveUiTestHarness {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    val device = UiDevice.getInstance(instrumentation)
    val density: Float get() = context.resources.displayMetrics.density
    private var lastObservation = "No rendered pixel samples"

    fun run(activity: Class<out Activity>, name: String, fixture: String? = null, body: () -> Unit) {
        val intent = Intent(context, activity).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (fixture != null) intent.putExtra("fixture", fixture)
        ActivityScenario.launch<Activity>(intent).use {
            try {
                body()
            } catch (failure: Throwable) {
                // Save while the failing scene is still visible, before close().
                runCatching {
                    val supplied = InstrumentationRegistry.getArguments().getString("additionalTestOutputDir")
                    @Suppress("DEPRECATION")
                    val dir = supplied?.let(::File)
                        ?: File(requireNotNull(context.externalMediaDirs.firstOrNull()), "additional_test_output")
                    check(dir.isDirectory || dir.mkdirs()) { "Could not create $dir" }
                    screenshot().useBitmap { bitmap ->
                        val out = File(dir, "$name.png")
                        out.outputStream().use { check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) }
                        Log.i("RiveUiTest", "Captured failure screenshot: ${out.absolutePath}")
                    }
                }.onFailure { Log.w("RiveUiTest", "Could not save failure screenshot", it) }
                Log.e("RiveUiTest", "Last pixel observation: $lastObservation")
                throw failure
            }
        }
    }

    fun await(description: String, timeoutMs: Long = 20_000, predicate: () -> Boolean) {
        val deadline = SystemClock.elapsedRealtime() + timeoutMs
        do {
            if (predicate()) return
            SystemClock.sleep(100)
        } while (SystemClock.elapsedRealtime() < deadline)
        fail("Timed out waiting for $description")
    }

    fun awaitText(value: String) = await("visible text '$value'") { device.hasObject(By.text(value)) }
    fun tag(name: String): UiObject2 {
        await("test tag '$name'") { device.hasObject(By.res(name)) }
        return requireNotNull(device.findObject(By.res(name)))
    }

    fun tapText(value: String) {
        awaitText(value)
        requireNotNull(device.findObject(By.text(value))).click()
    }

    fun visibleCanvas(name: String, expectedAspect: Float, towardTop: Boolean = false): Rect {
        // The example is scrollable. On short screens the independent view
        // can be clipped; scroll in the padding, not the Rive hit target.
        repeat(4) {
            val current = device.findObject(By.res(name))?.visibleBounds
            if (current != null && current.height() > 0 &&
                kotlin.math.abs(current.width().toFloat() / current.height() - expectedAspect) < 0.03f
            ) return current
            val x = (device.displayWidth * 0.045f).roundToInt()
            val bottom = (device.displayHeight * 0.84).toInt()
            val top = (device.displayHeight * 0.30).toInt()
            device.swipe(x, if (towardTop) top else bottom, x, if (towardTop) bottom else top, 30)
        }
        val result = tag(name).visibleBounds
        assertTrue("Entire canvas '$name' must be visible: $result", result.height() > 0 &&
            kotlin.math.abs(result.width().toFloat() / result.height() - expectedAspect) < 0.03f)
        return result
    }

    private fun screenshot(): Bitmap = requireNotNull(instrumentation.uiAutomation.takeScreenshot()) {
        "Could not capture Android display"
    }

    private inline fun <T> Bitmap.useBitmap(block: (Bitmap) -> T): T = try { block(this) } finally { recycle() }

    /** Contain fit: derive real authored content bounds from measured view size. */
    private fun artboard(bounds: Rect, ratio: Float): RectF {
        val width = minOf(bounds.width().toFloat(), bounds.height() * ratio)
        val height = width / ratio
        val left = bounds.exactCenterX() - width / 2
        val top = bounds.exactCenterY() - height / 2
        return RectF(left, top, left + width, top + height)
    }

    private fun color(bitmap: Bitmap, bounds: RectF, x: Float, y: Float): Int =
        bitmap.getPixel((bounds.left + x * bounds.width()).roundToInt(), (bounds.top + y * bounds.height()).roundToInt())

    private fun luminance(color: Int): Float =
        (Color.red(color) + Color.green(color) + Color.blue(color)) / 3f

    private fun rgb(color: Int): String = "#%06X".format(color and 0xFFFFFF)

    private val starX = listOf(0.309f, 0.397f, 0.485f, 0.572f, 0.659f)

    fun assertStars(name: String, count: Int) {
        await("$name renders $count filled stars") {
            val node = device.findObject(By.res(name)) ?: return@await false
            val bounds = artboard(node.visibleBounds, 2f)
            if (bounds.width() < 100 || bounds.height() < 50) return@await false
            screenshot().useBitmap { bitmap ->
                // A real black artboard must already be visible. Empty/loading
                // Compose states or white app background cannot pass.
                val background = color(bitmap, bounds, 0.12f, 0.12f)
                val centers = starX.map { color(bitmap, bounds, it, 0.513f) }
                lastObservation = "$name expected=$count tag=${node.visibleBounds} artboard=$bounds " +
                    "screen=${bitmap.width}x${bitmap.height} bg=${rgb(background)} centers=${centers.map(::rgb)}"
                luminance(background) < 45 &&
                    centers.withIndex().all { (index, color) ->
                        val value = luminance(color)
                        if (index < count) value > 185 else value < 95
                    }
            }
        }
        Log.i("RiveUiTest", "$name rendered $count filled stars")
    }

    fun tapStar(name: String, rating: Int) {
        val bounds = artboard(tag(name).visibleBounds, 2f)
        val x = (bounds.left + starX[rating - 1] * bounds.width()).roundToInt()
        val y = (bounds.top + 0.513f * bounds.height()).roundToInt()
        assertTrue("Authored star pointer injection", device.click(x, y))
    }

    @Suppress("DEPRECATION")
    private fun findSlider(node: AccessibilityNodeInfo?): Float? {
        if (node == null) return null
        try {
            if (node.viewIdResourceName == "rating-slider") return node.rangeInfo?.current
            for (index in 0 until node.childCount) {
                findSlider(node.getChild(index))?.let { return it }
            }
            return null
        } finally {
            node.recycle()
        }
    }

    fun assertSlider(rating: Int) = await("native slider accessibility value $rating") {
        val value = findSlider(instrumentation.uiAutomation.rootInActiveWindow)
        value != null && kotlin.math.abs(value - rating) < 0.01f
    }

    fun tapSlider(rating: Int) {
        val bounds = tag("rating-slider").visibleBounds
        // Material3 slider uses discrete 0...5 steps. Leave space at both
        // screen edges while choosing the centre of the last step's hit band.
        val fraction = if (rating == 5) 0.96f else if (rating == 0) 0.04f else rating / 5f
        assertTrue("Native Compose slider pointer injection", device.click(
            (bounds.left + bounds.width() * fraction).roundToInt(), bounds.centerY()
        ))
    }

    fun awaitStation() {
        await("station artboard draws its authored green navigation sign") {
            val node = device.findObject(By.res("station-canvas")) ?: return@await false
            val bounds = artboard(node.visibleBounds, 360f / 640f)
            if (bounds.width() < 100 || bounds.height() < 100) return@await false
            screenshot().useBitmap { bitmap ->
                val value = color(bitmap, bounds, 0.15f, 0.53f)
                lastObservation = "station tag=${node.visibleBounds} artboard=$bounds " +
                    "screen=${bitmap.width}x${bitmap.height} sign=${rgb(value)}"
                Color.green(value) > 100 && Color.green(value) > Color.red(value) &&
                    Color.red(value) > Color.blue(value)
            }
        }
    }

    fun tapStation(next: Boolean) {
        val bounds = artboard(tag("station-canvas").visibleBounds, 360f / 640f)
        val x = if (next) 0.892f else 0.108f
        assertTrue("Authored station arrow pointer injection", device.click(
            (bounds.left + bounds.width() * x).roundToInt(),
            (bounds.top + bounds.height() * 0.522f).roundToInt()
        ))
    }

    fun assertTriggerCounts(next: Int, previous: Int) =
        awaitText("Next: $next Previous: $previous Replaced: 0")

    /** Verify absence of queued/replayed callbacks over an observation window. */
    fun assertTriggerCountsStay(next: Int, previous: Int) {
        val expected = "Next: $next Previous: $previous Replaced: 0"
        assertTriggerCounts(next, previous)
        val deadline = SystemClock.elapsedRealtime() + 1_500
        do {
            assertTrue("Unexpected Trigger callback while expecting '$expected'", device.hasObject(By.text(expected)))
            SystemClock.sleep(100)
        } while (SystemClock.elapsedRealtime() < deadline)
    }
}
