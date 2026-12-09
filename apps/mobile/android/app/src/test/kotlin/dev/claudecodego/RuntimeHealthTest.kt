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
    @Test fun healthRequiresAuthenticatedOkResponse() {
        ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { listener ->
            var authorization = ""
            val server = Thread {
                listener.accept().use { socket ->
                    val reader = socket.getInputStream().bufferedReader()
                    while (true) { val line = reader.readLine() ?: break; if (line.isEmpty()) break; if (line.startsWith("Authorization:")) authorization = line }
                    val body = "{\"ok\":true}"
                    socket.getOutputStream().write(("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: " + body.length + "\r\nConnection: close\r\n\r\n" + body).toByteArray())
                }
            }.apply { start() }
            assertTrue(RuntimeHealth.check(listener.localPort, "fixture-token-1234567890")); server.join(2000)
            assertEquals("Authorization: Bearer fixture-token-1234567890", authorization)
        }
    }
}
