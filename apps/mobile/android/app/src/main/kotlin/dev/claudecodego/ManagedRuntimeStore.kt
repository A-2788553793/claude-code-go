package dev.claudecodego

import org.json.JSONObject
import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.StandardCopyOption.ATOMIC_MOVE
import java.nio.file.StandardCopyOption.REPLACE_EXISTING

/** Commit only after verification. Previous versions, home and workspace are never overwritten. */
class ManagedRuntimeStore(val base: File) {
    val versions = File(base, "versions").apply { mkdirs() }
    val staging = File(base, "staging").apply { mkdirs() }
    // Reuse the pre-bootstrap private home; upgrades do not strand existing profiles.
    val home = File(base.parentFile, "runtime").apply { mkdirs() }
    val workspace = File(home, "workspace").apply { mkdirs() }
    val output = File(home,"output").apply { mkdirs() }
    fun seedRules() {
        val file = File(home,"claude/CLAUDE.md")
        file.parentFile?.mkdirs()
        if (Files.isSymbolicLink(file.toPath()) || Files.isSymbolicLink(file.parentFile!!.toPath())) return
        val original = if (file.exists()) file.readText() else ""
        val start = "<!-- claude-code-go:output -->"
        val end = "<!-- /claude-code-go:output -->"
        val rules = """$start
Keep source code, dependencies and Git in /workspace. Put final deliverables in /output.
Use standalone HTML with embedded styles, scripts and images. Link files as [name](/output/name).
Tell the user to look in Download/Claude-code-go when export is available.
开发和依赖保留在 /workspace，交付文件放到 /output，网页做成单文件。
用 Markdown 链接引用文件，提示用户在支持导出时到 Download/Claude-code-go 查找。
$end"""
        val first = original.indexOf(start)
        val last = original.indexOf(end, maxOf(0,first))
        val next = if (first >= 0 && last > first) original.replaceRange(first,last+end.length,rules)
            else original + (if (original.isEmpty()) "" else "\n") + rules + "\n"
        if (next != original) atomicWrite(file,next)
    }
    private val active = File(base, "active.json")
    fun recoverStaging(): Boolean {
        val leftovers = staging.listFiles().orEmpty()
        leftovers.forEach { RuntimeArchive.removeTree(it.toPath()) }
        return leftovers.isNotEmpty()
    }
    /** The committed version id the active pointer names, or null when absent or malformed. */
    fun activeId(): String? = try {
        JSONObject(active.readText()).getString("id").takeIf { Regex("[A-Za-z0-9_.-]{1,160}").matches(it) && it != "." && it != ".." }
    } catch (_: Exception) { null }
    fun current(manifest: BootstrapManifest): File? = try {
        val id = activeId()
        if (id == null) null else {
            val version = File(versions, id)
            val receipt = BootstrapManifest.parse(File(version, "manifest.json").readText())
            if (receipt != manifest) null else File(version, "rootfs").also { RuntimeArchive.verifyEntrypoints(it.toPath(), manifest) }
        }
    } catch (_: Exception) { null }
    fun newStage(): File = File(staging, java.util.UUID.randomUUID().toString()).apply { mkdirs() }
    fun commit(stage: File, manifest: BootstrapManifest): File {
        require(stage.parentFile.canonicalFile == staging.canonicalFile)
        val receipt = File(stage, "manifest.json")
        durableWrite(receipt, manifest.toJson().toString())
        val id = manifest.installId + "-" + java.util.UUID.randomUUID().toString().take(8)
        val target = File(versions, id)
        Files.move(stage.toPath(), target.toPath(), ATOMIC_MOVE)
        // A crash between these moves leaves an intact but inactive version, never a partial active rootfs.
        atomicWrite(active, JSONObject().put("id", id).toString())
        return File(target, "rootfs")
    }
    /**
     * Deletes committed runtime versions other than the active one. Only real directories directly
     * under [versions] whose names follow the installer's own id format are touched; nothing is
     * removed when the active pointer is missing or does not name an existing version.
     * Callers must serialize this with [commit].
     */
    fun pruneInactiveVersions(): Int {
        val keep = activeId() ?: return 0
        if (!Files.isDirectory(File(versions, keep).toPath(), LinkOption.NOFOLLOW_LINKS)) return 0
        val root = versions.canonicalFile
        var removed = 0
        for (child in versions.listFiles().orEmpty()) {
            if (child.name == keep || !installerVersionId.matches(child.name)) continue
            val path = child.toPath()
            if (!Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS) || child.canonicalFile.parentFile != root) continue
            try { RuntimeArchive.removeTree(path); removed++ } catch (_: Exception) { /* retried on next prune */ }
        }
        return removed
    }
    companion object {
        /** BootstrapManifest.installId + "-" + 8 hex chars, as produced by [commit]. */
        private val installerVersionId = Regex("[0-9]+[.][0-9]+[.][0-9]+(?:-[A-Za-z0-9.-]+)?-(?:arm64-v8a|x86_64)-[a-f0-9]{16}-[a-f0-9]{8}")
        fun durableWrite(file: File, content: String) {
            file.outputStream().use { it.write(content.toByteArray(Charsets.UTF_8)); it.fd.sync() }
        }
        fun atomicWrite(file: File, content: String) {
            val temp = Files.createTempFile(file.parentFile.toPath(), "." + file.name + "-", ".tmp").toFile()
            try {
                durableWrite(temp, content)
                Files.move(temp.toPath(), file.toPath(), ATOMIC_MOVE, REPLACE_EXISTING)
            } finally { Files.deleteIfExists(temp.toPath()) }
        }
    }
}
