package dev.claudecodego

import org.json.JSONObject

/** APK-owned contract. No URLs, shell fragments, or caller-supplied executable names. */
data class BootstrapManifest(
    val runtimeVersion: String, val abi: String, val asset: String, val sha256: String,
    val bytes: Long, val unpackedBytes: Long, val node: String, val bridge: String,
    val claude: String, val proot: String, val loader: String
) {
    val installId: String get() = runtimeVersion + "-" + abi + "-" + sha256.take(16)
    fun toJson(): JSONObject = JSONObject().put("schemaVersion", 1).put("runtimeVersion", runtimeVersion).put("abi", abi)
        .put("archive", JSONObject().put("asset", asset).put("sha256", sha256).put("bytes", bytes).put("unpackedBytes", unpackedBytes))
        .put("entrypoints", JSONObject().put("node", node).put("bridge", bridge).put("claude", claude))
        .put("proot", JSONObject().put("executable", proot).put("loader", loader))
    companion object {
        fun parse(text: String): BootstrapManifest {
            try {
                val o = JSONObject(text)
                require(o.get("schemaVersion") is Number && o.get("schemaVersion").toString() == "1")
                val version = o.getString("runtimeVersion")
                require(Regex("[0-9]+[.][0-9]+[.][0-9]+(?:-[A-Za-z0-9.-]+)?").matches(version))
                val abi = o.getString("abi"); require(abi in setOf("arm64-v8a", "x86_64"))
                val a = o.getJSONObject("archive"); val e = o.getJSONObject("entrypoints"); val p = o.getJSONObject("proot")
                val hash = a.getString("sha256"); require(Regex("[a-f0-9]{64}").matches(hash))
                fun integer(key: String): Long {
                    val value = a.get(key)
                    require(value is Number && Regex("[0-9]+").matches(value.toString()))
                    return value.toString().toLong()
                }
                val bytes = integer("bytes"); val unpacked = integer("unpackedBytes")
                require(bytes in 1..(8L shl 30) && unpacked in 1..(32L shl 30))
                require(a.getString("asset") == "bootstrap/runtime.payload")
                require(p.getString("executable") == "libccg_proot.so" && p.getString("loader") == "libccg_loader.so")
                val node = guestPath(e.getString("node")); val bridge = guestPath(e.getString("bridge")); val claude = guestPath(e.getString("claude"))
                return BootstrapManifest(version, abi, a.getString("asset"), hash, bytes, unpacked, node, bridge, claude, p.getString("executable"), p.getString("loader"))
            } catch (e: Exception) {
                throw NativeFailure("invalid_manifest", "Bundled runtime manifest is invalid")
            }
        }
        fun guestPath(value: String): String {
            if (!value.startsWith("/") || value.length > 4096 || value.contains('\u0000') || value.split('/').any { it == ".." || it == "." })
                throw NativeFailure("invalid_path", "Guest paths must be absolute without traversal")
            return value
        }
    }
}

data class BootstrapState(
    val state: String = "not_installed", val phase: String = "idle", val message: String = "Install the bundled runtime to begin",
    val progress: Double = 0.0, val bytes: Long = 0, val totalBytes: Long = 0,
    val errorCode: String? = null, val installedVersion: String? = null, val availableBytes: Long? = null
) {
    fun toMap(): Map<String, Any?> = mapOf("state" to state, "phase" to phase, "message" to message,
        "progress" to progress.coerceIn(0.0, 1.0), "bytes" to bytes, "totalBytes" to totalBytes,
        "errorCode" to errorCode, "installedVersion" to installedVersion, "availableBytes" to availableBytes)
}
