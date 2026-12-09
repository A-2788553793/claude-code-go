package dev.claudecodego

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.os.IBinder
import com.topjohnwu.superuser.ipc.RootService
import dev.claudecodego.privileged.RootPhoneService
import dev.claudecodego.privileged.ShizukuShellService
import org.json.JSONObject
import rikka.shizuku.Shizuku

class PrivilegedChannels(private val context: Context) {
    @Volatile var rootEnabled = false
        private set
    @Volatile private var root: IShellService? = null
    @Volatile private var shizuku: IShellService? = null
    @Volatile private var rootUid = -1
    @Volatile private var shizukuUid = -1
    @Volatile private var rootRequested = false
    @Volatile private var shizukuRequested = false
    private val userArgs = Shizuku.UserServiceArgs(ComponentName(context, ShizukuShellService::class.java))
        .daemon(false).processNameSuffix("phone_shell").version(1).tag("claude-code-go-phone")
    private val rootConnection = connection(true)
    private val shizukuConnection = connection(false)
    private val permissionListener = Shizuku.OnRequestPermissionResultListener { code, result ->
        if (code == 71 && result == PackageManager.PERMISSION_GRANTED) bindShizuku()
        NativeHub.emit("capabilities", NativeHub.capabilities())
    }
    private val deadListener = Shizuku.OnBinderDeadListener { shizuku = null; shizukuUid = -1; shizukuRequested = false; NativeHub.emit("capabilities", NativeHub.capabilities()) }
    init { Shizuku.addRequestPermissionResultListener(permissionListener); Shizuku.addBinderDeadListener(deadListener) }
    private fun connection(isRoot: Boolean) = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName, binder: IBinder) {
            try {
                val service = IShellService.Stub.asInterface(binder)
                val uid = JSONObject(service.identity()).getInt("uid")
                if (isRoot) {
                    if (!rootEnabled || uid != 0) { RootService.unbind(this); rootRequested = false; return }
                    root = service; rootUid = uid
                } else { shizuku = service; shizukuUid = uid }
                binder.linkToDeath({ if (isRoot) { root = null; rootUid = -1; rootRequested = false } else { shizuku = null; shizukuUid = -1; shizukuRequested = false }; NativeHub.emit("capabilities", NativeHub.capabilities()) }, 0)
            } catch (_: Exception) { if (isRoot) { root = null; rootUid = -1; rootRequested = false } else { shizuku = null; shizukuUid = -1; shizukuRequested = false } }
            NativeHub.emit("capabilities", NativeHub.capabilities())
        }
        override fun onServiceDisconnected(name: ComponentName) { if (isRoot) { root = null; rootUid = -1; rootRequested = false } else { shizuku = null; shizukuUid = -1; shizukuRequested = false }; NativeHub.emit("capabilities", NativeHub.capabilities()) }
    }
    fun rootAvailable() = rootEnabled && rootUid == 0 && root?.asBinder()?.isBinderAlive == true
    fun shizukuAvailable() = shizukuUid in listOf(0, 2000) && shizuku?.asBinder()?.isBinderAlive == true && runCatching { Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED }.getOrDefault(false)
    fun rootState() = if (!rootEnabled) "disabled" else if (rootAvailable()) "connected_uid_0" else if (rootRequested) "permission_or_bind_pending" else "unavailable"
    fun shizukuState() = if (shizukuAvailable()) "connected_uid_$shizukuUid" else if (!Shizuku.pingBinder()) "service_not_running" else if (runCatching { Shizuku.checkSelfPermission() }.getOrDefault(-1) != PackageManager.PERMISSION_GRANTED) "permission_required" else "user_service_not_connected"
    fun requestRoot(enabled: Boolean): Map<String, Any> {
        rootEnabled = enabled
        if (!enabled) {
            if (rootRequested) runCatching { RootService.unbind(rootConnection) }
            rootRequested = false; root = null; rootUid = -1
        } else if (!rootRequested) {
            rootRequested = true
            try { RootService.bind(Intent(context, RootPhoneService::class.java), rootConnection) } catch (_: Exception) { rootRequested = false }
            NativeHub.main.postDelayed({ if (!rootAvailable()) { rootRequested = false; NativeHub.emit("capabilities", NativeHub.capabilities()) } }, 30000)
        }
        return mapOf("state" to rootState(), "enabled" to rootEnabled)
    }
    fun requestShizuku(): Map<String, Any> {
        if (!Shizuku.pingBinder()) return mapOf("state" to "service_not_running")
        if (runCatching { Shizuku.getVersion() }.getOrDefault(0) < 13) return mapOf("state" to "requires_shizuku_v13")
        if (Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED) bindShizuku() else Shizuku.requestPermission(71)
        return mapOf("state" to shizukuState())
    }
    private fun bindShizuku() {
        if (shizukuRequested) return
        shizukuRequested = true
        try { Shizuku.bindUserService(userArgs, shizukuConnection) } catch (_: Exception) { shizukuRequested = false }
        NativeHub.main.postDelayed({ if (!shizukuAvailable()) { shizukuRequested = false; NativeHub.emit("capabilities", NativeHub.capabilities()) } }, 15000)
    }
    fun execute(channel: String, params: JSONObject): JSONObject {
        val service = when(channel) {
            "root" -> if (rootAvailable()) root else null
            "shizuku" -> if (shizukuAvailable()) shizuku else null
            else -> null
        } ?: throw NativeFailure("capability_unavailable", "Requested privileged channel is not connected and granted")
        val command = params.optString("command")
        val timeout = params.optInt("timeoutMs", 10000)
        if (command.isBlank() || command.toByteArray(Charsets.UTF_8).size > 16384 || command.contains('\u0000') || timeout !in 100..60000)
            throw NativeFailure("invalid_command", "Command size or timeout exceeds bounds")
        return try {
            val result = JSONObject(service.execute(command, timeout, 32768))
            if (result.has("error")) throw NativeFailure(result.optString("error"), "Privileged shell is busy")
            result
        } catch(e: NativeFailure) { throw e } catch (_: Exception) { throw NativeFailure("outcome_unknown", "Privileged service disconnected; inspect state before issuing another command") }
    }
}
