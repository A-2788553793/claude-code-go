package dev.claudecodego

import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class ManagedRuntimeStoreTest {
    @get:Rule val temp = TemporaryFolder()
    private fun manifest(hash: String = "a".repeat(64)) = BootstrapManifest("0.2.0", "x86_64", "bootstrap/runtime.payload", hash, 200, 1024, "/opt/node", "/opt/bridge", "/opt/claude", "libccg_proot.so", "libccg_loader.so")
    private fun stage(store: ManagedRuntimeStore): File = store.newStage().also { dir ->
        File(dir, "rootfs/opt").mkdirs()
        for (name in listOf("node", "bridge", "claude")) File(dir, "rootfs/opt/$name").apply { writeText("fixture"); setExecutable(true) }
    }
    @Test fun commitRetainsPreviousVersionAndPersistentData() {
        val store = ManagedRuntimeStore(File(temp.root, "managed-runtime"))
        File(store.home, "profile").writeText("keep")
        File(store.workspace, "source").writeText("keep")
        val first = store.commit(stage(store), manifest())
        val secondManifest = manifest("b".repeat(64)); val second = store.commit(stage(store), secondManifest)
        assertTrue(first.exists()); assertTrue(second.exists()); assertEquals(second, store.current(secondManifest)); assertNull(store.current(manifest()))
        assertEquals("keep", File(store.home, "profile").readText()); assertEquals("keep", File(store.workspace, "source").readText())
    }
    @Test fun interruptionCleansOnlyStagingAndLeavesCommittedRoot() {
        val store = ManagedRuntimeStore(File(temp.root, "managed-runtime")); val m = manifest()
        val root = store.commit(stage(store), m); stage(store)
        assertTrue(store.recoverStaging()); assertFalse(store.recoverStaging()); assertEquals(root, store.current(m))
    }
    @Test fun incompleteOrCorruptReceiptIsNotReady() {
        val store = ManagedRuntimeStore(File(temp.root, "managed-runtime")); val m = manifest()
        val root = store.commit(stage(store), m)
        File(root, "opt/node").delete()
        assertNull(store.current(m))
    }
    @Test fun pruneRemovesOnlyInactiveInstallerVersions() {
        // removeTree sets POSIX modes (always available on Android); skip on non-POSIX dev hosts.
        org.junit.Assume.assumeTrue(java.nio.file.FileSystems.getDefault().supportedFileAttributeViews().contains("posix"))
        val store = ManagedRuntimeStore(File(temp.root, "managed-runtime"))
        val oldRoot = store.commit(stage(store), manifest())
        val m = manifest("b".repeat(64)); val root = store.commit(stage(store), m)
        val foreign = File(store.versions, "not-a-runtime").apply { mkdirs() }
        assertEquals(1, store.pruneInactiveVersions())
        assertFalse(oldRoot.parentFile!!.exists()); assertTrue(foreign.exists())
        assertEquals(root, store.current(m))
        assertEquals(0, store.pruneInactiveVersions())
    }
    @Test fun pruneKeepsEverythingWithoutValidActivePointer() {
        val store = ManagedRuntimeStore(File(temp.root, "managed-runtime"))
        val first = store.commit(stage(store), manifest())
        File(store.base, "active.json").delete()
        assertEquals(0, store.pruneInactiveVersions())
        assertTrue(first.exists())
    }
}
