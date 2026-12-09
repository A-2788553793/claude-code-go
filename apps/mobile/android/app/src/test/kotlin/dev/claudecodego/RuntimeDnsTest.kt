package dev.claudecodego

import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.nio.file.Files
import java.nio.file.Paths

class RuntimeDnsTest {
    @get:Rule val temp = TemporaryFolder()
    @Test fun bindsGuestSymlinkTargetWithoutOverwritingHostFile() {
        val root = temp.newFolder("rootfs"); val home = temp.newFolder("home")
        File(root, "etc").mkdirs()
        Files.createSymbolicLink(File(root, "etc/resolv.conf").toPath(), Paths.get("/run/systemd/resolve/stub-resolv.conf"))
        val config = RuntimeDns.writeConfig(root, home, listOf("192.0.2.53", "2001:db8::53"))
        assertEquals("/run/systemd/resolve/stub-resolv.conf", config.guestPath)
        assertTrue(Files.isSymbolicLink(File(root, "etc/resolv.conf").toPath()))
        assertTrue(File(root, config.guestPath.removePrefix("/")).isFile)
        assertTrue(File(config.hostFile).readText().contains("nameserver 192.0.2.53"))
        assertNull(config.warning)
    }
    @Test fun absentAndroidDnsHasVisibleFallback() {
        val root = temp.newFolder("rootfs"); val home = temp.newFolder("home")
        val config = RuntimeDns.writeConfig(root, home, emptyList())
        assertNotNull(config.warning); assertTrue(File(config.hostFile).readText().contains("nameserver 1.1.1.1"))
    }
    @Test fun atomicDnsWriteReplacesLinkRatherThanFollowingIt() {
        val root = temp.newFolder("rootfs"); val home = temp.newFolder("home")
        val keep = temp.newFile("keep").apply { writeText("unchanged") }
        Files.createSymbolicLink(File(home, "resolv.conf").toPath(), keep.toPath())
        RuntimeDns.writeConfig(root, home, listOf("192.0.2.53"))
        assertEquals("unchanged", keep.readText()); assertFalse(Files.isSymbolicLink(File(home, "resolv.conf").toPath()))
    }
}
