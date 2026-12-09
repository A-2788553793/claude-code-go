package dev.claudecodego

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.graphics.Bitmap
import android.graphics.Path
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.util.Base64
import android.view.Display
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.util.UUID
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit

class PhoneAccessibilityService : AccessibilityService() {
    private val namespace = UUID.randomUUID().toString().take(8)
    private var generation = 0L
    private val nodes = mutableMapOf<String, AccessibilityNodeInfo>()
    override fun onServiceConnected() { current = this; NativeHub.initialize(applicationContext); NativeHub.emit("capabilities", NativeHub.capabilities()) }
    override fun onAccessibilityEvent(event: AccessibilityEvent?) { invalidate() }
    override fun onInterrupt() { invalidate() }
    override fun onDestroy() { current = null; invalidate(); NativeHub.emit("capabilities", NativeHub.capabilities()); super.onDestroy() }
    @Suppress("DEPRECATION") private fun invalidate() { generation++; nodes.values.forEach { it.recycle() }; nodes.clear() }
    fun execute(method: String, params: JSONObject): JSONObject = when(method) {
        "phone_ui_tree" -> NativeHub.onMain { tree() }
        "phone_tap" -> tap(params)
        "phone_swipe" -> swipe(params)
        "phone_input" -> NativeHub.onMain { input(params) }
        "phone_key" -> NativeHub.onMain { key(params) }
        "phone_screenshot" -> screenshot()
        else -> throw NativeFailure("unknown_method", "Unknown accessibility method")
    }
    @Suppress("DEPRECATION") private fun tree(): JSONObject {
        invalidate()
        val root = rootInActiveWindow ?: throw NativeFailure("no_window", "No active accessible window")
        val output = JSONArray()
        fun visit(node: AccessibilityNodeInfo, parent: String?, depth: Int) {
            if (output.length() >= 1200 || depth > 40) { node.recycle(); return }
            val id = "$namespace:$generation:${output.length()}"
            nodes[id] = node
            val rect = Rect(); node.getBoundsInScreen(rect)
            val row = JSONObject().put("nodeId", id).put("parentId", parent ?: JSONObject.NULL)
                .put("className", node.className?.toString() ?: "").put("packageName", node.packageName?.toString() ?: "")
                .put("viewId", node.viewIdResourceName ?: "").put("text", if (node.isPassword) "" else node.text?.toString()?.take(2048) ?: "")
                .put("description", if (node.isPassword) "" else node.contentDescription?.toString()?.take(2048) ?: "")
                .put("clickable", node.isClickable).put("editable", node.isEditable).put("enabled", node.isEnabled)
                .put("password", node.isPassword).put("bounds", JSONObject().put("left", rect.left).put("top", rect.top).put("right", rect.right).put("bottom", rect.bottom))
            output.put(row)
            for (i in 0 until node.childCount.coerceAtMost(200)) node.getChild(i)?.let { visit(it, id, depth + 1) }
        }
        visit(root, null, 0)
        return JSONObject().put("generation", "$namespace:$generation").put("nodes", output).put("truncated", output.length() >= 1200)
    }
    private fun node(id: String): AccessibilityNodeInfo = nodes[id]?.takeIf { it.refresh() }
        ?: throw NativeFailure("stale_node", "Read a new UI tree before using this node ID")
    private fun tap(params: JSONObject): JSONObject {
        val id = params.optString("nodeId")
        if (id.isNotEmpty()) return NativeHub.onMain {
            val success = node(id).performAction(AccessibilityNodeInfo.ACTION_CLICK)
            if (!success) throw NativeFailure("action_rejected", "Node did not accept click")
            JSONObject().put("performed", true).put("verified", false)
        }
        val x = coordinate(params, "x", true); val y = coordinate(params, "y", false)
        return gesture(Path().apply { moveTo(x, y) }, 60)
    }
    private fun swipe(params: JSONObject): JSONObject {
        val x1 = coordinate(params, "x1", true); val y1 = coordinate(params, "y1", false)
        val x2 = coordinate(params, "x2", true); val y2 = coordinate(params, "y2", false)
        val duration = params.optLong("durationMs", 400)
        if (duration !in 100..2000) throw NativeFailure("invalid_duration", "Gesture duration must be 100-2000ms")
        return gesture(Path().apply { moveTo(x1, y1); lineTo(x2, y2) }, duration)
    }
    private fun coordinate(params: JSONObject, name: String, horizontal: Boolean): Float {
        val value = params.optDouble(name, Double.NaN)
        val metrics = resources.displayMetrics
        val limit = if (horizontal) metrics.widthPixels else metrics.heightPixels
        if (!value.isFinite() || value < 0 || value >= limit) throw NativeFailure("invalid_coordinate", "Coordinate is outside the current display")
        return value.toFloat()
    }
    private fun gesture(path: Path, duration: Long): JSONObject {
        val completion = CompletableFuture<Boolean>()
        NativeHub.onMain {
            val gesture = GestureDescription.Builder().addStroke(GestureDescription.StrokeDescription(path, 0, duration)).build()
            val accepted = dispatchGesture(gesture, object : GestureResultCallback() {
                override fun onCompleted(gestureDescription: GestureDescription) { completion.complete(true) }
                override fun onCancelled(gestureDescription: GestureDescription) { completion.complete(false) }
            }, NativeHub.main)
            if (!accepted) completion.complete(false)
        }
        val completed = try { completion.get(duration + 4000, TimeUnit.MILLISECONDS) } catch (_: Exception) { throw NativeFailure("outcome_unknown", "Gesture callback timed out; inspect device state") }
        if (!completed) throw NativeFailure("gesture_cancelled", "Gesture was cancelled; inspect device state")
        return JSONObject().put("performed", true).put("verified", false)
    }
    private fun input(params: JSONObject): JSONObject {
        val text = params.optString("text")
        if (text.length > 16384 || text.contains('\u0000')) throw NativeFailure("invalid_text", "Text must be at most 16384 characters without NUL")
        val id = params.optString("nodeId")
        val target = if (id.isNotEmpty()) node(id) else rootInActiveWindow?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
            ?: throw NativeFailure("no_input", "No focused editable node")
        try {
            if (!target.isEditable || target.isPassword) throw NativeFailure("protected_input", "Select a non-password editable field")
            val bundle = Bundle().apply { putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text) }
            if (!target.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, bundle)) throw NativeFailure("action_rejected", "Field did not accept set-text; custom IME is not implemented")
            return JSONObject().put("performed", true).put("verified", false)
        } finally { if (id.isEmpty()) { @Suppress("DEPRECATION") target.recycle() } }
    }
    private fun key(params: JSONObject): JSONObject {
        val action = when(params.optString("key")) {
            "back" -> GLOBAL_ACTION_BACK; "home" -> GLOBAL_ACTION_HOME
            "recents" -> GLOBAL_ACTION_RECENTS; "notifications" -> GLOBAL_ACTION_NOTIFICATIONS
            else -> throw NativeFailure("invalid_key", "Supported keys: back, home, recents, notifications")
        }
        if (!performGlobalAction(action)) throw NativeFailure("action_rejected", "Global key action was not accepted")
        return JSONObject().put("performed", true).put("verified", false)
    }
    private fun screenshot(): JSONObject {
        if (Build.VERSION.SDK_INT < 30) throw NativeFailure("unsupported_api", "Accessibility screenshot needs Android 11+; MediaProjection is not implemented")
        val complete = CompletableFuture<JSONObject>()
        NativeHub.onMain {
            takeScreenshot(Display.DEFAULT_DISPLAY, mainExecutor, object : TakeScreenshotCallback {
                override fun onSuccess(result: ScreenshotResult) {
                    var bitmap: Bitmap? = null
                    try {
                        val buffer = result.hardwareBuffer
                        bitmap = try {
                            val hardware = Bitmap.wrapHardwareBuffer(buffer, result.colorSpace)
                            try { hardware?.copy(Bitmap.Config.ARGB_8888, false) } finally { hardware?.recycle() }
                        } finally { buffer.close() }
                        val source = bitmap ?: throw NativeFailure("screenshot_failed", "Hardware buffer conversion failed")
                        val scale = minOf(1.0, 1280.0 / maxOf(source.width, source.height))
                        val image = if (scale < 1) Bitmap.createScaledBitmap(source, (source.width * scale).toInt().coerceAtLeast(1), (source.height * scale).toInt().coerceAtLeast(1), true) else source
                        try {
                            val bytes = ByteArrayOutputStream(); image.compress(Bitmap.CompressFormat.PNG, 100, bytes)
                            if (bytes.size() > 1400000) throw NativeFailure("output_limit", "PNG exceeds screenshot output limit")
                            complete.complete(JSONObject().put("base64", Base64.encodeToString(bytes.toByteArray(), Base64.NO_WRAP)).put("mimeType", "image/png").put("width", image.width).put("height", image.height))
                        } finally { if (image !== source) image.recycle() }
                    } catch (e: Exception) { complete.completeExceptionally(e) } finally { bitmap?.recycle() }
                }
                override fun onFailure(errorCode: Int) { complete.completeExceptionally(NativeFailure("screenshot_failed", "Accessibility screenshot error $errorCode; protected windows and OEM restrictions may apply")) }
            })
        }
        return try { complete.get(8, TimeUnit.SECONDS) } catch (e: java.util.concurrent.ExecutionException) { throw (e.cause ?: e) } catch (_: java.util.concurrent.TimeoutException) { throw NativeFailure("screenshot_timeout", "Screenshot timed out") }
    }
    companion object { @Volatile var current: PhoneAccessibilityService? = null; private set }
}
