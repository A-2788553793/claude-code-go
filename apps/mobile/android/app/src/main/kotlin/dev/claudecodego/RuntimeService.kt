package dev.claudecodego

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import org.json.JSONObject
import java.util.concurrent.Executors

class RuntimeService : Service() {
    private val worker = Executors.newSingleThreadExecutor()
    @Volatile private var process: Process? = null
    @Volatile private var stopping = false
    private var wakeLock: PowerManager.WakeLock? = null
    override fun onCreate() {
        super.onCreate(); NativeHub.initialize(applicationContext)
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel("runtime", "Local development runtime", NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val stop = PendingIntent.getService(this, 1, Intent(this, RuntimeService::class.java).setAction("stop"), PendingIntent.FLAG_IMMUTABLE)
        val notification = Notification.Builder(this, "runtime").setContentTitle("Claude Code Go")
            .setContentText("Local runtime active — tap Stop to end").setSmallIcon(R.drawable.ic_launcher)
            .setContentIntent(open).addAction(Notification.Action.Builder(null, "Stop", stop).build()).setOngoing(true).build()
        if (Build.VERSION.SDK_INT >= 34) startForeground(101, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        else startForeground(101, notification)
    }
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == "stop") { stopSelf(); return START_NOT_STICKY }
        val raw = intent?.getStringExtra("config")
        if (raw == null) { update(false, "stopped", "Restart the runtime explicitly after process recovery"); stopSelf(); return START_NOT_STICKY }
        if (process?.isAlive == true || state == "starting") return START_NOT_STICKY
        update(false, "starting", "Launching configured local runtime")
        worker.execute {
            try {
                val json = JSONObject(raw)
                val config = RuntimeConfig.from(NativeHub.jsonToNative(json) as Map<*, *>, filesDir)
                val builder = ProcessBuilder(config.command()).directory(java.io.File(config.home)).redirectErrorStream(true)
                val env = builder.environment()
                env["BRIDGE_TOKEN"] = config.bridgeToken; env["BRIDGE_PORT"] = config.port.toString()
                env["BRIDGE_HOST"] = "127.0.0.1"
                env["HOME"] = if (config.rootfsPath != null) "/claude-code-go" else config.home
                env["BRIDGE_STATE_DIR"] = env["HOME"] + "/state"
                env["CLAUDE_CONFIG_DIR"] = env["HOME"] + "/claude"
                if (config.rootfsPath != null) { env["PROOT_TMP_DIR"] = cacheDir.absolutePath; env["PATH"] = "/usr/local/bin:/usr/bin:/bin:/system/bin" }
                NativeHub.runtimePhoneToken()?.let { env["PHONE_RPC_TOKEN"] = it; env["PHONE_RPC_URL"] = "http://127.0.0.1:${NativeHub.rpc?.port ?: 8766}/rpc" }
                val child = builder.start(); process = child
                if (stopping) { child.destroyForcibly(); return@execute }
                wakeLock = getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "claudecodego:runtime").apply { setReferenceCounted(false); acquire(60 * 60 * 1000L) }
                update(true, "running", "Runtime process started; Bridge health must be checked separately")
                // Drain output without retaining it: child output may contain credentials or prompts.
                val drain = Thread { try { child.inputStream.use { input -> val bytes = ByteArray(8192); while (input.read(bytes) >= 0) { /* discard */ } } } catch (_: Exception) {} }.apply { isDaemon = true; start() }
                val code = child.waitFor(); drain.join(1000)
                update(false, if (stopping) "stopped" else "exited", "Runtime process exited ($code)")
            } catch (e: Exception) { update(false, (e as? NativeFailure)?.code ?: "launch_failed", (e as? NativeFailure)?.message ?: "Runtime launch failed; check executable ABI, paths and Android execution restrictions") }
            finally { process = null; releaseWakeLock(); stopSelf() }
        }
        return START_NOT_STICKY
    }
    override fun onBind(intent: Intent?): IBinder? = null
    override fun onDestroy() {
        stopping = true; process?.destroy(); process?.let { if (it.isAlive) it.destroyForcibly() }
        releaseWakeLock(); worker.shutdownNow(); update(false, "stopped", "Runtime service stopped")
        super.onDestroy()
    }
    private fun releaseWakeLock() { wakeLock?.let { if (it.isHeld) it.release() }; wakeLock = null }
    companion object {
        @Volatile private var running = false
        @Volatile private var state = "not_installed"
        @Volatile private var message = "No bundled Ubuntu/Node runtime. Configure existing runtime paths."
        private fun update(active: Boolean, next: String, info: String) { running = active; state = next; message = info; NativeHub.emit("runtime", status()) }
        fun status(): Map<String, Any> = mapOf("running" to running, "state" to state, "message" to message, "rpcPort" to (NativeHub.rpc?.port ?: 8766))
    }
}
