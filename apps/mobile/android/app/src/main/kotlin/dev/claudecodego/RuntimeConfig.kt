package dev.claudecodego

import org.json.JSONObject
import java.io.File

data class RuntimeConfig(val rootfsPath: String?, val bridgePath: String, val bridgeToken: String,
    val port: Int, val nodePath: String, val prootPath: String?, val home: String) {
    fun toJson() = JSONObject().put("rootfsPath", rootfsPath).put("bridgePath", bridgePath).put("bridgeToken", bridgeToken)
        .put("port", port).put("nodePath", nodePath).put("prootPath", prootPath).put("home", home)
    fun command(): List<String> {
        if (rootfsPath == null) return listOf(nodePath, bridgePath)
        return listOf(prootPath!!, "--link2symlink", "-0", "-r", rootfsPath, "-b", "/dev", "-b", "/proc", "-b", "/sys", "-b", "$home:/claude-code-go", "-w", "/claude-code-go", nodePath, bridgePath)
    }
    companion object {
        fun from(args: Map<*, *>, filesDir: File): RuntimeConfig {
            fun optional(name: String) = (args[name] as? String)?.takeIf { it.isNotBlank() }
            val token = RpcPolicy.token(optional("bridgeToken") ?: "")
            val bridge = optional("bridgePath") ?: throw NativeFailure("runtime_missing", "Configure an existing Bridge entrypoint; no runtime is bundled")
            val root = optional("rootfsPath")?.let { absolute(it, "rootfsPath").also { f -> if (!f.isDirectory) throw NativeFailure("runtime_missing", "Configured Ubuntu rootfs directory is missing") }.canonicalPath }
            val node = optional("nodePath") ?: if (root != null) "/usr/bin/node" else throw NativeFailure("runtime_missing", "Configure an existing executable Android native Node or Ubuntu rootfs")
            val proot = if (root != null) absolute(optional("prootPath") ?: throw NativeFailure("runtime_missing", "Configure an existing Android PRoot executable"), "prootPath").also { if (!it.isFile || !it.canExecute()) throw NativeFailure("runtime_missing", "PRoot executable is missing or not executable") }.canonicalPath else null
            if (root == null) {
                val n = absolute(node, "nodePath"); val b = absolute(bridge, "bridgePath")
                if (!n.isFile || !n.canExecute() || !b.isFile) throw NativeFailure("runtime_missing", "Native Node executable or Bridge entrypoint is missing")
            } else {
                for (path in listOf(node, bridge)) {
                    if (!path.startsWith("/") || path.split('/').contains("..")) throw NativeFailure("invalid_path", "Guest paths must be absolute without parent traversal")
                    val file = File(root, path.removePrefix("/"))
                    if (!file.isFile) throw NativeFailure("runtime_missing", "Configured Node or Bridge is not present in Ubuntu rootfs")
                }
            }
            val home = File(filesDir, "runtime").apply { mkdirs() }.canonicalPath
            return RuntimeConfig(root, bridge, token, RpcPolicy.port((args["port"] as? Number)?.toInt() ?: 8765), node, proot, home)
        }
        private fun absolute(value: String, name: String): File {
            if (!value.startsWith("/") || value.contains('\u0000') || value.length > 4096) throw NativeFailure("invalid_path", "$name must be an absolute path")
            return File(value)
        }
    }
}
