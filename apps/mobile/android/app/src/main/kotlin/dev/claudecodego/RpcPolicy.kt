package dev.claudecodego

import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit

class NativeFailure(val code: String, override val message: String) : RuntimeException(message)

object RpcPolicy {
    const val MAX_BODY = 262144
    const val MAX_RESPONSE = 2 * 1024 * 1024
    private val idPattern = Regex("[A-Za-z0-9_-]{1,128}")
    fun requireId(value: String): String {
        if (!idPattern.matches(value)) throw NativeFailure("invalid_id", "IDs must be 1-128 ASCII letters, digits, underscore or hyphen")
        return value
    }
    fun token(value: String): String {
        if (value.length !in 16..512 || value.any { it <= ' ' || it.code > 126 })
            throw NativeFailure("invalid_token", "Token must contain 16-512 printable non-space ASCII characters")
        return value
    }
    fun port(value: Int): Int {
        if (value !in 1024..65535) throw NativeFailure("invalid_port", "Port must be 1024-65535")
        return value
    }
    fun secureEquals(a: String, b: String): Boolean = MessageDigest.isEqual(a.toByteArray(Charsets.UTF_8), b.toByteArray(Charsets.UTF_8))
    fun canonical(value: Any?): String = when (value) {
        null, JSONObject.NULL -> "null"
        is JSONObject -> value.keys().asSequence().toList().sorted().joinToString(",", "{", "}") { JSONObject.quote(it) + ":" + canonical(value.get(it)) }
        is JSONArray -> (0 until value.length()).joinToString(",", "[", "]") { canonical(value.get(it)) }
        is String -> JSONObject.quote(value)
        is Number, is Boolean -> value.toString()
        else -> throw NativeFailure("invalid_json", "Unsupported JSON value")
    }
    fun fingerprint(method: String, params: JSONObject): String = MessageDigest.getInstance("SHA-256")
        .digest((method + "\n" + canonical(params)).toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(it) }
}

/**
 * Replay ledger for one phone RPC lifecycle. A completed call is retained (and replayed for
 * duplicate requests) for at least [replayWindowMs]; older completed entries are evicted so the
 * ledger never fills up permanently. Pending calls are never evicted and never retried.
 */
class CallLedger(
    private val maxEntries: Int = 512,
    private val maxBytes: Int = 32 * 1024 * 1024,
    private val replayWindowMs: Long = DEFAULT_REPLAY_WINDOW_MS,
    private val clock: () -> Long = { System.nanoTime() / 1_000_000 },
) {
    private class Entry(val hash: String) {
        val response: CompletableFuture<String> = CompletableFuture()
        /** Clock value at completion; null while the action is still running. */
        var completedAt: Long? = null
        var bytes: Int = RpcPolicy.MAX_RESPONSE
    }
    private val entries = LinkedHashMap<String, Entry>()
    private var reservedBytes = 0
    @Synchronized fun size(): Int = entries.size
    /** Caller holds the monitor. Removes completed entries older than the replay window. */
    private fun evictExpired() {
        val now = clock()
        val iterator = entries.values.iterator()
        while (iterator.hasNext()) {
            val entry = iterator.next()
            val completed = entry.completedAt ?: continue
            if (now - completed >= replayWindowMs) { reservedBytes -= entry.bytes; iterator.remove() }
        }
    }
    fun execute(taskId: String, callId: String, hash: String, action: () -> String): String {
        val key = RpcPolicy.requireId(taskId) + ":" + RpcPolicy.requireId(callId)
        val entry: Entry
        val owner: Boolean
        synchronized(this) {
            evictExpired()
            val existing = entries[key]
            if (existing != null) {
                if (existing.hash != hash) throw NativeFailure("call_collision", "Call IDs were already used with a different payload")
                entry = existing; owner = false
            } else {
                if (entries.size >= maxEntries || reservedBytes + RpcPolicy.MAX_RESPONSE > maxBytes)
                    throw NativeFailure("ledger_full", "Too many recent phone actions; wait briefly or restart phone RPC after reviewing existing task outcomes")
                entry = Entry(hash); entries[key] = entry; reservedBytes += RpcPolicy.MAX_RESPONSE; owner = true
            }
        }
        if (owner) {
            // action must convert exceptions into an envelope so an unknown result is retained.
            val result = try { action() } catch (_: Throwable) { "{\"ok\":false,\"error\":{\"code\":\"outcome_unknown\",\"message\":\"Inspect state before issuing a new action\"}}" }
            synchronized(this) {
                val size = result.toByteArray(Charsets.UTF_8).size
                reservedBytes -= entry.bytes - size; entry.bytes = size; entry.completedAt = clock()
            }
            entry.response.complete(result)
        }
        return try { entry.response.get(70, TimeUnit.SECONDS) } catch (_: Exception) {
            throw NativeFailure("outcome_unknown", "Execution is still pending; inspect state before issuing a new action")
        }
    }
    companion object { const val DEFAULT_REPLAY_WINDOW_MS = 10 * 60 * 1000L }
}
