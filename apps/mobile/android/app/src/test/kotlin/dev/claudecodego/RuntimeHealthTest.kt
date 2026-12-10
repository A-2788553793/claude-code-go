package dev.claudecodego

import org.junit.Assert.*
import org.junit.Test
import java.net.ServerSocket
import java.net.InetAddress
import java.net.Socket

class RuntimeHealthTest {
    @Test fun diagnosticsAreBoundedAndSecretsNeverLeaveMemory() {
        val secret = "fixture-token-1234567890"
        val log = RuntimeDiagnostics(listOf(secret))
        log.drain(("token=$secret\nAuthorization: Bearer another-secret\n" + "x".repeat(9000) + "\n" + "ordinary line\n").byteInputStream())
        val text = log.snapshot(); assertFalse(text.contains(secret)); assertFalse(text.contains("another-secret")); assertTrue(text.contains("ordinary line")); assertTrue(text.length < 4096)
    }
    @Test fun occupiedPortIsReportedWithoutTakingOverListener() {
        ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { listener ->
            assertEquals("port_in_use", assertThrows(NativeFailure::class.java) { RuntimeHealth.requireFreePort(listener.localPort) }.code)
            assertFalse(listener.isClosed)
        }
    }
    @Test fun closedListenerIsAvailableAfterRecentConnectionTeardown() {
        val listener = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"))
        val port = listener.localPort
        val server = Thread {
            listener.accept().use { it.getOutputStream().write(byteArrayOf(1)) }
            listener.close()
        }.apply { start() }
        Socket().use { client ->
            client.connect(java.net.InetSocketAddress("127.0.0.1", port), 1000)
            while (client.getInputStream().read() >= 0) { }
        }
        server.join(2000)
        assertFalse("fixture listener did not close", server.isAlive)
        RuntimeHealth.requireFreePort(port)
    }
    private data class Seen(val target: String, val authorization: String?)
    /** Minimal HTTP fixture: answers each connection via [respond] until the listener closes. */
    private fun serve(listener: ServerSocket, seen: MutableList<Seen>, respond: (String) -> Pair<Int, String>): Thread = Thread {
        while (true) {
            val socket = try { listener.accept() } catch (_: Exception) { break }
            socket.use {
                val reader = it.getInputStream().bufferedReader()
                val target = (reader.readLine() ?: return@use).split(' ').getOrElse(1) { "" }
                var authorization: String? = null
                while (true) { val line = reader.readLine() ?: break; if (line.isEmpty()) break; if (line.startsWith("Authorization:", ignoreCase = true)) authorization = line.substringAfter(':').trim() }
                synchronized(seen) { seen.add(Seen(target, authorization)) }
                val (status, body) = respond(target)
                it.getOutputStream().write(("HTTP/1.1 $status X\r\nContent-Type: application/json\r\nContent-Length: " + body.toByteArray().size + "\r\nConnection: close\r\n\r\n" + body).toByteArray())
            }
        }
    }.apply { isDaemon = true; start() }
    private fun nonceOf(target: String) = target.substringAfter("nonce=", "")
    @Test fun proofMatchesBridgeHmacContract() {
        // Cross-checked independently: HMAC-SHA256(key=token, msg="claude-code-go-health:" + nonce), lowercase hex.
        assertEquals("bece0b5bb8990cf1650fef491ecc98d2c32bae1b472da7086848c75a4f59c852",
            RuntimeHealth.expectedProof("fixture-token-1234567890", "ab".repeat(32)))
        val a = RuntimeHealth.newNonce(); val b = RuntimeHealth.newNonce()
        assertTrue(Regex("[0-9a-f]{64}").matches(a)); assertNotEquals(a, b)
    }
    @Test fun healthVerifiesChallengeBeforeSendingToken() {
        val token = "fixture-token-1234567890"
        val seen = mutableListOf<Seen>()
        ServerSocket(0, 4, InetAddress.getByName("127.0.0.1")).use { listener ->
            val server = serve(listener, seen) { target ->
                if (target.startsWith("/v1/challenge?")) 200 to "{\"proof\":\"" + RuntimeHealth.expectedProof(token, nonceOf(target)) + "\"}"
                else if (target == "/v1/health") 200 to "{\"ok\":true}" else 404 to "{}"
            }
            assertTrue(RuntimeHealth.check(listener.localPort, token))
            listener.close(); server.join(2000)
        }
        assertEquals(2, seen.size)
        assertTrue(seen[0].target.startsWith("/v1/challenge?nonce="))
        assertTrue(Regex("[0-9a-f]{64}").matches(nonceOf(seen[0].target)))
        assertNull("challenge must be unauthenticated", seen[0].authorization)
        assertEquals("/v1/health", seen[1].target)
        assertEquals("Bearer $token", seen[1].authorization)
    }
    @Test fun impostorListenerNeverReceivesToken() {
        val token = "fixture-token-1234567890"
        val responses = listOf<(String) -> Pair<Int, String>>(
            { _ -> 200 to "{\"ok\":true}" },                                   // legacy-style health on every path
            { _ -> 200 to "{\"proof\":\"" + "0".repeat(64) + "\"}" },        // wrong proof
            { t -> 200 to "{\"proof\":\"" + RuntimeHealth.expectedProof("other-token-123456789", nonceOf(t)) + "\"}" },
            { _ -> 404 to "{}" },
        )
        for (respond in responses) {
            val seen = mutableListOf<Seen>()
            ServerSocket(0, 4, InetAddress.getByName("127.0.0.1")).use { listener ->
                val server = serve(listener, seen, respond)
                assertFalse(RuntimeHealth.check(listener.localPort, token))
                listener.close(); server.join(2000)
            }
            assertEquals(1, seen.size)
            assertTrue(seen.all { it.authorization == null && !it.target.contains(token) })
        }
    }
    @Test fun healthFailsWhenAuthenticatedHealthIsNotOk() {
        val token = "fixture-token-1234567890"
        ServerSocket(0, 4, InetAddress.getByName("127.0.0.1")).use { listener ->
            val server = serve(listener, mutableListOf()) { target ->
                if (target.startsWith("/v1/challenge?")) 200 to "{\"proof\":\"" + RuntimeHealth.expectedProof(token, nonceOf(target)) + "\"}"
                else 401 to "{\"ok\":false}"
            }
            assertFalse(RuntimeHealth.check(listener.localPort, token))
            listener.close(); server.join(2000)
        }
    }
}
