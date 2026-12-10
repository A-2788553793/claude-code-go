package dev.claudecodego

import android.content.Intent
import android.os.Build
import android.os.SystemClock
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.UUID
import java.util.concurrent.TimeUnit
import org.json.JSONObject

/** Real APK assets, real PRoot/Node/Claude ELF, real authenticated Bridge; no mocks or credentials. */
@RunWith(AndroidJUnit4::class)
class ManagedRuntimeSmokeTest {
    private fun ephemeralLoopbackPort(): Int = java.net.ServerSocket(0, 1, java.net.InetAddress.getByName("127.0.0.1")).use { it.localPort }
    private fun await(timeoutMs: Long, description: String, condition: () -> Boolean) {
        val deadline = SystemClock.elapsedRealtime() + timeoutMs
        while (SystemClock.elapsedRealtime() < deadline) { if (condition()) return; Thread.sleep(200) }
        fail(description + ": " + RuntimeService.status())
    }
    private fun assertRpcRejectsWrongToken(port: Int) {
        java.net.Socket().use { socket ->
            socket.connect(java.net.InetSocketAddress("127.0.0.1", port), 1000)
            socket.soTimeout = 3000
            socket.getOutputStream().apply {
                write(("POST /rpc HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer wrong-fixture-token\r\n" +
                    "Content-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}").toByteArray())
                flush()
            }
            val response = socket.getInputStream().readBytes().toString(Charsets.UTF_8)
            assertTrue("Phone RPC must authenticate requests: $response", response.startsWith("HTTP/1.1 401 "))
        }
    }
    private fun runProcess(builder: ProcessBuilder, timeoutSeconds: Long): String {
        val process = builder.start()
        val output = StringBuffer()
        val drain = Thread { process.inputStream.bufferedReader().use { reader ->
            val chunk = CharArray(1024)
            while (true) {
                val n = reader.read(chunk); if (n < 0) break
                synchronized(output) { if (output.length < 32768) output.append(chunk, 0, minOf(n, 32768 - output.length)) }
            }
        } }.apply { isDaemon = true; start() }
        try {
            assertTrue("Guest process timed out: $output", process.waitFor(timeoutSeconds, TimeUnit.SECONDS))
            drain.join(2000)
            assertEquals("Guest process output: $output", 0, process.exitValue())
            return output.toString()
        } finally { if (process.isAlive) process.destroyForcibly(); drain.join(2000) }
    }
    @Test fun installsBundledAssetsRunsNodeBridgeAndOfficialCli() {
        val args = InstrumentationRegistry.getArguments()
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val bridgePort = args.getString("bridgePort")?.toInt() ?: ephemeralLoopbackPort()
        val rpcPort = args.getString("phoneRpcPort")?.toInt() ?: generateSequence { ephemeralLoopbackPort() }.first { it != bridgePort }
        val installTimeout = args.getString("installTimeoutMs", "900000").toLong()
        val bridgeToken = "smoke-bridge-" + UUID.randomUUID()
        val phoneToken = "smoke-phone-" + UUID.randomUUID()
        val scenario = ActivityScenario.launch(RuntimeTestActivity::class.java)
        try {
            val installer = NativeHub.installer
            val manifest = context.assets.open("bootstrap/manifest.json").bufferedReader().use { BootstrapManifest.parse(it.readText()) }
            args.getString("expectedAbi")?.let { assertEquals(it, manifest.abi) }
            assertTrue(manifest.abi in Build.SUPPORTED_64_BIT_ABIS)
            context.assets.open(manifest.asset).use { payload ->
                assertEquals("APK runtime asset must contain gzip bytes", 0x1f, payload.read())
                assertEquals("APK runtime asset must contain gzip bytes", 0x8b, payload.read())
            }
            scenario.onActivity { activity ->
                installer.begin()
                activity.startForegroundService(Intent(activity, RuntimeInstallService::class.java).putExtra("generation", installer.generation()))
                activity.startForegroundService(Intent(activity, RuntimeInstallService::class.java).setAction("cancel"))
            }
            await(30_000, "Cancelled installation did not clean up") { !installer.isInstalling() && installer.status()["state"] == "cancelled" && !RuntimeInstallService.active }
            assertFalse("Cancelled installer foreground service remained active", RuntimeInstallService.active)
            scenario.onActivity { activity -> installer.begin(); activity.startForegroundService(Intent(activity, RuntimeInstallService::class.java).putExtra("generation", installer.generation())) }
            await(installTimeout, "Offline installation did not finish") { !installer.isInstalling() }
            assertEquals(installer.status().toString(), "ready", installer.status()["state"])
            val (installedManifest, root) = installer.installed()
            assertEquals(manifest, installedManifest)
            assertTrue(root.isDirectory)
            val marker = File(installer.store.workspace, ".runtime-smoke-" + UUID.randomUUID()).apply { writeText("persistent-workspace") }
            try {
                scenario.recreate()
                scenario.onActivity { activity -> installer.begin(); activity.startForegroundService(Intent(activity, RuntimeInstallService::class.java).putExtra("generation", installer.generation())) }
                await(installTimeout, "Idempotent reinstall did not finish") { !installer.isInstalling() }
                assertEquals("ready", installer.status()["state"])
                assertEquals("persistent-workspace", marker.readText())
                val config = RuntimeConfig.managed(installer, File(context.applicationInfo.nativeLibraryDir), bridgeToken, bridgePort)
                assertTrue(config.prootPath!!.startsWith(context.applicationInfo.nativeLibraryDir))
                assertEquals(File(context.applicationInfo.nativeLibraryDir, "libccg_loader.so").path, config.loaderPath)
                // Fail fast on actual guest filesystem operations before starting Bridge or Claude.
                val renameOutput = runProcess(config.builder(context.cacheDir.path, arguments = listOf(
                    "/opt/claude-code-go/rename-smoke.mjs", "/workspace"
                )), 30)
                val renameReport = JSONObject(renameOutput.trim())
                assertTrue("Guest rename acceptance failed: $renameOutput", renameReport.getBoolean("ok"))
                assertEquals("Guest rename cases are missing", 7, renameReport.getJSONArray("cases").length())
                scenario.onActivity { activity ->
                    RuntimeService.launch(activity, config, true, phoneToken, rpcPort)
                    assertEquals("starting", RuntimeService.launch(activity, config, true, phoneToken, rpcPort)["state"])
                    assertEquals("runtime_conflict", assertThrows(NativeFailure::class.java) {
                        RuntimeService.launch(activity, config.copy(bridgeToken = "other-token-" + UUID.randomUUID()), true, phoneToken, rpcPort)
                    }.code)
                }
                await(90_000, "Bridge never became healthy") { RuntimeService.status()["healthy"] == true || RuntimeService.status()["state"] in listOf("error", "exited") }
                assertEquals(RuntimeService.status().toString(), true, RuntimeService.status()["healthy"])
                assertTrue(RuntimeHealth.check(bridgePort, bridgeToken))
                assertFalse("Health must authenticate the token", RuntimeHealth.check(bridgePort, "wrong-" + UUID.randomUUID()))
                assertRpcRejectsWrongToken(rpcPort)
                scenario.recreate()
                assertTrue("Activity recreation must not stop Bridge", RuntimeHealth.check(bridgePort, bridgeToken))
                // Exercise executable path from the same manifest/environment as SDK and PTY.
                val version = runProcess(config.builder(context.cacheDir.path, executable = config.claudePath!!, arguments = listOf("--version")), 90)
                assertTrue("Official CLI version is missing: $version", Regex("[0-9]+[.][0-9]+[.][0-9]+").containsMatchIn(version))
                assertTrue("Official CLI identity is missing: $version", version.contains("Claude Code", ignoreCase = true))
                scenario.onActivity { it.stopService(Intent(it, RuntimeService::class.java)) }
                await(10_000, "Service did not stop before payload fixture") {
                    RuntimeService.status()["running"] == false && NativeHub.rpc == null &&
                        !RuntimeHealth.check(bridgePort, bridgeToken)
                }
                assertNull("Stopping the runtime must close its phone RPC listener", NativeHub.rpc)
                // The same port must restart immediately, even after server-active-close HTTP traffic.
                scenario.onActivity { NativeHub.startRpc(phoneToken, rpcPort) }
                assertRpcRejectsWrongToken(rpcPort)
                NativeHub.stopRpc()
                val smokeScript = "/opt/claude-code-go/runtime-smoke.mjs"
                assertTrue("Packaged runtime smoke script is absent", RuntimeArchive.guestFile(root.toPath(), smokeScript).toFile().isFile)
                val smokePort = RpcPolicy.port(args.getString("runtimeSmokePort")?.toInt() ?: generateSequence { ephemeralLoopbackPort() }.first { it != bridgePort && it != rpcPort })
                val builder = config.builder(context.cacheDir.path, arguments = listOf(smokeScript))
                builder.environment()["CCG_SMOKE_PORT"] = smokePort.toString()
                val smokeOutput = runProcess(builder, 180)
                val report = smokeOutput.lineSequence().mapNotNull { runCatching { JSONObject(it) }.getOrNull() }.lastOrNull()
                assertNotNull("Payload smoke JSON report is absent: $smokeOutput", report)
                for (key in listOf("ok", "pty", "bridgeHealth", "authenticated", "bundledSdk"))
                    assertEquals("Payload smoke failed $key: $smokeOutput", true, report!!.opt(key))
                assertTrue("SDK fixture was not contacted", report!!.getInt("fixtureRequests") > 0)
            } finally { assertTrue(marker.delete()) }
        } finally {
            scenario.onActivity { it.stopService(Intent(it, RuntimeService::class.java)); it.stopService(Intent(it, RuntimeInstallService::class.java)) }
            NativeHub.stopRpc(); scenario.close()
        }
    }
}
