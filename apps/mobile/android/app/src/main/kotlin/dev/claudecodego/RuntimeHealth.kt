package dev.claudecodego

import org.json.JSONObject
import java.net.ConnectException
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URL

object RuntimeHealth {
    fun requireFreePort(port: Int) {
        val listening = try {
            Socket().use { it.connect(InetSocketAddress(InetAddress.getByName("127.0.0.1"), port), 250); true }
        } catch (_: ConnectException) { false }
        catch (_: Exception) { throw NativeFailure("port_in_use", "Bridge loopback port is already in use or cannot be probed; inspect the existing instance before starting") }
        if (listening) throw NativeFailure("port_in_use", "Bridge loopback port is already in use; inspect the existing instance before starting")
    }
    fun check(port: Int, token: String): Boolean {
        val connection = URL("http://127.0.0.1:$port/v1/health").openConnection() as HttpURLConnection
        return try {
            connection.connectTimeout = 500; connection.readTimeout = 750; connection.instanceFollowRedirects = false
            connection.setRequestProperty("Authorization", "Bearer $token")
            connection.setRequestProperty("Accept", "application/json")
            if (connection.responseCode != 200) false else {
                val bytes = connection.inputStream.use { it.readBytesBounded(65536) }
                JSONObject(bytes.toString(Charsets.UTF_8)).opt("ok") == true
            }
        } catch (_: Exception) { false } finally { connection.disconnect() }
    }
    private fun java.io.InputStream.readBytesBounded(max: Int): ByteArray {
        val output = java.io.ByteArrayOutputStream()
        val buffer = ByteArray(4096)
        while (true) { val n = read(buffer); if (n < 0) break; if (output.size() + n > max) throw java.io.IOException("Health body exceeds bound"); output.write(buffer, 0, n) }
        return output.toByteArray()
    }
}

/** Keep only complete, bounded, redacted lines. Never write child output to logcat or disk. */
class RuntimeDiagnostics(private val secrets: List<String>) {
    private val lines = java.util.ArrayDeque<String>()
    @Synchronized fun line(raw: String) {
        var text = raw
        for (secret in secrets.filter { it.isNotEmpty() }.sortedByDescending { it.length }) text = text.replace(secret, "[redacted]")
        text = text.replace(Regex("""(?i)(bearer\s+)[^\s]+"""), "$1[redacted]")
            .replace(Regex("""(?i)(token|password|api[_-]?key|secret)([\s"':=]+)[^\s,;]+"""), "$1$2[redacted]")
            .replace(Regex("""[\x00-\x08\x0B\x0C\x0E-\x1F]"""), "")
        lines.addLast(text.take(512)); while (lines.size > 8) lines.removeFirst()
    }
    fun drain(input: java.io.InputStream) {
        try { input.bufferedReader().use { reader ->
            val line = StringBuilder(); var oversized = false
            val buffer = CharArray(4096)
            while (true) {
                val n = reader.read(buffer); if (n < 0) break
                for (i in 0 until n) {
                    val c = buffer[i]
                    if (c == '\n') { if (!oversized) line(line.toString()); line.setLength(0); oversized = false }
                    else if (!oversized) { if (line.length >= 8192) { oversized = true; line.setLength(0) } else line.append(c) }
                }
            }
            if (!oversized && line.isNotEmpty()) line(line.toString())
        } } catch (_: Exception) { /* child closure */ }
    }
    @Synchronized fun snapshot(): String = lines.joinToString("\n")
}
