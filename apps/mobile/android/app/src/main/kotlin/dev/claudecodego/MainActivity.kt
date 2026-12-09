package dev.claudecodego

import android.content.Intent
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private var methods: MethodChannel? = null
    private var events: EventChannel? = null
    private val worker = Executors.newFixedThreadPool(2)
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
                "capabilities" -> result.success(NativeHub.capabilities())
                "runtimeStatus" -> result.success(RuntimeService.status())
                "runtimeInstallStatus" -> result.success(mapOf("bootstrap" to NativeHub.installer.status()))
                "installManagedRuntime" -> {
                    if (!NativeHub.installer.isInstalling()) {
                        NativeHub.installer.begin()
                        try { startForegroundService(Intent(this, RuntimeInstallService::class.java).putExtra("generation", NativeHub.installer.generation())) }
                        catch (e: Exception) { NativeHub.installer.launchFailed(); throw e }
                    }
                    result.success(mapOf("bootstrap" to NativeHub.installer.status()))
                }
                "cancelRuntimeInstall" -> result.success(mapOf("bootstrap" to NativeHub.installer.cancel()))
                "startManagedRuntime" -> {
                    val config = RuntimeConfig.managed(NativeHub.installer, java.io.File(applicationInfo.nativeLibraryDir), text("bridgeToken"), number("port", 8765))
                    result.success(RuntimeService.launch(this, config, true, RpcPolicy.token(text("phoneRpcToken")), number("phoneRpcPort", 8766)))
                }
                "openAccessibilitySettings" -> { startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)); result.success(mapOf("state" to "settings_opened")) }
                "requestScreenCapture" -> result.success(mapOf("state" to if (Build.VERSION.SDK_INT < 30) "unsupported_api_media_projection_not_implemented" else if (PhoneAccessibilityService.current == null) "enable_accessibility" else "accessibility_screenshot_available"))
                "requestShizuku" -> result.success(NativeHub.privileges.requestShizuku())
                "requestRoot" -> result.success(NativeHub.privileges.requestRoot(args["enabled"] != false))
                "startPhoneRpc" -> result.success(NativeHub.startRpc(text("token"), number("port", 8766)))
                "stopPhoneRpc" -> { NativeHub.stopRpc(); result.success(mapOf("ok" to true)) }
                "startRuntime" -> {
                    val config = RuntimeConfig.from(args, filesDir)
                    result.success(RuntimeService.launch(this, config, false, text("phoneRpcToken").takeIf { it.isNotEmpty() }, number("phoneRpcPort", 8766)))
                }
                "stopRuntime" -> { stopService(Intent(this, RuntimeService::class.java)); result.success(mapOf("running" to false, "state" to "stopping")) }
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
    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        methods?.setMethodCallHandler(null); events?.setStreamHandler(null); NativeHub.eventSink = null
        methods = null; events = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
    override fun onDestroy() { worker.shutdown(); super.onDestroy() }
}
