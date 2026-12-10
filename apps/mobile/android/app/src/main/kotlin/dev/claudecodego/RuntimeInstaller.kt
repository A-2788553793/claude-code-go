package dev.claudecodego

import android.content.Context
import android.os.Build
import android.os.StatFs
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Disk work (initial state load, state persistence, old-version cleanup) runs on a private
 * background thread; Android's main thread only reads in-memory state.
 */
class RuntimeInstaller(private val context: Context) {
    val store: ManagedRuntimeStore by lazy { ManagedRuntimeStore(File(context.filesDir, "managed-runtime")) }
    private val stateFile by lazy { File(store.base, "bootstrap-state.json") }
    private val io = Executors.newSingleThreadExecutor { task -> Thread(task, "runtime-installer-io").apply { isDaemon = true } }
    private val loaded = CountDownLatch(1)
    /** Serializes version commits with pruning so a just-committed version is never removed. */
    private val versionsLock = Any()
    private val cancelled = AtomicBoolean(false)
    @Volatile private var installing = false
    @Volatile private var generation = 0L
    fun generation(): Long = generation
    @Volatile private var state = BootstrapState()
    @Volatile private var manifest: BootstrapManifest? = null
    init {
        io.execute {
            try { load() } finally { loaded.countDown() }
            if (state.state == "ready") pruneInactiveVersions()
        }
    }
    /** Bounded wait for the background load; callers then see either the loaded or the default state. */
    private fun awaitLoaded() {
        if (loaded.count == 0L) return
        try { loaded.await(5, TimeUnit.SECONDS) } catch (_: InterruptedException) { Thread.currentThread().interrupt() }
    }
    private fun load() {
        val interrupted = store.staging.listFiles().orEmpty().isNotEmpty()
        try {
            val m = readManifest(); manifest = m
            val current = store.current(m)
            val oldState = try { JSONObject(stateFile.readText()).optString("state") } catch (_: Exception) { "" }
            state = if (current != null) BootstrapState("ready", "complete", "Bundled runtime is installed", 1.0, m.bytes, m.bytes, installedVersion = m.runtimeVersion)
                else if (interrupted || oldState in setOf("checking", "extracting", "verifying")) BootstrapState("cancelled", "recovered", "Interrupted installation detected; tap Install to clean up and retry", errorCode = "install_interrupted")
                else BootstrapState(totalBytes = m.bytes)
        } catch (e: Exception) { state = BootstrapState("error", "manifest", "Bundled runtime manifest is missing or invalid", errorCode = (e as? NativeFailure)?.code ?: "asset_missing") }
    }
    private fun readManifest(): BootstrapManifest = context.assets.open("bootstrap/manifest.json").bufferedReader().use { BootstrapManifest.parse(it.readText()) }
    fun status(): Map<String, Any?> = awaitLoaded().let { state.toMap() } + mapOf(
        "archiveBytes" to manifest?.bytes, "unpackedBytes" to manifest?.unpackedBytes,
        "availableBytes" to (state.availableBytes ?: runCatching { StatFs(store.base.path).availableBytes }.getOrNull()),
        "requiredBytes" to manifest?.let { it.bytes + it.unpackedBytes + maxOf(64L shl 20, it.unpackedBytes / 10) }
    )
    fun isInstalling(): Boolean = installing
    @Synchronized fun begin(): Map<String, Any?> {
        awaitLoaded()
        if (installing) return status()
        generation++; cancelled.set(false); installing = true
        publish(BootstrapState("checking", "manifest", "Checking offline runtime package", totalBytes = manifest?.bytes ?: 0))
        return status()
    }
    @Synchronized fun cancel(): Map<String, Any?> {
        if (installing) { cancelled.set(true) } // Completion is published only after worker cleanup.
        return status()
    }
    @Synchronized fun cancelGeneration(owner: Long) { if (generation == owner && installing) cancelled.set(true) }
    fun launchFailed() {
        installing = false
        publish(BootstrapState("error", "service", "Installation service did not start", errorCode = "service_start_failed"))
    }
    private fun checkCancelled() { if (cancelled.get() || Thread.currentThread().isInterrupted) throw NativeFailure("install_cancelled", "Runtime installation cancelled") }
    /**
     * Every update reaches the UI; the state file is only rewritten (off the caller's thread)
     * when the state or phase changes, not for each progress tick.
     */
    private fun publish(next: BootstrapState) {
        val previous = state
        state = next
        if (previous.state != next.state || previous.phase != next.phase) {
            val content = JSONObject(next.toMap()).toString()
            try { io.execute { try { ManagedRuntimeStore.atomicWrite(stateFile, content) } catch (_: Exception) { /* progress persistence is best effort; commit is not */ } } }
            catch (_: Exception) { /* executor unavailable: persistence is best effort */ }
        }
        NativeHub.emit("bootstrap", status())
    }
    /** Removes superseded runtime versions, never the active one and never while a runtime is active. */
    private fun pruneInactiveVersions() {
        if (RuntimeService.isActive()) return
        try { synchronized(versionsLock) { store.pruneInactiveVersions() } } catch (_: Exception) { /* retried on next start */ }
    }
    fun prepareDns(root: File): RuntimeDns.Config = RuntimeDns.prepare(context, root, store.home)
    fun installed(): Pair<BootstrapManifest, File> {
        awaitLoaded()
        val m = manifest ?: readManifest().also { manifest = it }
        val root = store.current(m) ?: throw NativeFailure("runtime_missing", "Install the bundled runtime first")
        validateNative(m)
        return m to root
    }
    private fun validateNative(m: BootstrapManifest) {
        // A 64-bit manifest must match this app process, not merely a secondary device ABI.
        if (!android.os.Process.is64Bit() || m.abi !in Build.SUPPORTED_64_BIT_ABIS) throw NativeFailure("abi_mismatch", "Bundled runtime ABI does not match this device")
        val nativeDir = File(context.applicationInfo.nativeLibraryDir)
        for (name in listOf(m.proot, m.loader)) {
            val file = File(nativeDir, name)
            if (!file.isFile || !file.canExecute()) throw NativeFailure("native_missing", "APK native runtime executables are missing")
        }
    }
    fun perform() {
        var stage: File? = null
        awaitLoaded()
        try {
            checkCancelled()
            store.recoverStaging()
            checkCancelled()
            val m = readManifest().also { manifest = it }; validateNative(m)
            store.current(m)?.let {
                publish(BootstrapState("ready", "complete", "Bundled runtime is already installed", 1.0, m.bytes, m.bytes, installedVersion = m.runtimeVersion)); return
            }
            val available = StatFs(store.base.path).availableBytes
            // Archive + extracted logical data + fixed journal/metadata margin. Keep previous version intact.
            val needed = Math.addExact(Math.addExact(m.bytes, m.unpackedBytes), maxOf(64L shl 20, m.unpackedBytes / 10))
            if (available < needed) throw NativeFailure("insufficient_space", "Insufficient private storage for runtime installation")
            stage = store.newStage()
            val archive = File(stage, "runtime.tar.gz")
            val digest = MessageDigest.getInstance("SHA-256"); var copied = 0L; var last = 0L
            context.assets.open(m.asset).use { input -> archive.outputStream().use { out ->
                val buffer = ByteArray(128 * 1024)
                while (true) {
                    checkCancelled(); val n = input.read(buffer); if (n < 0) break
                    copied += n
                    if (copied > m.bytes) throw NativeFailure("archive_size", "Offline archive size differs from manifest")
                    digest.update(buffer, 0, n); out.write(buffer, 0, n)
                    val now = android.os.SystemClock.elapsedRealtime()
                    if (now - last >= 200) { last = now; publish(BootstrapState("checking", "checksum", "Verifying offline archive", copied.toDouble() / m.bytes * 0.25, copied, m.bytes, availableBytes = available)) }
                }
                out.fd.sync()
            } }
            checkCancelled()
            if (copied != m.bytes) throw NativeFailure("archive_size", "Offline archive size differs from manifest")
            val actual = digest.digest().joinToString("") { "%02x".format(it) }
            if (actual != m.sha256) throw NativeFailure("archive_checksum", "Offline archive checksum differs from manifest")
            val root = File(stage, "rootfs")
            publish(BootstrapState("extracting", "rootfs", "Installing offline Linux runtime", 0.25, 0, m.unpackedBytes, availableBytes = available))
            archive.inputStream().use { input -> RuntimeArchive.extract(input, root.toPath(), m.unpackedBytes, { cancelled.get() || Thread.currentThread().isInterrupted }) { extracted ->
                val now = android.os.SystemClock.elapsedRealtime()
                if (now - last >= 200) { last = now; publish(BootstrapState("extracting", "rootfs", "Installing offline Linux runtime", 0.25 + extracted.toDouble() / m.unpackedBytes * 0.65, extracted, m.unpackedBytes, availableBytes = available)) }
            } }
            checkCancelled()
            publish(BootstrapState("verifying", "entrypoints", "Verifying Node, Bridge and CLI entrypoints", 0.93, copied, m.bytes))
            RuntimeArchive.verifyEntrypoints(root.toPath(), m)
            // Ensure private bind mount targets exist without following archive links.
            for (dir in listOf("claude-code-go", "workspace", "dev", "proc", "sys", "tmp")) RuntimeArchive.ensureParents(root.toPath(), root.toPath().resolve(dir))
            checkCancelled(); FilesSupport.deleteArchive(archive)
            synchronized(this) { checkCancelled(); synchronized(versionsLock) { store.commit(stage!!, m) }; stage = null }
            publish(BootstrapState("ready", "complete", "Offline runtime is ready", 1.0, m.bytes, m.bytes, installedVersion = m.runtimeVersion, availableBytes = StatFs(store.base.path).availableBytes))
            // The upgrade is committed; reclaim space from superseded versions in the background.
            try { io.execute { pruneInactiveVersions() } } catch (_: Exception) { /* next start prunes */ }
        } catch (e: Exception) {
            stage?.let { runCatching { RuntimeArchive.removeTree(it.toPath()) } }
            stage = null
            val code = (e as? NativeFailure)?.code ?: "install_io"
            // Exception paths never include raw paths, package contents or secrets in status.
            publish(BootstrapState(if (code == "install_cancelled") "cancelled" else "error", "installation", (e as? NativeFailure)?.message ?: "Runtime installation I/O failed", errorCode = code, availableBytes = runCatching { StatFs(store.base.path).availableBytes }.getOrNull()))
        } finally {
            stage?.let { runCatching { RuntimeArchive.removeTree(it.toPath()) } }
            installing = false
        }
    }
}
private object FilesSupport { fun deleteArchive(file: File) { java.nio.file.Files.delete(file.toPath()) } }
