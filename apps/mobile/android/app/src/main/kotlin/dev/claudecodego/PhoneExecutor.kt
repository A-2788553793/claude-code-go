package dev.claudecodego

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import org.json.JSONArray
import org.json.JSONObject

class PhoneExecutor(private val context: Context) {
    private val ledger = CallLedger()
    fun execute(request: JSONObject): JSONObject {
        val task = request.opt("taskId") as? String ?: ""; val call = request.opt("callId") as? String ?: ""
        var channel = "none"
        fun envelope(ok: Boolean) = JSONObject().put("ok", ok).put("taskId", task).put("callId", call).put("channel", channel)
        try {
            RpcPolicy.requireId(task); RpcPolicy.requireId(call)
            val method = request.getString("method")
            val params = request.optJSONObject("params") ?: throw NativeFailure("invalid_params", "params must be an object")
            return JSONObject(ledger.execute(task, call, RpcPolicy.fingerprint(method, params)) {
                try {
                    val result: JSONObject = when (method) {
                        "phone_capabilities" -> JSONObject(NativeHub.capabilities())
                        "phone_app_list" -> { channel = "intent"; appList() }
                        "phone_open_app" -> { channel = "intent"; openApp(params) }
                        "phone_shell" -> {
                            channel = params.optString("channel")
                            if (channel !in listOf("root", "shizuku")) throw NativeFailure("invalid_channel", "Shell requires an explicit root or shizuku channel")
                            NativeHub.privileges.execute(channel, params)
                        }
                        "phone_ui_tree", "phone_tap", "phone_swipe", "phone_input", "phone_key", "phone_screenshot" -> {
                            channel = "accessibility"
                            val service = PhoneAccessibilityService.current ?: throw NativeFailure("accessibility_disabled", "Enable Claude Code Go accessibility service")
                            service.execute(method, params)
                        }
                        else -> throw NativeFailure("unknown_method", "Unknown native phone method")
                    }
                    val json = envelope(true).put("result", result).toString()
                    if (json.toByteArray(Charsets.UTF_8).size > RpcPolicy.MAX_RESPONSE) throw NativeFailure("output_limit", "Native response exceeded output limit")
                    json
                } catch (e: Exception) {
                    envelope(false).put("error", JSONObject().put("code", (e as? NativeFailure)?.code ?: "native_error")
                        .put("message", (e as? NativeFailure)?.message ?: "Native action failed; inspect device state before a new action")).toString()
                }
            })
        } catch(e: Exception) {
            return envelope(false).put("error", JSONObject().put("code", (e as? NativeFailure)?.code ?: "invalid_request").put("message", (e as? NativeFailure)?.message ?: "Malformed native request"))
        }
    }
    private fun appList(): JSONObject {
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val pm = context.packageManager
        val apps = pm.queryIntentActivities(intent, PackageManager.MATCH_ALL).distinctBy { it.activityInfo.packageName }
            .sortedBy { it.loadLabel(pm).toString().lowercase() }.take(500)
        return JSONObject().put("apps", JSONArray(apps.map { JSONObject().put("name", it.loadLabel(pm).toString()).put("packageName", it.activityInfo.packageName) }))
            .put("visibility", "launcher_apps_only")
    }
    private fun openApp(params: JSONObject): JSONObject {
        val name = params.optString("packageName")
        if (!Regex("[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z0-9_]+)+").matches(name) || name.length > 255)
            throw NativeFailure("invalid_package", "Invalid package name")
        val intent = context.packageManager.getLaunchIntentForPackage(name) ?: throw NativeFailure("app_not_visible", "No visible launcher activity for package")
        // Only PackageManager's explicit launch intent is used; arbitrary extras and URIs are not accepted.
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        NativeHub.onMain { context.startActivity(intent) }
        return JSONObject().put("started", true).put("verified", false).put("packageName", name)
    }
}
