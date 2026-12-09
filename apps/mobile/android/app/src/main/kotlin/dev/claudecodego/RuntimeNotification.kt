package dev.claudecodego

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build

object RuntimeNotification {
    fun foreground(service: Service, id: Int, text: String, action: String, intent: Intent) {
        val manager = service.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel("runtime", "Local development runtime", NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(service, 0, Intent(service, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val stop = PendingIntent.getService(service, id, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val notification = Notification.Builder(service, "runtime").setContentTitle("Claude Code Go")
            .setContentText(text).setSmallIcon(R.drawable.ic_launcher).setContentIntent(open)
            .addAction(Notification.Action.Builder(null, action, stop).build()).setOngoing(true).build()
        if (Build.VERSION.SDK_INT >= 34) service.startForeground(id, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        else service.startForeground(id, notification)
    }
}
