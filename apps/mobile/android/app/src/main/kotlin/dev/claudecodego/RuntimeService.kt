package dev.claudecodego

import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.IBinder
import android.os.PowerManager
import android.os.SystemClock
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

private fun terminateRuntimeProcess(process: Process) {
    if (!process.isAlive) return
    process.destroy()
    try {
        if (!process.waitFor(4, TimeUnit.SECONDS)) {
            process.destroyForcibly()
            process.waitFor(2, TimeUnit.SECONDS)
        }
    } catch (_: InterruptedException) {
        process.destroyForcibly()
        Thread.currentThread().interrupt()
    }
}

class RuntimeService : Service() {
    private val worker = Executors.newSingleThreadExecutor()
    @Volatile private var process: Process? = null
    @Volatile private var stopping = false
    private var started = false
    private var wakeLock: PowerManager.WakeLock? = null
    override fun onCreate() {
        super.onCreate(); serviceActive = true; NativeHub.initialize(applicationContext)
        RuntimeNotification.foreground(this, 101, NativeStrings.get(this, NativeStrings.RUNTIME_STARTING), NativeStrings.get(this, NativeStrings.STOP), Intent(this, RuntimeService::class.java).setAction("stop"))
    }
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == "stop") { stopSelf(); return START_NOT_STICKY }
        if (started) return START_NOT_STICKY
        val raw = intent?.getStringExtra("config")
        if (raw == null) { update(false, "stopped", "Restart the runtime explicitly after process recovery"); stopSelf(); return START_NOT_STICKY }
        started = true
        worker.execute {
            var drain: Thread? = null
            var diagnostics: RuntimeDiagnostics? = null
            try {
                val json = JSONObject(raw)
                val base = if (intent?.getBooleanExtra("managed", false) == true) RuntimeConfig.managed(NativeHub.installer, File(applicationInfo.nativeLibraryDir), json.getString("bridgeToken"), json.getInt("port"))
                    else RuntimeConfig.from(NativeHub.jsonToNative(json) as Map<*, *>, filesDir)
                val config = if (base.output != null) NativeHub.output.configure(base) else base
                networkWarning = config.networkWarning
                if (stopping) return@execute
                val builder = config.builder(cacheDir.path, NativeHub.runtimePhoneToken(), NativeHub.rpc?.port ?: 8766)
                val log = RuntimeDiagnostics(builder.environment().filterKeys { Regex("(?i)token|key|secret|password").containsMatchIn(it) }.values.toList())
                diagnostics = log
                // A stop followed by a start must not overlap the old Bridge: wait (bounded) for it to exit.
                awaitPreviousExit()
                if (stopping) return@execute
                // Never let another listener answer for the Bridge: the port must be free before launch.
                RuntimeHealth.requireFreePort(config.port)
                val child = builder.start(); process = child; lastProcess = child
                if (stopping) { terminateRuntimeProcess(child); return@execute }
                drain = Thread({ log.drain(child.inputStream) }, "runtime-output").apply { isDaemon = true; start() }
                wakeLock = getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "claudecodego:runtime").apply { setReferenceCounted(false); acquire(60 * 60 * 1000L) }
                update(true, "starting", "Waiting for authenticated Bridge health")
                val deadline = SystemClock.elapsedRealtime() + 60_000
                var healthy = false
                while (!stopping && child.isAlive && SystemClock.elapsedRealtime() < deadline) {
                    if (RuntimeHealth.check(config.port, config.bridgeToken)) { healthy = true; break }
                    Thread.sleep(200)
                }
                if (stopping) return@execute
                if (!child.isAlive) {
                    drain.join(1000)
                    update(false, "exited", "Runtime exited before Bridge health (" + child.exitValue() + ")", diagnostic = diagnostics.snapshot())
                    return@execute
                }
                if (!healthy) throw NativeFailure("health_timeout", "Authenticated Bridge health did not become ready within 60 seconds")
                update(true, "running", "Authenticated Bridge is ready" + (networkWarning?.let { "; " + it } ?: ""), true)
                RuntimeNotification.foreground(this, 101, NativeStrings.get(this, NativeStrings.RUNTIME_RUNNING), NativeStrings.get(this, NativeStrings.STOP), Intent(this, RuntimeService::class.java).setAction("stop"))
                if (config.output != null && !NativeHub.output.direct) {
                    while (!child.waitFor(4,java.util.concurrent.TimeUnit.SECONDS) && !stopping) NativeHub.output.sync()
                    NativeHub.output.sync()
                }
                val code = child.waitFor(); drain.join(1000)
                if (!stopping) update(false, "exited", "Runtime process exited ($code)", diagnostic = diagnostics.snapshot())
            } catch (e: Exception) {
                if (!stopping) update(false, "error", (e as? NativeFailure)?.message ?: "Runtime launch failed; check packaged ABI and executables", diagnostic = diagnostics?.snapshot(), code = (e as? NativeFailure)?.code ?: "launch_failed")
            } finally {
                process?.let(::terminateRuntimeProcess); process = null
                drain?.join(1000); releaseWakeLock()
                // After onDestroy a newer service instance may already be starting; do not stop it.
                if (!stopping) stopSelf()
            }
        }
        return START_NOT_STICKY
    }
    /** Runs on the service worker, never the main thread. */
    private fun awaitPreviousExit() {
        val previous = lastProcess ?: return
        if (!previous.isAlive) { lastProcess = null; return }
        update(false, "starting", "Waiting for the previous runtime to exit")
        try {
            if (!previous.waitFor(PREVIOUS_EXIT_TIMEOUT_SECONDS, TimeUnit.SECONDS)) {
                previous.destroyForcibly()
                if (!previous.waitFor(3, TimeUnit.SECONDS)) throw NativeFailure("runtime_stopping", "Previous runtime did not exit in time; try starting again shortly")
            }
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            throw NativeFailure("runtime_stopping", "Interrupted while waiting for the previous runtime to exit")
        }
        if (lastProcess === previous) lastProcess = null
    }
    override fun onBind(intent: Intent?): IBinder? = null
    override fun onDestroy() {
        stopping = true
        process?.destroy()
        NativeHub.stopRpc()
        // Do not interrupt waitFor/finally: let PRoot handle SIGTERM and reap
        // tracees before the bounded force-kill fallback is considered.
        releaseWakeLock(); worker.shutdown()
        if (state == "running" || state == "starting" || state == "stopping") update(false, "stopped", "Runtime service stopped")
        releaseLaunch(); super.onDestroy()
    }
    private fun releaseWakeLock() { wakeLock?.let { if (it.isHeld) it.release() }; wakeLock = null }
    companion object {
        @Volatile private var serviceActive = false
        @Volatile private var running = false
        @Volatile private var healthy = false
        @Volatile private var state = "stopped"
        @Volatile private var message = "Local runtime is stopped"
        @Volatile private var diagnostic: String? = null
        @Volatile private var errorCode: String? = null
        @Volatile private var networkWarning: String? = null
        private var launchFingerprint: String? = null
        /** Most recent Bridge process, kept across service instances so a restart can await its exit. */
        @Volatile private var lastProcess: Process? = null
        private const val PREVIOUS_EXIT_TIMEOUT_SECONDS = 8L
        /** True while a runtime service exists or a launch/stop is in flight. */
        fun isActive(): Boolean = serviceActive || state in setOf("starting", "running", "stopping")
        /** Called when the user requests a stop so an immediate start reports runtime_stopping instead of the old status. */
        @Synchronized fun markStopping() {
            if (serviceActive && (state == "running" || state == "starting")) update(false, "stopping", "Stopping local runtime")
        }
        @Synchronized private fun releaseLaunch() { serviceActive = false; launchFingerprint = null }
        @Synchronized private fun update(active: Boolean, next: String, info: String, ready: Boolean = false, diagnostic: String? = null, code: String? = null) {
            running = active; healthy = ready; state = next; message = info; this.diagnostic = diagnostic; errorCode = code
            NativeHub.emit("runtime", status())
        }
        @Synchronized fun launch(context: Context, config: RuntimeConfig, managed: Boolean, phoneToken: String?, phonePort: Int): Map<String, Any?> {
            phoneToken?.let { RpcPolicy.token(it) }; RpcPolicy.port(phonePort)
            val identity = config.toJson().apply { remove("networkWarning") }
            val fingerprint = RpcPolicy.fingerprint("runtime", identity.put("managed", managed)
                .put("phoneToken", phoneToken ?: NativeHub.runtimePhoneToken()).put("phonePort", if (phoneToken == null) NativeHub.rpc?.port ?: phonePort else phonePort))
            if (state in setOf("starting", "running")) {
                if (launchFingerprint == fingerprint) return status()
                throw NativeFailure("runtime_conflict", "Existing runtime uses a different configuration or token")
            }
            if (serviceActive || state == "stopping") throw NativeFailure("runtime_stopping", "Previous runtime is still stopping")
            // Never connect-probe here: the service worker checks the port is free, waits for any
            // previous process to exit, and verifies Bridge health by challenge-response.
            if (phoneToken != null) {
                if (phonePort == config.port) throw NativeFailure("invalid_port", "Bridge and phone RPC require distinct ports")
                NativeHub.startRpc(phoneToken, phonePort)
            }
            networkWarning = config.networkWarning
            launchFingerprint = fingerprint
            update(false, "starting", "Launching local runtime")
            try { context.startForegroundService(Intent(context, RuntimeService::class.java).putExtra("config", config.toJson().toString()).putExtra("managed", managed)) }
            catch (_: Exception) { NativeHub.stopRpc(); launchFingerprint = null; update(false, "error", "Foreground runtime service did not start", code = "service_start_failed"); throw NativeFailure("service_start_failed", "Foreground runtime service did not start") }
            return status()
        }
        fun status(): Map<String, Any?> = mapOf("running" to running, "healthy" to healthy, "state" to state, "message" to message,
            "rpcPort" to (NativeHub.rpc?.port ?: 8766), "networkWarning" to networkWarning, "diagnostic" to diagnostic, "errorCode" to errorCode, "bootstrap" to NativeHub.installer.status())
    }
}
