package dev.claudecodego

import org.json.JSONObject
import java.io.File

/** Paths are host paths except node/bridge/claude when rootfsPath is present. */
data class RuntimeConfig(val rootfsPath: String?, val bridgePath: String, val bridgeToken: String,
    val port: Int, val nodePath: String, val prootPath: String?, val home: String,
    val loaderPath: String? = null, val claudePath: String? = null, val workspace: String? = null,
    val dnsFile: String? = null, val dnsGuestPath: String = "/etc/resolv.conf", val networkWarning: String? = null, val output: String? = null) {
    fun toJson() = JSONObject().put("rootfsPath", rootfsPath).put("bridgePath", bridgePath).put("bridgeToken", bridgeToken)
        .put("port", port).put("nodePath", nodePath).put("prootPath", prootPath).put("home", home)
        .put("loaderPath", loaderPath).put("claudePath", claudePath).put("workspace", workspace)
        .put("dnsFile", dnsFile).put("dnsGuestPath", dnsGuestPath).put("networkWarning", networkWarning)
    fun command(executable: String = nodePath, arguments: List<String> = listOf(bridgePath)): List<String> {
        if (rootfsPath == null) return listOf(executable) + arguments
        val cmd = mutableListOf(prootPath!!, "--link2symlink", "--kill-on-exit", "-0", "-r", rootfsPath,
            "-b", "/dev", "-b", "/proc", "-b", "/sys", "-b", "$home:/claude-code-go")
        workspace?.let { cmd.addAll(listOf("-b", "$it:/workspace")) }
        output?.let { cmd.addAll(listOf("-b", "$it:/output")) }
        dnsFile?.let { cmd.addAll(listOf("-b", "$it:$dnsGuestPath")) }
        cmd.addAll(listOf("-w", if (workspace != null) "/workspace" else "/claude-code-go", executable))
        return cmd + arguments
    }
    fun environment(phoneToken: String? = null, phonePort: Int = 8766, tmpDir: String): Map<String, String> {
        val guestHome = if (rootfsPath != null) "/claude-code-go" else home
        return buildMap {
            put("BRIDGE_TOKEN", bridgeToken); put("BRIDGE_PORT", port.toString()); put("BRIDGE_HOST", "127.0.0.1")
            put("HOME", guestHome); put("BRIDGE_STATE_DIR", "$guestHome/state"); put("CLAUDE_CONFIG_DIR", "$guestHome/claude")
            put("TMPDIR", if (rootfsPath != null) "/tmp" else tmpDir)
            put("TERM", "xterm-256color"); put("LANG", "C.UTF-8")
            if (rootfsPath != null) {
                put("PROOT_TMP_DIR", tmpDir); put("PROOT_NO_SECCOMP", "1")
                put("PATH", "/opt/node/bin:/usr/local/bin:/usr/bin:/bin:/system/bin")
                loaderPath?.let { put("PROOT_LOADER", it) }
            }
            workspace?.let { put("BRIDGE_WORKSPACE_ROOT", if (rootfsPath != null) "/workspace" else it) }
            claudePath?.let { put("CLAUDE_EXECUTABLE", it) }
            phoneToken?.let { put("PHONE_RPC_TOKEN", it); put("PHONE_RPC_URL", "http://127.0.0.1:$phonePort/rpc") }
        }
    }
    fun builder(tmpDir: String, phoneToken: String? = null, phonePort: Int = 8766,
        executable: String = nodePath, arguments: List<String> = listOf(bridgePath)): ProcessBuilder {
        val builder = ProcessBuilder(command(executable, arguments)).directory(File(home)).redirectErrorStream(true)
        builder.environment().apply { remove("LD_PRELOAD"); remove("LD_LIBRARY_PATH"); putAll(environment(phoneToken, phonePort, tmpDir)) }
        return builder
    }
    companion object {
        fun managed(installer: RuntimeInstaller, nativeDir: File, token: String, port: Int): RuntimeConfig {
            val (manifest, root) = installer.installed()
            val dns = installer.prepareDns(root)
            return RuntimeConfig(root.path, manifest.bridge, RpcPolicy.token(token), RpcPolicy.port(port), manifest.node,
                File(nativeDir, manifest.proot).path, installer.store.home.path, File(nativeDir, manifest.loader).path,
                manifest.claude, installer.store.workspace.path, dns.hostFile, dns.guestPath, dns.warning, installer.store.output.path)
        }
        fun from(args: Map<*, *>, filesDir: File): RuntimeConfig {
            fun optional(name: String) = (args[name] as? String)?.takeIf { it.isNotBlank() }
            val token = RpcPolicy.token(optional("bridgeToken") ?: "")
            val bridge = optional("bridgePath") ?: throw NativeFailure("runtime_missing", "Configure an existing Bridge entrypoint or install the bundled runtime")
            val root = optional("rootfsPath")?.let { absolute(it, "rootfsPath").also { f -> if (!f.isDirectory) throw NativeFailure("runtime_missing", "Configured Ubuntu rootfs directory is missing") }.canonicalPath }
            val node = optional("nodePath") ?: if (root != null) "/usr/bin/node" else throw NativeFailure("runtime_missing", "Configure an Android native Node executable or Ubuntu rootfs")
            val proot = if (root != null) executable(optional("prootPath") ?: throw NativeFailure("runtime_missing", "Configure an Android PRoot executable"), "prootPath") else null
            if (root == null) {
                executable(node, "nodePath")
                if (!absolute(bridge, "bridgePath").isFile) throw NativeFailure("runtime_missing", "Bridge entrypoint is missing")
            } else {
                for (path in listOf(node, bridge)) {
                    val file = RuntimeArchive.guestFile(File(root).toPath(), path)
                    if (!java.nio.file.Files.isRegularFile(file)) throw NativeFailure("runtime_missing", "Configured Node or Bridge is absent in rootfs")
                }
            }
            val home = File(filesDir, "runtime").apply { mkdirs() }.canonicalPath
            val loader = optional("loaderPath")?.let { executable(it, "loaderPath") }
            val claude = optional("claudePath")?.also { if (root != null) BootstrapManifest.guestPath(it) else absolute(it, "claudePath") }
            return RuntimeConfig(root, bridge, token, RpcPolicy.port((args["port"] as? Number)?.toInt() ?: 8765), node, proot, home, loader, claude)
        }
        private fun executable(value: String, name: String): String = absolute(value, name).also {
            if (!it.isFile || !it.canExecute()) throw NativeFailure("runtime_missing", "$name is missing or not executable")
        }.canonicalPath
        private fun absolute(value: String, name: String): File {
            if (!value.startsWith("/") || value.contains('\u0000') || value.length > 4096) throw NativeFailure("invalid_path", "$name must be an absolute path")
            return File(value)
        }
    }
}
