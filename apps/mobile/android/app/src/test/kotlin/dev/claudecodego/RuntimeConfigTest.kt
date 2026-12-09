package dev.claudecodego

import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class RuntimeConfigTest {
    @get:Rule val temp = TemporaryFolder()
    private val token = "fixture-token-1234567890"
    @Test fun missingRuntimeIsExplicit() {
        val error = assertThrows(NativeFailure::class.java) { RuntimeConfig.from(mapOf("bridgeToken" to token), temp.root) }
        assertEquals("runtime_missing", error.code)
    }
    @Test fun nativeRuntimeKeepsSecretsOutOfCommand() {
        val node = temp.newFile("node").apply { setExecutable(true) }
        val bridge = temp.newFile("bridge.mjs")
        val config = RuntimeConfig.from(mapOf("bridgeToken" to token, "nodePath" to node.path, "bridgePath" to bridge.path), temp.root)
        assertEquals(listOf(node.path, bridge.path), config.command())
        assertFalse(config.command().joinToString().contains(token))
    }
    @Test fun prootRuntimeUsesGuestPathsAndAppHomeBind() {
        val root = temp.newFolder("rootfs")
        java.io.File(root, "usr/bin").mkdirs(); java.io.File(root, "opt").mkdirs()
        java.io.File(root, "usr/bin/node").createNewFile(); java.io.File(root, "opt/bridge.mjs").createNewFile()
        val proot = temp.newFile("proot").apply { setExecutable(true) }
        val config = RuntimeConfig.from(mapOf("bridgeToken" to token, "rootfsPath" to root.path, "prootPath" to proot.path, "bridgePath" to "/opt/bridge.mjs"), temp.root)
        assertEquals(proot.path, config.command().first())
        assertEquals(listOf("/usr/bin/node", "/opt/bridge.mjs"), config.command().takeLast(2))
        assertTrue(config.command().contains(config.home + ":/claude-code-go"))
    }
    @Test fun guestTraversalIsRejected() {
        val root = temp.newFolder("rootfs")
        val proot = temp.newFile("proot").apply { setExecutable(true) }
        java.io.File(root, "usr/bin").mkdirs(); java.io.File(root, "usr/bin/node").createNewFile()
        val error = assertThrows(NativeFailure::class.java) { RuntimeConfig.from(mapOf("bridgeToken" to token, "rootfsPath" to root.path, "prootPath" to proot.path, "bridgePath" to "/../bridge"), temp.root) }
        assertEquals("invalid_path", error.code)
    }
}
