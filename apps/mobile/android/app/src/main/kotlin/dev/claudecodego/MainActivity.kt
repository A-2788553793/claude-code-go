package dev.claudecodego

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

class MainActivity : FlutterActivity() {
    private var methods: MethodChannel? = null
    private var events: EventChannel? = null
    private val worker = Executors.newFixedThreadPool(2)
    /** Serial executor for runtime/install control so start/stop requests keep their order. */
    private val controlExecutor = Executors.newSingleThreadExecutor()
    /** Results waiting on the single in-flight POST_NOTIFICATIONS request (main thread only). */
    private val pendingNotificationResults = mutableListOf<MethodChannel.Result>()
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        NativeHub.initialize(applicationContext)
        methods = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.claudecodego/native")
        events = EventChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.claudecodego/events")
        events?.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
                NativeHub.eventSink = sink
                sink.success(mapOf("type" to "capabilities", "payload" to NativeHub.capabilities()))
                sink.success(mapOf("type" to "bootstrap", "payload" to NativeHub.installer.status()))
                sink.success(mapOf("type" to "runtime", "payload" to RuntimeService.status()))
            }
            override fun onCancel(arguments: Any?) { NativeHub.eventSink = null }
        })
        methods?.setMethodCallHandler(::handle)
    }
    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
        fun text(key: String) = args[key] as? String ?: ""
        fun number(key: String, fallback: Int) = (args[key] as? Number)?.toInt() ?: fallback
        try {
            when(call.method) {
                "outputStatus" -> control(result) { NativeHub.output.status() }
                "syncOutput" -> {
                    worker.execute { NativeHub.output.sync() }
                    result.success(emptyMap<String,Any>())
                }
                "requestStorage" -> {
                    if (Build.VERSION.SDK_INT >= 30) startActivity(Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,android.net.Uri.parse("package:$packageName")))
                    else requestPermissions(arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE,Manifest.permission.READ_EXTERNAL_STORAGE),9003)
                    result.success(emptyMap<String,Any>())
                }
                "mtInfo" -> control(result) { FileOpener.mtInfo(this) }
                "listOutput" -> control(result) { FileOpener.listOutput(text("path")) }
                "statFiles" -> control(result) { (args["paths"] as? List<*>)?.filterIsInstance<String>()?.associateWith { FileOpener.resolve(it) != null } }
                "openFile","shareFile","openOutput","openUrl" -> {
                    FileOpener.launch(this,call.method,text("path"))
                    result.success(emptyMap<String,Any>())
                }
                "capabilities" -> result.success(NativeHub.capabilities())
                "requestNotificationPermission" -> requestNotificationPermission(result)
                // Runtime/install control touches the disk (manifest, rootfs checks, DNS file, state
                // file); run it in order on a background thread and reply on the main thread.
                "runtimeStatus" -> control(result) { RuntimeService.status() }
                "runtimeInstallStatus" -> control(result) { mapOf("bootstrap" to NativeHub.installer.status()) }
                "installManagedRuntime" -> control(result) {
                    if (!NativeHub.installer.isInstalling()) {
                        NativeHub.installer.begin()
                        try { startForegroundService(Intent(this, RuntimeInstallService::class.java).putExtra("generation", NativeHub.installer.generation())) }
                        catch (e: Exception) { NativeHub.installer.launchFailed(); throw e }
                    }
                    mapOf("bootstrap" to NativeHub.installer.status())
                }
                "cancelRuntimeInstall" -> control(result) { mapOf("bootstrap" to NativeHub.installer.cancel()) }
                "startManagedRuntime" -> control(result) {
                    val config = RuntimeConfig.managed(NativeHub.installer, java.io.File(applicationInfo.nativeLibraryDir), text("bridgeToken"), number("port", 8765))
                    RuntimeService.launch(this, config, true, RpcPolicy.token(text("phoneRpcToken")), number("phoneRpcPort", 8766))
                }
                "openAccessibilitySettings" -> { startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)); result.success(mapOf("state" to "settings_opened")) }
                "requestScreenCapture" -> result.success(mapOf("state" to if (Build.VERSION.SDK_INT < 30) "unsupported_api_media_projection_not_implemented" else if (PhoneAccessibilityService.current == null) "enable_accessibility" else "accessibility_screenshot_available"))
                "requestShizuku" -> result.success(NativeHub.privileges.requestShizuku())
                "requestRoot" -> result.success(NativeHub.privileges.requestRoot(args["enabled"] != false))
                "startPhoneRpc" -> result.success(NativeHub.startRpc(text("token"), number("port", 8766)))
                "stopPhoneRpc" -> { NativeHub.stopRpc(); result.success(mapOf("ok" to true)) }
                "startRuntime" -> control(result) {
                    val config = RuntimeConfig.from(args, filesDir)
                    RuntimeService.launch(this, config, false, text("phoneRpcToken").takeIf { it.isNotEmpty() }, number("phoneRpcPort", 8766))
                }
                "stopRuntime" -> control(result) {
                    RuntimeService.markStopping(); stopService(Intent(this, RuntimeService::class.java))
                    mapOf("running" to false, "state" to "stopping")
                }
                "execute" -> worker.execute {
                    try {
                        val reply = NativeHub.jsonToNative(NativeHub.execute(JSONObject(args)))
                        runOnUiThread { result.success(reply) }
                    } catch (e: Exception) { runOnUiThread { result.error((e as? NativeFailure)?.code ?: "native_error", (e as? NativeFailure)?.message ?: "Native operation failed", null) } }
                }
                else -> result.notImplemented()
            }
        } catch(e: Exception) { result.error((e as? NativeFailure)?.code ?: "native_error", (e as? NativeFailure)?.message ?: "Native operation failed", null) }
    }
    private fun control(result: MethodChannel.Result, block: () -> Any?) {
        try {
            controlExecutor.execute {
                val reply = try { Result.success(block()) } catch (e: Exception) { Result.failure(e) }
                runOnUiThread {
                    reply.fold({ result.success(it) }, { e -> result.error((e as? NativeFailure)?.code ?: "native_error", (e as? NativeFailure)?.message ?: "Native operation failed", null) })
                }
            }
        } catch (_: RejectedExecutionException) { result.error("native_error", "Activity is closing", null) }
    }
    private fun notificationsGranted(): Boolean = Build.VERSION.SDK_INT < 33 ||
        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
    /** Replies {"granted": Boolean}. Concurrent calls share one system prompt. */
    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (notificationsGranted()) { result.success(mapOf("granted" to true)); return }
        pendingNotificationResults.add(result)
        if (pendingNotificationResults.size == 1) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), NOTIFICATION_PERMISSION_REQUEST)
        }
    }
    private fun completeNotificationRequests(granted: Boolean) {
        val waiting = pendingNotificationResults.toList(); pendingNotificationResults.clear()
        waiting.forEach { it.success(mapOf("granted" to granted)) }
    }
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != NOTIFICATION_PERMISSION_REQUEST) return
        // An interrupted request reports empty results; fall back to the actual permission state.
        completeNotificationRequests(notificationsGranted())
    }
    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        completeNotificationRequests(notificationsGranted())
        methods?.setMethodCallHandler(null); events?.setStreamHandler(null); NativeHub.eventSink = null
        methods = null; events = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
    override fun onResume() {
        super.onResume()
        worker.execute { NativeHub.output.sync() }
    }
    override fun onDestroy() { worker.shutdown(); controlExecutor.shutdown(); super.onDestroy() }
    private companion object { const val NOTIFICATION_PERMISSION_REQUEST = 4201 }
}
