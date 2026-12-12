package dev.claudecodego

import android.Manifest
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption
import java.util.concurrent.TimeUnit

class OutputSync(private val context: Context, private val store: ManagedRuntimeStore) {
    private val prefs = context.getSharedPreferences("delivery", Context.MODE_PRIVATE)
    private val downloads = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),"Claude-code-go")
    private val permitted get() = if (Build.VERSION.SDK_INT >= 30) Environment.isExternalStorageManager()
        else context.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED
    val direct get() = prefs.getBoolean("direct",false)
    val root get() = if (direct) downloads else store.output
    fun status() = mapOf("permitted" to permitted, "mode" to when {
        direct -> "direct"
        Build.VERSION.SDK_INT >= 29 -> "sync"
        else -> "private"
    })

    fun configure(config: RuntimeConfig): RuntimeConfig {
        runCatching { store.seedRules() }
        // Test the actual bind in PRoot before starting the long-lived Bridge.
        val candidate = config.copy(output=downloads.path)
        val useDirect = permitted && runCatching {
            downloads.mkdirs()
            require(downloads.isDirectory && !Files.isSymbolicLink(downloads.toPath()))
            val probe = File.createTempFile("ccg", ".tmp", downloads)
            try {
                val child = candidate.builder(context.cacheDir.path, executable="/bin/sh",
                    arguments=listOf("-c","test -w /output/" + probe.name)).start()
                if (!child.waitFor(4,TimeUnit.SECONDS)) child.destroyForcibly()
                !child.isAlive && child.exitValue() == 0
            } finally { probe.delete() }
        }.getOrDefault(false)
        prefs.edit().putBoolean("direct",useDirect).apply()
        return if (useDirect) candidate else config
    }

    @Synchronized fun sync() {
        if (direct || Build.VERSION.SDK_INT < 29 || Files.isSymbolicLink(store.output.toPath())) return
        store.output.walkTopDown().onEnter { !Files.isSymbolicLink(it.toPath()) && it.name !in listOf(".git","node_modules") }
            .filter { Files.isRegularFile(it.toPath(),LinkOption.NOFOLLOW_LINKS) }
            .forEach { file -> runCatching { publish(file) }.onFailure { NativeHub.emit("output_error",emptyMap()) } }
    }

    @androidx.annotation.RequiresApi(29)
    private fun publish(file: File) {
        val key = file.relativeTo(store.output).invariantSeparatorsPath
        require(resolveDelivery("/output/$key",store.workspace,store.output) == file.canonicalFile)
        val stamp = file.lastModified().toString() + "-" + file.length()
        if (prefs.getString("stamp:$key",null) == stamp) return
        val resolver = context.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME,file.name)
            put(MediaStore.MediaColumns.RELATIVE_PATH,"Download/Claude-code-go/" + key.substringBeforeLast('/',""))
            put(MediaStore.MediaColumns.MIME_TYPE,mime(file).takeUnless { it == "*/*" } ?: "application/octet-stream")
            put(MediaStore.MediaColumns.IS_PENDING,1)
        }
        val existing = prefs.getString("uri:$key",null)?.let(Uri::parse)?.takeIf {
            resolver.query(it,arrayOf("_id"),null,null,null)?.use { cursor -> cursor.moveToFirst() } == true
        }
        val uri = existing ?: checkNotNull(resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI,values))
        try {
            checkNotNull(resolver.openOutputStream(uri,"wt")).use { out ->
                Files.newInputStream(file.toPath(),LinkOption.NOFOLLOW_LINKS).use { it.copyTo(out) }
            }
            if (existing == null) resolver.update(uri,ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING,0) },null,null)
            prefs.edit().putString("uri:$key",uri.toString()).putString("stamp:$key",stamp).apply()
        } catch (e: Exception) {
            if (existing == null) resolver.delete(uri,null,null)
            throw e
        }
    }
}
