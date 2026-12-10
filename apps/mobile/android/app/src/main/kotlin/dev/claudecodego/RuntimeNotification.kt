package dev.claudecodego

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build

object RuntimeNotification {
    fun foreground(service: Service, id: Int, text: String, action: String, intent: Intent) {
        val manager = service.getSystemService(NotificationManager::class.java)
        // Re-creating an existing channel only updates its user-visible name (follows the app language).
        manager.createNotificationChannel(NotificationChannel("runtime", NativeStrings.get(service, NativeStrings.CHANNEL_NAME), NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(service, 0, Intent(service, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val stop = PendingIntent.getService(service, id, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val notification = Notification.Builder(service, "runtime").setContentTitle("Claude Code Go")
            .setContentText(text).setSmallIcon(R.drawable.ic_launcher).setContentIntent(open)
            .addAction(Notification.Action.Builder(null, action, stop).build()).setOngoing(true).build()
        if (Build.VERSION.SDK_INT >= 34) service.startForeground(id, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        else service.startForeground(id, notification)
    }
}

/**
 * User-visible native strings. The app language is chosen in Flutter and stored by
 * shared_preferences under "flutter.app.language.v1" ("zh" default, or "en").
 */
object NativeStrings {
    const val CHANNEL_NAME = "channel_name"
    const val RUNTIME_STARTING = "runtime_starting"
    const val RUNTIME_RUNNING = "runtime_running"
    const val INSTALLING = "installing"
    const val STOP = "stop"
    const val CANCEL = "cancel"
    private const val PREFS_FILE = "FlutterSharedPreferences"
    private const val LANGUAGE_KEY = "flutter.app.language.v1"
    private val zh = mapOf(
        CHANNEL_NAME to "运行状态",
        RUNTIME_STARTING to "正在启动 Claude Code…",
        RUNTIME_RUNNING to "Claude Code 正在运行",
        INSTALLING to "正在安装运行环境…",
        STOP to "停止",
        CANCEL to "取消",
    )
    private val en = mapOf(
        CHANNEL_NAME to "Runtime status",
        RUNTIME_STARTING to "Starting Claude Code…",
        RUNTIME_RUNNING to "Claude Code is running",
        INSTALLING to "Installing runtime…",
        STOP to "Stop",
        CANCEL to "Cancel",
    )
    fun language(context: Context): String = try {
        val value = context.getSharedPreferences(PREFS_FILE, Context.MODE_PRIVATE).getString(LANGUAGE_KEY, null)
        if (value == "en") "en" else "zh"
    } catch (_: Exception) { "zh" }
    fun get(context: Context, key: String): String = forLanguage(language(context), key)
    fun forLanguage(language: String, key: String): String = (if (language == "en") en else zh)[key] ?: en[key] ?: key
}
