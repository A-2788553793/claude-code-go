package dev.claudecodego

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class BootstrapManifestTest {
    private fun fixture(): JSONObject = JSONObject().put("schemaVersion", 1).put("runtimeVersion", "0.2.0").put("abi", "x86_64")
        .put("archive", JSONObject().put("asset", "bootstrap/runtime.payload").put("sha256", "a".repeat(64)).put("bytes", 200).put("unpackedBytes", 1024))
        .put("entrypoints", JSONObject().put("node", "/opt/node/bin/node").put("bridge", "/opt/bridge.js").put("claude", "/opt/claude/bin/claude"))
        .put("proot", JSONObject().put("executable", "libccg_proot.so").put("loader", "libccg_loader.so"))
    @Test fun manifestRoundTrip() { val manifest = BootstrapManifest.parse(fixture().toString()); assertEquals(manifest, BootstrapManifest.parse(manifest.toJson().toString())); assertTrue(manifest.installId.startsWith("0.2.0-x86_64-")) }
    @Test fun manifestRejectsSchemaAbiPathsAndHashes() {
        val cases = listOf(fixture().put("schemaVersion", 1.5), fixture().also { it.getJSONObject("archive").put("bytes", 10.5) }, fixture().put("schemaVersion", 9), fixture().put("abi", "armeabi-v7a"), fixture().also { it.getJSONObject("entrypoints").put("node", "/../node") }, fixture().also { it.getJSONObject("archive").put("sha256", "abc") }, fixture().also { it.getJSONObject("archive").put("asset", "bootstrap/runtime.tar.gz") }, fixture().also { it.getJSONObject("archive").put("asset", "https://server/archive") }, fixture().also { it.getJSONObject("proot").put("executable", "../../proot") })
        cases.forEach { assertEquals("invalid_manifest", assertThrows(NativeFailure::class.java) { BootstrapManifest.parse(it.toString()) }.code) }
    }
    @Test fun stateHasStableChannelShapeAndBoundedProgress() {
        val map = BootstrapState("extracting", "rootfs", "Installing", 5.0, 100, 200).toMap()
        assertEquals(1.0, map["progress"]); assertEquals("extracting", map["state"]); assertEquals(100L, map["bytes"])
        assertTrue(map.keys.containsAll(listOf("phase", "message", "errorCode", "installedVersion", "availableBytes")))
    }
}
