package dev.claudecodego

import android.content.Context
import android.net.ConnectivityManager
import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS

/** Snapshot Android/VPN DNS into a host-owned file; never write through rootfs resolv.conf links. */
object RuntimeDns {
    data class Config(val hostFile: String, val guestPath: String, val warning: String?)
    fun prepare(context: Context, root: File, home: File): Config {
        val addresses = runCatching {
            val connectivity = context.getSystemService(ConnectivityManager::class.java)
            connectivity.getLinkProperties(connectivity.activeNetwork)?.dnsServers.orEmpty()
                .mapNotNull { it.hostAddress }
                .filter { it.matches(Regex("[0-9A-Fa-f:.]+(?:%[A-Za-z0-9_.-]+)?")) }.distinct().take(6)
        }.getOrDefault(emptyList())
        return writeConfig(root, home, addresses)
    }
    internal fun writeConfig(root: File, home: File, addresses: List<String>): Config {
        val fallback = addresses.isEmpty()
        val servers = if (fallback) listOf("1.1.1.1", "8.8.8.8") else addresses
        val host = File(home, "resolv.conf")
        ManagedRuntimeStore.atomicWrite(host, servers.joinToString("\n", postfix = "\noptions timeout:2 attempts:2\n") { "nameserver $it" })
        val rootPath = root.toPath()
        val destination = RuntimeArchive.guestFile(rootPath, "/etc/resolv.conf")
        RuntimeArchive.ensureParents(rootPath, destination.parent)
        if (!Files.exists(destination, NOFOLLOW_LINKS)) Files.createFile(destination)
        if (!Files.isRegularFile(destination, NOFOLLOW_LINKS)) throw NativeFailure("dns_path", "Guest DNS configuration is not a regular file")
        val guest = "/" + rootPath.relativize(destination).toString()
        return Config(host.path, guest, if (fallback) "Android network DNS unavailable; public DNS fallback is active and may not work with this VPN" else null)
    }
}
