package dev.claudecodego

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.FileUriExposedException
import android.os.StrictMode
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
    private const val MT = "bin.mt.plus"

    fun mtInfo(activity: Activity): Map<String,Any> {
        val pm = activity.packageManager
        val app = runCatching { pm.getApplicationInfo(MT, 0) }.getOrNull() ?: return emptyMap()
        val info = mutableMapOf<String,Any>("installed" to true)
        runCatching {
            val icon = pm.getApplicationIcon(app)
            val bitmap = android.graphics.Bitmap.createBitmap(96,96,android.graphics.Bitmap.Config.ARGB_8888)
            icon.setBounds(0,0,96,96)
            icon.draw(android.graphics.Canvas(bitmap))
            val bytes = java.io.ByteArrayOutputStream()
            bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG,100,bytes)
            info["icon"] = android.util.Base64.encodeToString(bytes.toByteArray(),android.util.Base64.NO_WRAP)
        }
        return info
    }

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

    private fun openMtDownloads(activity: Activity) {
        // MT 2.26.12 navigates to a directory only with its real public path.
        // Never pass a caller-supplied path or the private output staging area.
        val directory = Uri.fromFile(NativeHub.output.downloads).buildUpon().appendPath("").build()
        val intent = Intent(Intent.ACTION_VIEW)
            .setClassName(MT, "$MT.OpenFileActivity")
            .setDataAndType(directory, "resource/folder")
        try {
            activity.startActivity(intent)
        } catch (_: FileUriExposedException) {
            // Android checks file URIs before dispatch. Limit the compatibility
            // retry to this explicit activity and restore the process policy.
            val previous = StrictMode.getVmPolicy()
            try {
                StrictMode.setVmPolicy(StrictMode.VmPolicy.Builder().build())
                activity.startActivity(intent)
            } finally {
                StrictMode.setVmPolicy(previous)
            }
        }
    }

    fun launch(activity: Activity, method: String, path: String) {
        val intent = when (method) {
            "openUrl" -> Intent(Intent.ACTION_VIEW,Uri.parse(path).also { require(it.scheme in listOf("http","https")) })
            "openOutput" -> {
                if (path == "mt") return openMtDownloads(activity)
                val uri = DocumentsContract.buildDocumentUri("com.android.externalstorage.documents","primary:Download/Claude-code-go")
                val folder = Intent(Intent.ACTION_VIEW).setDataAndType(uri, DocumentsContract.Document.MIME_TYPE_DIR)
                when (path) {
                    "system" -> {
                        val handlers = activity.packageManager.queryIntentActivities(folder, android.content.pm.PackageManager.MATCH_SYSTEM_ONLY)
                        val handler = handlers.firstOrNull { it.activityInfo.packageName.endsWith(".documentsui") }
                            ?: handlers.firstOrNull() ?: throw android.content.ActivityNotFoundException()
                        folder.setPackage(handler.activityInfo.packageName)
                    }
                    else -> Intent.createChooser(folder,null)
                }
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
        activity.startActivity(intent)
    }
}
