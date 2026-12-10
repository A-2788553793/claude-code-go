package dev.claudecodego

import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.Closeable
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** Deliberately small HTTP/1.1 subset: one authenticated POST per connection, no chunking. */
class LoopbackRpcServer(private val token: String, val port: Int, val executor: PhoneExecutor) : Closeable {
    private val server = ServerSocket()
    private val workers = ThreadPoolExecutor(2, 4, 30, TimeUnit.SECONDS, ArrayBlockingQueue(12))
    private val deadlines = java.util.concurrent.Executors.newSingleThreadScheduledExecutor()
    @Volatile private var closed = false
    fun start() {
        // Permit a stopped instance to restart after completed HTTP connections (TIME_WAIT).
        // SO_REUSEADDR does not permit taking over another live listening socket.
        server.reuseAddress = true
        server.bind(java.net.InetSocketAddress(InetAddress.getByName("127.0.0.1"), port), 12)
        Thread({
            while (!closed) {
                val socket = try { server.accept() } catch (_: Exception) { break }
                try { workers.execute { serve(socket) } } catch (_: Exception) { socket.close() }
            }
        }, "phone-rpc-accept").apply { isDaemon = true; start() }
    }
    private fun serve(socket: Socket) {
        socket.use {
            socket.soTimeout = 5000
            val expires = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
            val totalDeadline = deadlines.schedule({ runCatching { socket.close() } }, 75, TimeUnit.SECONDS)
            fun boundReadTime() {
                val remaining = TimeUnit.NANOSECONDS.toMillis(expires - System.nanoTime())
                if (remaining <= 0) throw NativeFailure("read_timeout", "Request read deadline exceeded")
                socket.soTimeout = remaining.coerceAtMost(5000).toInt().coerceAtLeast(1)
            }
            try {
                val input = BufferedInputStream(socket.getInputStream())
                var consumed = 0
                fun line(): String {
                    val data = java.io.ByteArrayOutputStream()
                    while (true) {
                        if (++consumed > 16384) throw NativeFailure("headers_too_large", "Header limit exceeded")
                        boundReadTime()
                        val c = input.read()
                        if (c < 0) throw NativeFailure("bad_request", "Incomplete HTTP request")
                        if (c == 10) break
                        if (c != 13) data.write(c)
                    }
                    return data.toString(Charsets.US_ASCII.name())
                }
                if (line() != "POST /rpc HTTP/1.1") { respond(socket, 404, error("not_found", "Use POST /rpc")); return }
                val headers = mutableMapOf<String, String>()
                while (true) {
                    val row = line(); if (row.isEmpty()) break
                    val split = row.indexOf(':')
                    if (split <= 0) throw NativeFailure("bad_request", "Invalid header")
                    val name = row.substring(0, split).lowercase()
                    if (headers.containsKey(name)) throw NativeFailure("bad_request", "Duplicate headers are not supported")
                    headers[name] = row.substring(split + 1).trim()
                }
                if (!RpcPolicy.secureEquals(headers["authorization"] ?: "", "Bearer $token")) { respond(socket, 401, error("auth_required", "Valid bearer token required")); return }
                if (headers.containsKey("origin")) { respond(socket, 403, error("browser_origin", "Browser requests are not accepted by native RPC")); return }
                if (headers.containsKey("transfer-encoding")) throw NativeFailure("bad_request", "Transfer encoding is not supported")
                if (headers["content-type"]?.substringBefore(';')?.trim()?.lowercase() != "application/json") { respond(socket, 415, error("content_type", "Use application/json")); return }
                val size = headers["content-length"]?.toIntOrNull() ?: throw NativeFailure("bad_request", "Content-Length required")
                if (size !in 2..RpcPolicy.MAX_BODY) { respond(socket, 413, error("body_size", "Request body limit exceeded")); return }
                val data = ByteArray(size); var offset = 0
                while (offset < size) { boundReadTime(); val n = input.read(data, offset, size - offset); if (n < 0) throw NativeFailure("bad_request", "Incomplete body"); offset += n }
                val decoder = Charsets.UTF_8.newDecoder().onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
                val request = JSONObject(decoder.decode(java.nio.ByteBuffer.wrap(data)).toString())
                respond(socket, 200, executor.execute(request).toString())
            } catch (e: Exception) {
                try { respond(socket, 400, error((e as? NativeFailure)?.code ?: "bad_request", (e as? NativeFailure)?.message ?: "Invalid RPC request")) } catch (_: Exception) {}
            } finally { totalDeadline.cancel(false) }
        }
    }
    private fun respond(socket: Socket, status: Int, body: String) {
        val data = body.toByteArray(Charsets.UTF_8)
        val head = "HTTP/1.1 $status RPC\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: ${data.size}\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
        socket.getOutputStream().apply { write(head.toByteArray(Charsets.US_ASCII)); write(data); flush() }
    }
    private fun error(code: String, message: String) = JSONObject().put("ok", false).put("channel", "none").put("error", JSONObject().put("code", code).put("message", message)).toString()
    override fun close() { closed = true; server.close(); workers.shutdownNow(); deadlines.shutdownNow() }
}
