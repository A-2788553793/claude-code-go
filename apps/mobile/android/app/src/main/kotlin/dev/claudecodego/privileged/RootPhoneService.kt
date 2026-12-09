package dev.claudecodego.privileged

import android.content.Intent
import android.os.IBinder
import com.topjohnwu.superuser.ipc.RootService
import dev.claudecodego.BoundedShell
import dev.claudecodego.IShellService

class RootPhoneService : RootService() {
    override fun onBind(intent: Intent): IBinder {
        val ownerUid = packageManager.getApplicationInfo(packageName, 0).uid
        return object : IShellService.Stub() {
            override fun identity(): String { BoundedShell.enforceCaller(ownerUid); return BoundedShell.identity() }
            override fun execute(command: String, timeoutMs: Int, maxBytes: Int): String {
                BoundedShell.enforceCaller(ownerUid); return BoundedShell.execute(command, timeoutMs, maxBytes)
            }
            override fun destroy() { BoundedShell.enforceCaller(ownerUid); stopSelf() }
        }
    }
}
