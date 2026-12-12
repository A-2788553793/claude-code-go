package dev.claudecodego

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

object NativeHub {
    private lateinit var app: Context
    val main = Handler(Looper.getMainLooper())
    @Volatile var eventSink: EventChannel.EventSink? = null
    @Volatile var rpc: LoopbackRpcServer? = null
        private set
    @Volatile private var phoneToken: String? = null
    lateinit var privileges: PrivilegedChannels
        private set
    lateinit var installer: RuntimeInstaller
        private set
    val output by lazy { OutputSync(app,installer.store) }
    fun initialize(context: Context) {
        if (::app.isInitialized) return
        app = context.applicationContext
        privileges = PrivilegedChannels(app)
        installer = RuntimeInstaller(app)
    }
    fun emit(type: String, data: Map<String, Any?>) { main.post { eventSink?.success(mapOf("type" to type, "payload" to data)) } }
    fun capabilities(): Map<String, Any?> = mapOf(
        "accessibility" to (PhoneAccessibilityService.current != null),
        "screenshot" to (Build.VERSION.SDK_INT >= 30 && PhoneAccessibilityService.current != null),
        "shizuku" to privileges.shizukuAvailable(), "root" to privileges.rootAvailable(),
        "rootEnabled" to privileges.rootEnabled, "androidApi" to Build.VERSION.SDK_INT, "platform" to "android",
        "screenshotState" to if (Build.VERSION.SDK_INT < 30) "unsupported_api_media_projection_not_implemented" else if (PhoneAccessibilityService.current == null) "accessibility_disabled" else "available_subject_to_window_policy",
        "shizukuState" to privileges.shizukuState(), "rootState" to privileges.rootState()
    )
    @Synchronized fun startRpc(token: String, port: Int): Map<String, Any> {
        RpcPolicy.token(token); RpcPolicy.port(port)
        rpc?.let {
            if (it.port == port && phoneToken != null && RpcPolicy.secureEquals(phoneToken!!, token)) return mapOf("port" to it.port)
            throw NativeFailure("rpc_running", "Stop the existing RPC instance before replacing its token or port")
        }
        // Each RPC lifecycle gets its own executor and therefore a fresh call ledger.
        val server = LoopbackRpcServer(token, port, PhoneExecutor(app))
        server.start(); rpc = server; phoneToken = token
        emit("phone_rpc", mapOf("running" to true, "port" to port))
        return mapOf("port" to port)
    }
    @Synchronized fun stopRpc() { rpc?.close(); rpc = null; phoneToken = null; emit("phone_rpc", mapOf("running" to false)) }
    fun runtimePhoneToken(): String? = phoneToken
    fun execute(request: JSONObject): JSONObject = (rpc?.executor ?: standaloneExecutor()).execute(request)
    private var directExecutor: PhoneExecutor? = null
    @Synchronized private fun standaloneExecutor(): PhoneExecutor = directExecutor ?: PhoneExecutor(app).also { directExecutor = it }
    fun <T> onMain(block: () -> T): T {
        if (Looper.myLooper() == Looper.getMainLooper()) return block()
        val result = AtomicReference<T>(); val error = AtomicReference<Throwable>(); val done = CountDownLatch(1)
        val cancelled = java.util.concurrent.atomic.AtomicBoolean(false)
        main.post { if (!cancelled.get()) { try { result.set(block()) } catch (t: Throwable) { error.set(t) } finally { done.countDown() } } }
        if (!done.await(5, TimeUnit.SECONDS)) { cancelled.set(true); throw NativeFailure("outcome_unknown", "Main-thread operation timed out; inspect state before another action") }
        error.get()?.let { throw it }; return result.get()
    }
    fun jsonToNative(value: Any?): Any? = when(value) {
        null, JSONObject.NULL -> null
        is JSONObject -> value.keys().asSequence().associateWith { jsonToNative(value.get(it)) }
        is JSONArray -> (0 until value.length()).map { jsonToNative(value.get(it)) }
        else -> value
    }
}
