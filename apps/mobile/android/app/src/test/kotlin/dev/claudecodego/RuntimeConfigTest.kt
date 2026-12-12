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
        assertTrue(config.command().contains("--kill-on-exit"))
        assertEquals(listOf("/usr/bin/node", "/opt/bridge.mjs"), config.command().takeLast(2))
        assertTrue(config.command().contains(config.home + ":/claude-code-go"))
    }
    @Test fun managedEnvironmentUsesPackagedLoaderAndPersistentWorkspace() {
        val config = RuntimeConfig("/private/versions/v/rootfs", "/opt/bridge.js", token, 8765, "/opt/node/bin/node", "/native/libccg_proot.so", "/private/runtime", "/native/libccg_loader.so", "/opt/claude/bin/claude", "/private/runtime/workspace")
        val environment = config.environment("fixture-phone-token-123456", 8766, "/private/cache")
        assertEquals("/native/libccg_loader.so", environment["PROOT_LOADER"])
        assertEquals("/private/cache", environment["PROOT_TMP_DIR"])
        assertEquals("/opt/claude/bin/claude", environment["CLAUDE_EXECUTABLE"])
        assertEquals("/workspace", environment["BRIDGE_WORKSPACE_ROOT"])
        assertTrue(environment["PATH"]!!.startsWith("/opt/node/bin:"))
        assertTrue(config.command().contains("/private/runtime/workspace:/workspace"))
        assertFalse(config.command().joinToString().contains(token))
    }
    @Test fun outputMountPreservesWorkspace() {
        val config = RuntimeConfig("/root", "/bridge", token, 8765, "/node", "/proot", "/home",
            workspace="/private/workspace",output="/private/output")
        assertTrue(config.command().containsAll(listOf("/private/workspace:/workspace","/private/output:/output")))
    }
    @Test fun updatesOnlyManagedInstructions() {
        val store = ManagedRuntimeStore(temp.newFolder("store"))
        val rules = java.io.File(store.home,"claude/CLAUDE.md")
        rules.parentFile.mkdirs()
        rules.writeText("custom instructions")
        store.seedRules()
        rules.appendText("after")
        val expected = rules.readText()
        store.seedRules()
        assertEquals(expected,rules.readText())
        assertTrue(expected.startsWith("custom instructions") && expected.contains("/output") && expected.endsWith("after"))
    }
    @Test fun resolvesFilesInsideDeliveryRootsOnly() {
        val workspace = temp.newFolder("workspace")
        val output = temp.newFolder("output")
        val file = temp.newFile("workspace/index.html")
        assertEquals(file,resolveDelivery("/workspace/index.html",workspace,output))
        assertNull(resolveDelivery("/output/../workspace/index.html",workspace,output))
        assertNull(resolveDelivery("/etc/passwd",workspace,output))
        val link = java.io.File(output,"link")
        java.nio.file.Files.createSymbolicLink(link.toPath(),temp.newFile("outside").toPath())
        assertNull(resolveDelivery("/output/link",workspace,output))
    }
    @Test fun guestTraversalIsRejected() {
        val root = temp.newFolder("rootfs")
        val proot = temp.newFile("proot").apply { setExecutable(true) }
        java.io.File(root, "usr/bin").mkdirs(); java.io.File(root, "usr/bin/node").createNewFile()
        val error = assertThrows(NativeFailure::class.java) { RuntimeConfig.from(mapOf("bridgeToken" to token, "rootfsPath" to root.path, "prootPath" to proot.path, "bridgePath" to "/../bridge"), temp.root) }
        assertEquals("invalid_path", error.code)
    }
}
