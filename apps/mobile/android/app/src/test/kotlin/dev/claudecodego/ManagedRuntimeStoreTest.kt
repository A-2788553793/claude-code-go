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
}
