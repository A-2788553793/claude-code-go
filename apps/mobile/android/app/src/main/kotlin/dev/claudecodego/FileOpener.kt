package dev.claudecodego

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import java.io.File
import java.nio.file.Files

fun resolveDelivery(path: String, workspace: File, output: File): File? {
    val root = when {
        path.startsWith("/workspace/") -> workspace
        path.startsWith("/output/") -> output
        else -> return null
    }
    if (".." in path.split('/') || '\u0000' in path || Files.isSymbolicLink(root.toPath())) return null
    val target = File(root,path.substringAfter('/',"").substringAfter('/')).canonicalFile
    return target.takeIf { it.toPath().startsWith(root.canonicalFile.toPath()) && it.isFile }
}

fun mime(file: File) = MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase()) ?: "*/*"

object FileOpener {
    fun resolve(path: String) = runCatching {
        resolveDelivery(path,NativeHub.installer.store.workspace,NativeHub.output.root)
    }.getOrNull()

    fun listOutput(relative: String): Map<String,Any> {
        val root = NativeHub.output.root
        require(!Files.isSymbolicLink(root.toPath()) && ".." !in relative.split('/'))
        val folder = File(root,relative).canonicalFile
        require(folder.toPath().startsWith(root.canonicalFile.toPath()) && folder.isDirectory)
        val entries = folder.listFiles().orEmpty().filter {
            !Files.isSymbolicLink(it.toPath()) && (it.isDirectory || it.isFile)
        }.map {
            mapOf("path" to it.relativeTo(root.canonicalFile).invariantSeparatorsPath,
                "isDirectory" to it.isDirectory,"name" to it.name)
        }
        return mapOf("entries" to entries)
    }

    fun launch(activity: Activity, method: String, path: String) {
        val intent = when (method) {
            "openUrl" -> Intent(Intent.ACTION_VIEW,Uri.parse(path).also { require(it.scheme in listOf("http","https")) })
            "openOutput" -> {
                val uri = DocumentsContract.buildDocumentUri("com.android.externalstorage.documents","primary:Download/Claude-code-go")
                Intent(Intent.ACTION_VIEW).setDataAndType(uri, DocumentsContract.Document.MIME_TYPE_DIR)
            }
            else -> {
                val file = requireNotNull(resolve(path))
                val uri = FileProvider.getUriForFile(activity,activity.packageName+".files",file)
                val action = if (method == "shareFile") Intent(Intent.ACTION_SEND).apply {
                    type = mime(file)
                    putExtra(Intent.EXTRA_STREAM,uri)
                } else Intent(Intent.ACTION_VIEW).setDataAndType(uri,mime(file))
                Intent.createChooser(action.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),null)
            }
        }
        try { activity.startActivity(intent) } catch (e: android.content.ActivityNotFoundException) {
            if (method != "openOutput") throw e
            activity.startActivity(Intent(android.app.DownloadManager.ACTION_VIEW_DOWNLOADS))
        }
    }
}
