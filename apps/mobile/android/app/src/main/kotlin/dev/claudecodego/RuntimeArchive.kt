package dev.claudecodego

import org.apache.commons.compress.archivers.tar.TarArchiveInputStream
import java.io.InputStream
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Path
import java.nio.file.StandardOpenOption.CREATE_NEW
import java.nio.file.StandardOpenOption.WRITE
import java.nio.file.attribute.PosixFilePermission
import java.util.zip.GZIPInputStream

/** Never resolve tar paths through host symlinks. Guest absolute links remain guest links. */
object RuntimeArchive {
    fun member(root: Path, name: String): Path {
        if (name.contains('\u0000') || name.startsWith("/") || name.length > 4096 || name.split('/').contains(".."))
            throw NativeFailure("archive_path", "Archive contains an invalid member path")
        val target = root.resolve(name).normalize()
        if (!target.startsWith(root)) throw NativeFailure("archive_path", "Archive member leaves the installation directory")
        return target
    }
    fun ensureParents(root: Path, path: Path) {
        var cursor = root
        for (part in root.relativize(path)) {
            cursor = cursor.resolve(part)
            if (Files.isSymbolicLink(cursor)) throw NativeFailure("archive_link", "Archive attempts to write through a symbolic link")
            if (Files.exists(cursor, NOFOLLOW_LINKS)) {
                if (!Files.isDirectory(cursor, NOFOLLOW_LINKS)) throw NativeFailure("archive_path", "Archive parent is not a directory")
            } else Files.createDirectory(cursor)
        }
    }
    private fun absent(target: Path) {
        if (Files.exists(target, NOFOLLOW_LINKS)) throw NativeFailure("archive_duplicate", "Archive contains a duplicate non-directory member")
    }
    fun mode(path: Path, mode: Int) {
        val bits = listOf(256, 128, 64, 32, 16, 8, 4, 2, 1)
        val permissions = PosixFilePermission.values().filterIndexed { index, _ -> mode and bits[index] != 0 }.toSet()
        Files.setPosixFilePermissions(path, permissions)
    }
    fun extract(source: InputStream, root: Path, maxBytes: Long, cancelled: () -> Boolean, progress: (Long) -> Unit): Long {
        Files.createDirectories(root)
        val hardLinks = mutableListOf<Pair<Path, Path>>()
        val directories = mutableListOf<Pair<Path, Int>>()
        var bytes = 0L; var count = 0
        TarArchiveInputStream(GZIPInputStream(source)).use { tar ->
            while (true) {
                if (cancelled()) throw NativeFailure("install_cancelled", "Runtime installation cancelled")
                val entry = tar.nextEntry ?: break
                if (++count > 500_000) throw NativeFailure("archive_limit", "Archive has too many members")
                if (!entry.isCheckSumOK) throw NativeFailure("archive_checksum", "Tar member header checksum is invalid")
                if (!tar.canReadEntryData(entry)) throw NativeFailure("archive_format", "Archive contains unsupported member data")
                val target = member(root, entry.name)
                if (target == root) {
                    if (!entry.isDirectory) throw NativeFailure("archive_path", "Archive root must be a directory")
                    continue
                }
                ensureParents(root, target.parent)
                when {
                    entry.isSymbolicLink -> {
                        absent(target)
                        val link = entry.linkName
                        if (link.isEmpty() || link.contains('\u0000') || link.length > 4096) throw NativeFailure("archive_link", "Invalid symbolic link")
                        // Relative links must stay within the guest root; absolute links are Linux guest paths.
                        if (!link.startsWith("/") && !target.parent.resolve(link).normalize().startsWith(root))
                            throw NativeFailure("archive_link", "Relative symbolic link leaves the guest root")
                        Files.createSymbolicLink(target, java.nio.file.Paths.get(link))
                    }
                    entry.isLink -> { absent(target); hardLinks += target to member(root, entry.linkName) }
                    entry.isDirectory -> { ensureParents(root, target); directories += target to entry.mode }
                    entry.linkFlag == 0.toByte() || entry.linkFlag == '0'.code.toByte() || entry.isSparse -> {
                        absent(target)
                        val logicalSize = entry.realSize
                        if (logicalSize < 0 || logicalSize > maxBytes - bytes) throw NativeFailure("archive_limit", "Archive exceeds declared unpacked size")
                        Files.newOutputStream(target, CREATE_NEW, WRITE).use { out ->
                            val buffer = ByteArray(128 * 1024)
                            var remaining = logicalSize
                            while (remaining > 0) {
                                if (cancelled()) throw NativeFailure("install_cancelled", "Runtime installation cancelled")
                                val read = tar.read(buffer, 0, minOf(buffer.size.toLong(), remaining).toInt())
                                if (read < 0) throw NativeFailure("archive_truncated", "Archive member is truncated")
                                out.write(buffer, 0, read); remaining -= read; bytes += read; progress(bytes)
                            }
                        }
                        mode(target, entry.mode and 511)
                    }
                    else -> throw NativeFailure("archive_type", "Device, FIFO and other special members are not supported")
                }
            }
        }
        // Linux hardlink names are archive-root-relative. Resolve chains without following symbolic links.
        var pending = hardLinks.toList()
        while (pending.isNotEmpty()) {
            val next = mutableListOf<Pair<Path, Path>>()
            for ((target, existing) in pending) {
                if (cancelled()) throw NativeFailure("install_cancelled", "Runtime installation cancelled")
                ensureParents(root, target.parent)
                ensureParents(root, existing.parent)
                if (!Files.exists(existing, NOFOLLOW_LINKS)) { next += target to existing; continue }
                if (!Files.isRegularFile(existing, NOFOLLOW_LINKS)) throw NativeFailure("archive_link", "Hardlink target is not a regular file")
                absent(target); Files.createLink(target, existing)
            }
            if (next.size == pending.size) throw NativeFailure("archive_link", "Archive hardlink target is missing or cyclic")
            pending = next
        }
        directories.sortedByDescending { it.first.nameCount }.forEach { (path, permissions) -> mode(path, permissions and 511) }
        return bytes
    }
    /** Resolve guest symlinks within rootfs rather than interpreting /usr as the Android host. */
    fun guestFile(root: Path, guest: String): Path {
        BootstrapManifest.guestPath(guest)
        var pending = guest.removePrefix("/").split('/').filter { it.isNotEmpty() }.toMutableList()
        var result = root; var links = 0
        while (pending.isNotEmpty()) {
            val part = pending.removeAt(0)
            if (part == ".") continue
            if (part == "..") { result = result.parent; if (!result.startsWith(root)) throw NativeFailure("archive_link", "Guest link escapes rootfs"); continue }
            result = result.resolve(part)
            if (Files.isSymbolicLink(result)) {
                if (++links > 40) throw NativeFailure("archive_link", "Guest link cycle")
                val link = Files.readSymbolicLink(result).toString()
                result = if (link.startsWith("/")) root else result.parent
                pending = (link.removePrefix("/").split('/').filter { it.isNotEmpty() } + pending).toMutableList()
            }
        }
        return result
    }
    fun verifyEntrypoints(root: Path, manifest: BootstrapManifest) {
        for (guest in listOf(manifest.node, manifest.bridge, manifest.claude)) {
            val path = guestFile(root, guest)
            if (!Files.isRegularFile(path, NOFOLLOW_LINKS) || Files.size(path) == 0L)
                throw NativeFailure("runtime_missing", "Bundled runtime entrypoint is absent or empty")
        }
        if (!Files.isExecutable(guestFile(root, manifest.node)) || !Files.isExecutable(guestFile(root, manifest.claude)))
            throw NativeFailure("runtime_mode", "Bundled runtime executables lack execute permission")
    }
    /** walkFileTree does not follow symbolic links (unlike File.deleteRecursively). */
    fun removeTree(root: Path) {
        if (!Files.exists(root, NOFOLLOW_LINKS)) return
        Files.walkFileTree(root, object : java.nio.file.SimpleFileVisitor<Path>() {
            override fun preVisitDirectory(dir: Path, attrs: java.nio.file.attribute.BasicFileAttributes): java.nio.file.FileVisitResult {
                mode(dir, 448); return java.nio.file.FileVisitResult.CONTINUE
            }
            override fun visitFile(file: Path, attrs: java.nio.file.attribute.BasicFileAttributes): java.nio.file.FileVisitResult {
                Files.delete(file); return java.nio.file.FileVisitResult.CONTINUE
            }
            override fun postVisitDirectory(dir: Path, exc: java.io.IOException?): java.nio.file.FileVisitResult {
                if (exc != null) throw exc
                Files.delete(dir); return java.nio.file.FileVisitResult.CONTINUE
            }
        })
    }
}
