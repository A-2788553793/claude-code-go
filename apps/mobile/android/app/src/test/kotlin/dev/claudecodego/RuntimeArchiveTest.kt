package dev.claudecodego

import org.apache.commons.compress.archivers.tar.TarArchiveEntry
import org.apache.commons.compress.archivers.tar.TarArchiveOutputStream
import org.apache.commons.compress.archivers.tar.TarConstants
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.file.Files
import java.util.zip.GZIPOutputStream

class RuntimeArchiveTest {
    @get:Rule val temp = TemporaryFolder()
    private fun tar(vararg entries: Pair<TarArchiveEntry, ByteArray>): ByteArray {
        val output = ByteArrayOutputStream()
        TarArchiveOutputStream(GZIPOutputStream(output)).use { tar ->
            tar.setLongFileMode(TarArchiveOutputStream.LONGFILE_POSIX)
            entries.forEach { (entry, bytes) -> entry.size = bytes.size.toLong(); tar.putArchiveEntry(entry); if (bytes.isNotEmpty()) tar.write(bytes); tar.closeArchiveEntry() }
            tar.finish()
        }
        return output.toByteArray()
    }
    private fun regular(name: String, text: String = "fixture", mode: Int = 493) = TarArchiveEntry(name).apply { this.mode = mode } to text.toByteArray()
    private fun link(name: String, target: String, hard: Boolean = false) = TarArchiveEntry(name, if (hard) TarConstants.LF_LINK else TarConstants.LF_SYMLINK).apply { linkName = target } to byteArrayOf()
    private fun extract(data: ByteArray, max: Long = 1_000_000): File {
        val root = temp.newFolder()
        RuntimeArchive.extract(ByteArrayInputStream(data), root.toPath(), max, { false }, {})
        return root
    }
    @Test fun regularFilesModesHardlinksAndGuestAbsoluteSymlinks() {
        val root = extract(tar(regular("usr/bin/node"), link("bin", "/usr/bin"), link("usr/bin/node-copy", "usr/bin/node", true)))
        assertEquals("fixture", File(root, "usr/bin/node").readText())
        assertTrue(Files.isExecutable(File(root, "usr/bin/node").toPath()))
        assertTrue(Files.isSameFile(File(root, "usr/bin/node").toPath(), File(root, "usr/bin/node-copy").toPath()))
        assertEquals(File(root, "usr/bin/node").toPath(), RuntimeArchive.guestFile(root.toPath(), "/bin/node"))
    }
    @Test fun paxLongPathsExtract() {
        val name = "opt/" + "segment/".repeat(30) + "entry.js"
        val root = extract(tar(regular(name)))
        assertEquals("fixture", File(root, name).readText())
    }
    @Test fun parentTraversalRejected() {
        val error = assertThrows(NativeFailure::class.java) { extract(tar(regular("../escape"))) }
        assertEquals("archive_path", error.code)
    }
    @Test fun writesThroughSymlinkParentsRejected() {
        val error = assertThrows(NativeFailure::class.java) { extract(tar(link("redirect", "/tmp"), regular("redirect/escape"))) }
        assertEquals("archive_link", error.code)
    }
    @Test fun hardlinkTraversalAndSymlinkTargetsRejected() {
        assertEquals("archive_path", assertThrows(NativeFailure::class.java) { extract(tar(link("bad", "../escape", true))) }.code)
        assertEquals("archive_link", assertThrows(NativeFailure::class.java) { extract(tar(link("a", "/tmp"), link("b", "a", true))) }.code)
    }
    @Test fun duplicateAndDeviceNodesRejected() {
        assertEquals("archive_duplicate", assertThrows(NativeFailure::class.java) { extract(tar(regular("a"), regular("a"))) }.code)
        val device = TarArchiveEntry("device", TarConstants.LF_CHR) to byteArrayOf()
        assertEquals("archive_type", assertThrows(NativeFailure::class.java) { extract(tar(device)) }.code)
    }
    @Test fun declaredSizeAndCancellationBoundExtraction() {
        assertEquals("archive_limit", assertThrows(NativeFailure::class.java) { extract(tar(regular("big")), 2) }.code)
        val error = assertThrows(NativeFailure::class.java) {
            RuntimeArchive.extract(ByteArrayInputStream(tar(regular("a"))), temp.newFolder().toPath(), 100, { true }, {})
        }
        assertEquals("install_cancelled", error.code)
    }
    @Test fun recoveryNeverFollowsGuestAbsoluteLinks() {
        val external = temp.newFolder("outside")
        val marker = File(external, "keep").apply { writeText("keep") }
        val root = extract(tar(link("link", external.path), regular("a")))
        RuntimeArchive.removeTree(root.toPath())
        assertTrue(marker.exists()); assertFalse(root.exists())
    }
    @Test fun relativeSymlinkEscapeRejected() {
        assertEquals("archive_link", assertThrows(NativeFailure::class.java) { extract(tar(link("a", "../../escape"))) }.code)
    }
}
