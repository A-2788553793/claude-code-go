package dev.claudecodego

import android.os.Binder
import android.os.Process
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit

/** Used inside shell/root processes only, never inside the Claude or Bridge process. */
object BoundedShell {
    private val lock = Semaphore(1)
    fun identity(): String = JSONObject().put("uid", Process.myUid()).put("pid", Process.myPid()).toString()
    fun enforceCaller(ownerUid: Int) {
        if (ownerUid < 0 || Binder.getCallingUid() != ownerUid) throw SecurityException("Caller UID does not own this service")
    }
    fun execute(command: String, timeoutMs: Int, maxBytes: Int): String {
        if (command.isBlank() || command.toByteArray(Charsets.UTF_8).size > 16384 || command.contains('\u0000')) throw IllegalArgumentException("Invalid command size")
        if (timeoutMs !in 100..60000 || maxBytes !in 1024..65536) throw IllegalArgumentException("Invalid execution bounds")
        if (!lock.tryAcquire()) return JSONObject().put("error", "shell_busy").toString()
        try {
            val child = ProcessBuilder("/system/bin/sh", "-c", command).start()
            val out = Capture(child.inputStream, maxBytes); val err = Capture(child.errorStream, maxBytes)
            val stdout = Thread(out, "shell-stdout").apply { isDaemon = true; start() }
            val stderr = Thread(err, "shell-stderr").apply { isDaemon = true; start() }
            val finished = child.waitFor(timeoutMs.toLong(), TimeUnit.MILLISECONDS)
            if (!finished) { child.destroy(); if (!child.waitFor(200, TimeUnit.MILLISECONDS)) child.destroyForcibly() }
            stdout.join(500); stderr.join(500)
            child.inputStream.close(); child.errorStream.close(); child.outputStream.close()
            return JSONObject().put("uid", Process.myUid()).put("exitCode", if (finished) child.exitValue() else JSONObject.NULL)
                .put("timedOut", !finished).put("stdout", out.text()).put("stderr", err.text())
                .put("truncated", out.truncated || err.truncated).put("descendantCleanupGuaranteed", false).toString()
        } finally { lock.release() }
    }
    private class Capture(private val input: InputStream, private val limit: Int) : Runnable {
        private val bytes = ByteArrayOutputStream()
        @Volatile var truncated = false
        override fun run() {
            try { val buffer = ByteArray(4096); while (true) { val n = input.read(buffer); if (n < 0) break
                synchronized(bytes) { val keep = minOf(n, limit - bytes.size()); if (keep > 0) bytes.write(buffer, 0, keep); if (keep < n) truncated = true }
            } } catch (_: Exception) { /* Process exited or deadline closed its pipes. */ }
        }
        fun text(): String = synchronized(bytes) { bytes.toString(Charsets.UTF_8.name()) }
    }
}
