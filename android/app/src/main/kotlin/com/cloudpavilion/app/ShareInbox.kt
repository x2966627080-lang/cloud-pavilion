package com.cloudpavilion.app

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import java.io.File
import java.io.FileInputStream
import java.util.UUID

/// 系统分享中转目录（files/share_inbox）的读写工具。
///
/// 不用 cache/：缓存随时可能被系统清掉，而上传是异步的，
/// 文件得一直活到上传结束，所以放在 files/ 下，只按 24 小时过期清理。
object ShareInbox {
    private const val DIR_NAME = "share_inbox"

    fun dir(context: Context): File =
        File(context.filesDir, DIR_NAME).apply { mkdirs() }

    /// 取 content:// 的显示名（各厂商相册 / 文件管理器普遍提供 DISPLAY_NAME）
    fun displayNameOf(context: Context, uri: Uri): String? {
        try {
            context.contentResolver.query(
                uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null
            )?.use { c ->
                if (c.moveToFirst()) {
                    val name = c.getString(0)
                    if (!name.isNullOrBlank()) return name
                }
            }
        } catch (_: Exception) {
        }
        return uri.lastPathSegment
    }

    /// 把分享进来的 Uri 复制进中转目录，返回 {path,name,mime,size}
    fun copyToInbox(context: Context, uri: Uri): Map<String, String> {
        val resolver: ContentResolver = context.contentResolver
        val name = displayNameOf(context, uri) ?: "shared_${System.currentTimeMillis()}"
        val mime = try {
            resolver.getType(uri)
        } catch (_: Exception) {
            null
        } ?: "application/octet-stream"
        val safe = name.replace(Regex("[\\\\/:*?\"<>|]"), "_")
        val dest = File(dir(context), "${UUID.randomUUID().toString().take(8)}_$safe")
        var copied = 0L
        // 两条复制路径：先按流复制；流为空（部分相册 / 云端照片）再按 fd 复制
        try {
            resolver.openInputStream(uri).use { input ->
                if (input != null) {
                    dest.outputStream().use { out -> copied = input.copyTo(out) }
                }
            }
        } catch (_: Exception) {
            copied = 0
        }
        if (copied <= 0) {
            try {
                resolver.openFileDescriptor(uri, "r")?.use { pfd ->
                    FileInputStream(pfd.fileDescriptor).use { input ->
                        dest.outputStream().use { out -> copied = input.copyTo(out) }
                    }
                }
            } catch (_: Exception) {
                copied = if (dest.exists()) dest.length() else 0
            }
        }
        return mapOf(
            "path" to dest.absolutePath,
            "name" to name,
            "mime" to mime,
            "size" to dest.length().toString()
        )
    }

    /// 删除中转目录里超过 24 小时的文件（上传完成后才有资格清）
    fun clearOld(context: Context) {
        try {
            val dir = File(context.filesDir, DIR_NAME)
            if (!dir.exists()) return
            val expire = System.currentTimeMillis() - 24 * 60 * 60 * 1000L
            dir.listFiles()?.forEach { f ->
                try {
                    if (f.isFile && f.lastModified() < expire) f.delete()
                } catch (_: Exception) {
                }
            }
        } catch (_: Exception) {
        }
    }
}
