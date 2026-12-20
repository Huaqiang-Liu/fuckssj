package com.example.fuckssj

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import androidx.documentfile.provider.DocumentFile
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * 同步备份使用的 SAF（Storage Access Framework）通道。
 * 通过用户授权的目录树 URI 读写备份文件，无需存储权限。
 */
class SafBackupChannel(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private val context: Context get() = activity
    private val executor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var pendingPick: MethodChannel.Result? = null

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "pickDirectory") {
            pickDirectory(result)
            return
        }
        val uriString = call.argument<String>("uri")
        if (uriString == null) {
            result.error("bad_args", "Missing uri", null)
            return
        }
        val uri = Uri.parse(uriString)
        when (call.method) {
            "hasPermission" -> result.success(hasPermission(uri))
            "displayName" -> result.success(displayName(uri))
            "listFiles", "readFile", "writeFile", "deleteFile" -> executor.execute {
                try {
                    val value = when (call.method) {
                        "listFiles" -> listFiles(uri)
                        "readFile" -> readFile(uri, requireName(call))
                        "writeFile" -> {
                            val bytes = call.argument<ByteArray>("bytes")
                                ?: throw IllegalArgumentException("Missing bytes")
                            writeFile(uri, requireName(call), bytes)
                            null
                        }
                        else -> {
                            deleteFile(uri, requireName(call))
                            null
                        }
                    }
                    mainHandler.post { result.success(value) }
                } catch (e: Exception) {
                    mainHandler.post { result.error("saf_error", e.message, null) }
                }
            }
            else -> result.notImplemented()
        }
    }

    /** 启动系统目录选择器；结果在 [handleActivityResult] 中返回。 */
    private fun pickDirectory(result: MethodChannel.Result) {
        if (pendingPick != null) {
            result.error("busy", "已有选择正在进行", null)
            return
        }
        pendingPick = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
            )
        }
        activity.startActivityForResult(intent, REQ_PICK_TREE)
    }

    /** 由 MainActivity.onActivityResult 转发。 */
    fun handleActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != REQ_PICK_TREE) {
            return
        }
        val pending = pendingPick ?: return
        pendingPick = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            pending.success(null)
            return
        }
        try {
            context.contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            )
            pending.success(mapOf("uri" to uri.toString(), "label" to displayName(uri)))
        } catch (e: Exception) {
            pending.error("saf_error", "无法持久授权该文件夹：${e.message}", null)
        }
    }

    private fun requireName(call: MethodCall): String =
        call.argument<String>("name") ?: throw IllegalArgumentException("Missing name")

    private fun hasPermission(uri: Uri): Boolean =
        context.contentResolver.persistedUriPermissions.any {
            it.uri == uri && it.isReadPermission && it.isWritePermission
        }

    private fun displayName(uri: Uri): String {
        return try {
            val docId = DocumentsContract.getTreeDocumentId(uri)
            val parts = docId.split(":", limit = 2)
            val root = if (parts[0] == "primary") "内部存储" else parts[0]
            if (parts.size > 1 && parts[1].isNotEmpty()) "$root/${parts[1]}" else root
        } catch (e: Exception) {
            uri.toString()
        }
    }

    private fun tree(uri: Uri): DocumentFile =
        DocumentFile.fromTreeUri(context, uri)
            ?: throw IllegalStateException("无法打开备份文件夹")

    private fun listFiles(uri: Uri): List<String> =
        tree(uri).listFiles().filter { it.isFile }.mapNotNull { it.name }

    private fun readFile(uri: Uri, name: String): ByteArray? {
        val file = tree(uri).findFile(name)?.takeIf { it.isFile } ?: return null
        return context.contentResolver.openInputStream(file.uri)?.use { it.readBytes() }
    }

    private fun writeFile(uri: Uri, name: String, bytes: ByteArray) {
        val root = tree(uri)
        if (!root.canWrite()) {
            throw IllegalStateException("没有备份文件夹的写入权限")
        }
        val file = root.findFile(name)
            ?: root.createFile("application/octet-stream", name)
            ?: throw IllegalStateException("无法创建备份文件：$name")
        context.contentResolver.openOutputStream(file.uri, "wt")?.use { it.write(bytes) }
            ?: throw IllegalStateException("无法写入备份文件：$name")
    }

    private fun deleteFile(uri: Uri, name: String) {
        tree(uri).findFile(name)?.delete()
    }

    companion object {
        const val REQ_PICK_TREE = 0x5AF
    }
}
