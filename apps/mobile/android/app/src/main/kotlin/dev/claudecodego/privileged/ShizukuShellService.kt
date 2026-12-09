package dev.claudecodego.privileged

import android.content.Context
import androidx.annotation.Keep
import dev.claudecodego.BoundedShell
import dev.claudecodego.IShellService

/** Shizuku v13 instantiates this Binder using its Context constructor. */
@Keep
class ShizukuShellService @Keep constructor(context: Context) : IShellService.Stub() {
    private val ownerUid = context.applicationInfo.uid
    override fun identity(): String { BoundedShell.enforceCaller(ownerUid); return BoundedShell.identity() }
    override fun execute(command: String, timeoutMs: Int, maxBytes: Int): String {
        BoundedShell.enforceCaller(ownerUid); return BoundedShell.execute(command, timeoutMs, maxBytes)
    }
    override fun destroy() { BoundedShell.enforceCaller(ownerUid); kotlin.system.exitProcess(0) }
}
