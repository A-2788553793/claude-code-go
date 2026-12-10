package dev.claudecodego

import org.json.JSONObject
import java.net.ConnectException
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URL
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

object RuntimeHealth {
    fun requireFreePort(port: Int) {
        val listening = try {
            Socket().use { it.connect(InetSocketAddress(InetAddress.getByName("127.0.0.1"), port), 250); true }
        } catch (_: ConnectException) { false }
        catch (_: Exception) { throw NativeFailure("port_in_use", "Bridge port $port cannot be probed; stop the existing instance or choose another port") }
        if (listening) throw NativeFailure("port_in_use", "Bridge port $port is already used by another app or an old Bridge; stop it or choose another port")
    }
    const val CHALLENGE_CONTEXT = "claude-code-go-health:"
    private val random = SecureRandom()
    /** Fresh 32-byte nonce, lowercase hex (64 chars; the Bridge accepts 16-128). */
    fun newNonce(): String = ByteArray(32).also { random.nextBytes(it) }.toHex()
    /** Lowercase hex HMAC-SHA256(key = token UTF-8, message = CHALLENGE_CONTEXT + nonce). */
    fun expectedProof(token: String, nonce: String): String {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(token.toByteArray(Charsets.UTF_8), "HmacSHA256"))
        return mac.doFinal((CHALLENGE_CONTEXT + nonce).toByteArray(Charsets.UTF_8)).toHex()
    }
    /**
     * Challenge-response health. The token is never sent to a listener until it has proven
     * knowledge of the token via an unauthenticated HMAC challenge; only then is the
     * authenticated /v1/health call made.
     */
    fun check(port: Int, token: String): Boolean = try {
        verifyChallenge(port, token) && authenticatedHealth(port, token)
    } catch (_: Exception) { false }
    fun verifyChallenge(port: Int, token: String): Boolean {
        val nonce = newNonce()
        val body = get(port, "/v1/challenge?nonce=$nonce", null) ?: return false
        val proof = (JSONObject(body).opt("proof") as? String)?.lowercase() ?: return false
        if (proof.length != 64 || proof.any { it !in '0'..'9' && it !in 'a'..'f' }) return false
        return MessageDigest.isEqual(expectedProof(token, nonce).toByteArray(Charsets.US_ASCII), proof.toByteArray(Charsets.US_ASCII))
    }
    private fun authenticatedHealth(port: Int, token: String): Boolean {
        val body = get(port, "/v1/health", token) ?: return false
        return JSONObject(body).opt("ok") == true
    }
    /** Returns the bounded body of a 200 response, or null for any other status. */
    private fun get(port: Int, path: String, token: String?): String? {
        val connection = URL("http://127.0.0.1:$port$path").openConnection() as HttpURLConnection
        return try {
            connection.connectTimeout = 500; connection.readTimeout = 750; connection.instanceFollowRedirects = false
            connection.useCaches = false
            token?.let { connection.setRequestProperty("Authorization", "Bearer $it") }
            connection.setRequestProperty("Accept", "application/json")
            if (connection.responseCode != 200) null
            else connection.inputStream.use { it.readBytesBounded(65536) }.toString(Charsets.UTF_8)
        } finally { connection.disconnect() }
    }
    private fun ByteArray.toHex(): String = joinToString("") { "%02x".format(it) }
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
