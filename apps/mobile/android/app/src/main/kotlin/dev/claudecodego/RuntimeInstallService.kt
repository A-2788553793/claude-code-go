package dev.claudecodego

import android.app.Service
import android.content.Intent
import android.os.IBinder
import android.os.PowerManager
import java.util.concurrent.Executors

/** Installation stays alive across Activity recreation; no implicit retry after process loss. */
class RuntimeInstallService : Service() {
    private val worker = Executors.newSingleThreadExecutor()
    private var wakeLock: PowerManager.WakeLock? = null
    private var ownerGeneration = -1L
    @Volatile private var cancelStartId = 0
    override fun onCreate() {
        super.onCreate(); active = true; NativeHub.initialize(applicationContext)
        RuntimeNotification.foreground(this, 102, NativeStrings.get(this, NativeStrings.INSTALLING), NativeStrings.get(this, NativeStrings.CANCEL), Intent(this, RuntimeInstallService::class.java).setAction("cancel"))
        wakeLock = getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "claudecodego:install").apply {
            setReferenceCounted(false); acquire(30 * 60 * 1000L)
        }
    }
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == "cancel") {
            if (NativeHub.installer.isInstalling()) cancelStartId = startId
            NativeHub.installer.cancel()
            if (!NativeHub.installer.isInstalling()) {
                if (stopSelfResult(maxOf(startId, cancelStartId))) cancelStartId = 0
            }
            return START_NOT_STICKY
        }
        if (intent == null) { stopSelf(); return START_NOT_STICKY }
        val generation = intent.getLongExtra("generation", NativeHub.installer.generation())
        ownerGeneration = generation
        worker.execute {
            try { if (NativeHub.installer.isInstalling() && NativeHub.installer.generation() == generation) NativeHub.installer.perform() }
            finally {
                val stopId = maxOf(startId, cancelStartId)
                if (stopSelfResult(stopId)) cancelStartId = 0
            }
        }
        return START_NOT_STICKY
    }
    override fun onBind(intent: Intent?): IBinder? = null
    override fun onDestroy() {
        NativeHub.installer.cancelGeneration(ownerGeneration)
        worker.shutdownNow(); wakeLock?.let { if (it.isHeld) it.release() }; wakeLock = null
        active = false
        super.onDestroy()
    }
    companion object { @Volatile var active = false; private set }
}
