package com.cloudpavilion.app

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.Settings
import androidx.core.content.FileProvider
import com.ryanheise.audioservice.AudioServicePlugin
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/// 注意：必须继承 FlutterFragmentActivity（local_auth 的 BiometricPrompt 依赖 FragmentActivity）。
/// audio_service 的媒体按钮支持通过 provideFlutterEngine 返回其插件 engine 复刻（等价 AudioServiceActivity）。
class MainActivity : FlutterFragmentActivity() {
    companion object {
        /// Dart 是否已经调过 consumeInitial（进程级，跨 Activity 重建保留）
        private var dartConsumed = false
    }

    private val channelName = "cloudreve/downloads"
    private val uploadFgChannelName = "cloudreve/upload_fg"
    private val downloadFgChannelName = "cloudreve/download_fg"
    private val shareChannelName = "cloudreve/share"
    private val mediaChannelName = "cloudpavilion/media"
    private val pdfChannelName = "cloudpavilion/pdf"
    private val notificationPermReqCode = 2001

    /// 系统「分享到云阁」通道：Dart 侧挂在 cloudreve/share 上
    private var shareChannel: MethodChannel? = null

    /// 分享进来但 Dart 侧还没接收的文件（已复制到 files/share_inbox）
    private val pendingShareFiles = mutableListOf<Map<String, String>>()

    /// 分享进来但读不出内容的文件名（云相册未下载 / 无权限）
    private val pendingShareFailures = mutableListOf<String>()

    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // 顺手清掉一天前的分享中转文件，避免越积越多
        clearOldShareFiles()
        // 冷启动即通过分享进入：此时 intent 里带着图片 / 视频 / 音频
        handleShareIntent(intent)
        // 新方案：ShareRelayActivity 已把文件复制好，这里只接路径
        absorbRelayFiles(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        // 应用已在后台时从相册 / 文件管理器再次分享进来
        handleShareIntent(intent)
        absorbRelayFiles(intent)
    }

    override fun provideFlutterEngine(context: Context): FlutterEngine =
        AudioServicePlugin.getFlutterEngine(context)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "saveToDownloads" -> {
                        val fileName = call.argument<String>("fileName") ?: ""
                        val sourcePath = call.argument<String>("sourcePath") ?: ""
                        try {
                            result.success(saveToDownloads(fileName, sourcePath))
                        } catch (e: Exception) {
                            result.error("SAVE_FAILED", e.message ?: "保存失败", null)
                        }
                    }
                    "ensureAppDownloadDir" -> {
                        try {
                            result.success(ensureAppDownloadDir())
                        } catch (e: Exception) {
                            result.error("ENSURE_FAILED", e.message ?: "创建目录失败", null)
                        }
                    }
                    "openAllFilesAccess" -> {
                        openAllFilesAccess()
                        result.success(null)
                    }
                    // 下载完成后「打开方式」：交给系统选择器，由用户挑一个 App 打开
                    "openFile" -> {
                        val path = call.argument<String>("path") ?: ""
                        val fileName = call.argument<String>("fileName") ?: ""
                        try {
                            result.success(openFile(path, fileName))
                        } catch (e: Exception) {
                            result.error("OPEN_FAILED", e.message ?: "打开失败", null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        // 分享接收通道：从相册 / 文件管理器「分享到云阁」进来的文件走这里
        val share = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, shareChannelName)
        share.setMethodCallHandler { call, result ->
            when (call.method) {
                // Dart 启动后主动取一次积压的分享文件
                "consumeInitial" -> {
                    dartConsumed = true
                    val out = mapOf<String, Any>(
                        "files" to pendingShareFiles.toList(),
                        "failed" to pendingShareFailures.toList(),
                    )
                    pendingShareFiles.clear()
                    pendingShareFailures.clear()
                    result.success(out)
                }
                // 清掉一天前的分享中转文件（上传是异步的，不能用完后立刻删）
                "clearCache" -> {
                    clearOldShareFiles()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        shareChannel = share
        // 后台上传前台服务：由 Dart 侧在任务开始 / 更新 / 结束时分发
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, uploadFgChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        ensureNotificationPermission()
                        val count = call.argument<Int>("count") ?: 1
                        val file = call.argument<String>("file") ?: ""
                        UploadForegroundService.start(this, count, file)
                        result.success(null)
                    }
                    "update" -> {
                        val count = call.argument<Int>("count") ?: 1
                        val file = call.argument<String>("file") ?: ""
                        val percent = call.argument<Int>("percent") ?: 0
                        UploadForegroundService.update(this, count, file, percent)
                        result.success(null)
                    }
                    "stop" -> {
                        UploadForegroundService.stop(this)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        // 后台下载前台服务：由 Dart 侧在任务开始 / 更新 / 结束时分发
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, downloadFgChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        ensureNotificationPermission()
                        val count = call.argument<Int>("count") ?: 1
                        val file = call.argument<String>("file") ?: ""
                        DownloadForegroundService.start(this, count, file)
                        result.success(null)
                    }
                    "update" -> {
                        val count = call.argument<Int>("count") ?: 1
                        val file = call.argument<String>("file") ?: ""
                        val percent = call.argument<Int>("percent") ?: 0
                        DownloadForegroundService.update(this, count, file, percent)
                        result.success(null)
                    }
                    "stop" -> {
                        DownloadForegroundService.stop(this)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        // PDF 预览通道：系统 PdfRenderer 逐页渲染成 JPEG，Dart 侧按页懒加载
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, pdfChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "open" -> {
                        val path = call.argument<String>("path") ?: ""
                        PdfBridge.execute {
                            try {
                                val pages = PdfBridge.pageCount(path)
                                mainHandler.post {
                                    result.success(mapOf("pages" to pages))
                                }
                            } catch (e: Exception) {
                                mainHandler.post {
                                    result.error(
                                        "PDF_OPEN_FAILED",
                                        e.message ?: "无法打开该 PDF",
                                        null
                                    )
                                }
                            }
                        }
                    }
                    "render" -> {
                        val path = call.argument<String>("path") ?: ""
                        val page = call.argument<Int>("page") ?: 0
                        val width = call.argument<Int>("width") ?: 1080
                        PdfBridge.execute {
                            try {
                                val bytes = PdfBridge.render(path, page, width)
                                mainHandler.post { result.success(bytes) }
                            } catch (e: Exception) {
                                mainHandler.post {
                                    result.error(
                                        "PDF_RENDER_FAILED",
                                        e.message ?: "渲染失败",
                                        null
                                    )
                                }
                            }
                        }
                    }
                    "close" -> {
                        val path = call.argument<String>("path") ?: ""
                        PdfBridge.close(path)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        // 本机相册「静默删除」通道。
        // Android 11+ 删除相册里**其它应用创建**的媒体，系统会强制弹一次
        // 「要允许云阁删除这张照片吗？」，只有持有「所有文件访问权限」
        // （MANAGE_EXTERNAL_STORAGE）时才能直接 ContentResolver.delete 静默完成。
        // 这里同时提供删除后的真实存在性查询，避免依赖 photo_manager 那个
        // 「返回请求 id 而非真正删除 id」的返回值造成误报。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, mediaChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasAllFilesAccess" -> result.success(hasAllFilesAccess())
                    "openAllFilesAccess" -> {
                        openAllFilesAccess()
                        result.success(null)
                    }
                    "deleteMedia" -> {
                        val ids = call.argument<List<String>>("ids") ?: emptyList()
                        try {
                            result.success(deleteMedia(ids))
                        } catch (e: Exception) {
                            result.error("DELETE_FAILED", e.message ?: "删除失败", null)
                        }
                    }
                    "existsMedia" -> {
                        val ids = call.argument<List<String>>("ids") ?: emptyList()
                        try {
                            result.success(existingMediaIds(ids))
                        } catch (e: Exception) {
                            result.error("QUERY_FAILED", e.message ?: "查询失败", null)
                        }
                    }
                    // 「打开方式」：把相册里这一项交给系统选择器，由用户挑 App 打开
                    "viewMedia" -> {
                        val id = call.argument<String>("id") ?: ""
                        val kind = call.argument<String>("kind") ?: "image"
                        try {
                            result.success(viewAlbumMedia(id, kind))
                        } catch (e: Exception) {
                            result.error("OPEN_FAILED", e.message ?: "打开失败", null)
                        }
                    }
                    // 分享到其它应用（微信 / QQ 等）：走系统分享面板，不复制文件
                    "shareMedia" -> {
                        val ids = call.argument<List<String>>("ids") ?: emptyList()
                        val kinds = call.argument<List<String>>("kinds") ?: emptyList()
                        try {
                            result.success(shareAlbumMedia(ids, kinds))
                        } catch (e: Exception) {
                            result.error("SHARE_FAILED", e.message ?: "分享失败", null)
                        }
                    }
                    // 传输页：把下载好的本地文件分享到其它 App
                    "shareFile" -> {
                        val path = call.argument<String>("path") ?: ""
                        val name = call.argument<String>("name") ?: ""
                        try {
                            result.success(shareLocalFile(path, name))
                        } catch (e: Exception) {
                            result.error("SHARE_FAILED", e.message ?: "分享失败", null)
                        }
                    }
                    // 传输页多选：一次分享多个本地文件（ACTION_SEND_MULTIPLE）
                    "shareFiles" -> {
                        val raw = call.argument<List<Map<String, String>>>("items")
                            ?: emptyList()
                        try {
                            result.success(shareLocalFiles(raw))
                        } catch (e: Exception) {
                            result.error("SHARE_FAILED", e.message ?: "分享失败", null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /// 是否已获得「所有文件访问权限」（Android 11+ 静默删除的前提）
    private fun hasAllFilesAccess(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.R || Environment.isExternalStorageManager()

    /// 拼出某个 MediaStore 记录的 content Uri（file 视图，图片 / 视频 / 音频通用）
    private fun mediaUri(id: Long, primary: Boolean = false): Uri {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val volume = if (primary) {
                MediaStore.VOLUME_EXTERNAL_PRIMARY
            } else {
                MediaStore.VOLUME_EXTERNAL
            }
            return MediaStore.Files.getContentUri(volume, id)
        }
        @Suppress("DEPRECATION")
        return MediaStore.Files.getContentUri("external", id)
    }

    /// 相册条目对应的**具体集合** content Uri。
    ///
    /// 分享 / 打开要用 `images/media/<id>` 这种形态，微信、QQ 和各家「打开方式」
    /// 都认得；通用的 `file/<id>` 视图有些接收方解析不了。
    private fun albumUri(id: Long, kind: String): Uri {
        val collection = when (kind) {
            "video" -> MediaStore.Video.Media.EXTERNAL_CONTENT_URI
            "audio" -> MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
            else -> MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        }
        return ContentUris.withAppendedId(collection, id)
    }

    /// 把一组相册条目转成 content Uri，顺便算出分享用的 mime。
    private fun albumUris(
        ids: List<String>,
        kinds: List<String>,
    ): Pair<List<Uri>, String> {
        val uris = ArrayList<Uri>(ids.size)
        val types = ArrayList<String>(ids.size)
        ids.forEachIndexed { i, raw ->
            val id = raw.toLongOrNull() ?: return@forEachIndexed
            val uri = albumUri(id, kinds.getOrNull(i) ?: "image")
            uris.add(uri)
            try {
                contentResolver.getType(uri)?.let { types.add(it) }
            } catch (_: Exception) {
                // 个别记录查不到类型不影响分享，mime 兜底成通配
            }
        }
        val mime = when {
            types.isEmpty() -> "*/*"
            types.all { it.startsWith("image/") } -> "image/*"
            types.all { it.startsWith("video/") } -> "video/*"
            types.all { it.startsWith("audio/") } -> "audio/*"
            else -> "*/*"
        }
        return uris to mime
    }

    /// 「打开方式」：单个文件交给系统选择器。
    private fun viewAlbumMedia(rawId: String, kind: String): Boolean {
        val id = rawId.toLongOrNull() ?: throw Exception("文件标识无效")
        val uri = albumUri(id, kind)
        val mime = try {
            contentResolver.getType(uri)
        } catch (_: Exception) {
            null
        } ?: when (kind) {
            "video" -> "video/*"
            "audio" -> "audio/*"
            else -> "image/*"
        }
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mime)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            // 选择器会把 Intent 复制给目标 App，ClipData 保证读权限一并带过去
            clipData = ClipData.newRawUri(null, uri)
        }
        return try {
            startActivity(Intent.createChooser(intent, "打开方式"))
            true
        } catch (e: ActivityNotFoundException) {
            throw Exception("没有能打开这个文件的应用")
        }
    }

    /// 分享到其它应用：走系统分享面板（微信 / QQ / 邮件等）。
    ///
    /// 直接把 MediaStore 的 content Uri 交出去，**不复制文件**：
    /// 一是瞬时、不占空间，二是接收方拿到的就是原图而不是压缩副本。
    private fun shareAlbumMedia(ids: List<String>, kinds: List<String>): Boolean {
        val (uris, mime) = albumUris(ids, kinds)
        if (uris.isEmpty()) throw Exception("没有可分享的文件")
        val intent = if (uris.size == 1) {
            Intent(Intent.ACTION_SEND).apply {
                type = mime
                putExtra(Intent.EXTRA_STREAM, uris[0])
            }
        } else {
            Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                type = mime
                putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(uris))
            }
        }
        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        // 多个文件时 ClipData 里也要逐个带上，否则个别 ROM 只授权第一个
        val clip = ClipData.newRawUri(null, uris[0])
        for (i in 1 until uris.size) {
            clip.addItem(ClipData.Item(uris[i]))
        }
        intent.clipData = clip
        return try {
            startActivity(Intent.createChooser(intent, "分享到"))
            true
        } catch (e: ActivityNotFoundException) {
            throw Exception("没有可以分享的应用")
        }
    }

    /// 直接删除媒体（静默，无系统确认弹窗）。
    ///
    /// 返回 {deleted: [...], failed: [...], needPermission: bool}：
    /// - 没有「所有文件访问权限」时不做任何删除，needPermission = true，
    ///   Dart 侧会退回到「系统确认」路径（那是 Android 强制，无法绕开）。
    private fun deleteMedia(ids: List<String>): Map<String, Any> {
        val deleted = mutableListOf<String>()
        if (!hasAllFilesAccess()) {
            return mapOf(
                "deleted" to deleted,
                "failed" to ids,
                "needPermission" to true,
            )
        }
        val failed = mutableListOf<String>()
        for (raw in ids) {
            val id = raw.toLongOrNull()
            if (id == null) {
                failed.add(raw)
                continue
            }
            var ok = false
            try {
                ok = contentResolver.delete(mediaUri(id), null, null) > 0
            } catch (_: Exception) {
                ok = false
            }
            // 部分机型（多卷存储 / SD 卡）上 external 卷删不到，换 primary 卷再试一次
            if (!ok && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                try {
                    ok = contentResolver.delete(mediaUri(id, primary = true), null, null) > 0
                } catch (_: Exception) {
                    ok = false
                }
            }
            if (ok) deleted.add(raw) else failed.add(raw)
        }
        return mapOf(
            "deleted" to deleted,
            "failed" to failed,
            "needPermission" to false,
        )
    }

    /// 查询这批 id 里**仍然存在**的部分（删除结果的唯一可信来源）
    private fun existingMediaIds(ids: List<String>): List<String> {
        if (ids.isEmpty()) return emptyList()
        val longIds = ids.mapNotNull { it.toLongOrNull() }
        if (longIds.isEmpty()) return ids
        val alive = mutableSetOf<Long>()
        val placeholders = longIds.joinToString(",") { "?" }
        val collection = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL)
        } else {
            @Suppress("DEPRECATION")
            MediaStore.Files.getContentUri("external")
        }
        try {
            contentResolver.query(
                collection,
                arrayOf(MediaStore.Files.FileColumns._ID),
                "${MediaStore.Files.FileColumns._ID} IN ($placeholders)",
                longIds.map { it.toString() }.toTypedArray(),
                null,
            )?.use { c ->
                while (c.moveToNext()) alive.add(c.getLong(0))
            }
        } catch (_: Exception) {
        }
        return ids.filter { raw ->
            val id = raw.toLongOrNull()
            id != null && alive.contains(id)
        }
    }

    /// 将已下载的临时文件写入系统公共 Download 目录
    private fun saveToDownloads(fileName: String, sourcePath: String): String {
        val source = File(sourcePath)
        if (!source.exists()) throw Exception("源文件不存在")
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            // Android 10+（分区存储）：通过 MediaStore 写入公共下载目录
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, fileName)
                put(MediaStore.MediaColumns.MIME_TYPE, mimeTypeOf(fileName))
                put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
            }
            val uri = contentResolver.insert(
                MediaStore.Downloads.EXTERNAL_CONTENT_URI, values
            ) ?: throw Exception("无法在下载目录创建文件")
            contentResolver.openOutputStream(uri)?.use { out ->
                source.inputStream().use { it.copyTo(out) }
            } ?: throw Exception("无法写入文件")
            source.delete()
            "${Environment.DIRECTORY_DOWNLOADS}/$fileName"
        } else {
            // Android 9 及以下：直接写入公共下载目录
            val dir = Environment.getExternalStoragePublicDirectory(
                Environment.DIRECTORY_DOWNLOADS
            )
            if (!dir.exists()) dir.mkdirs()
            val dest = File(dir, fileName)
            source.copyTo(dest, overwrite = true)
            source.delete()
            dest.absolutePath
        }
    }

    /// 创建应用专属下载目录 /storage/emulated/0/cloudreve
    private fun ensureAppDownloadDir(): Map<String, Any> {
        val root = Environment.getExternalStorageDirectory()
            ?: throw Exception("无法访问外部存储")
        val folder = File(root, "cloudreve")
        // Android 11+ 需「所有文件访问」权限才能写入公共存储根目录
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            if (!Environment.isExternalStorageManager()) {
                return mapOf("ok" to false, "needPermission" to true)
            }
        }
        return try {
            if (!folder.exists() && !folder.mkdirs()) {
                mapOf("ok" to false, "needPermission" to true)
            } else {
                // 验证目录可写
                val probe = File(folder, ".probe")
                probe.createNewFile()
                probe.delete()
                mapOf("ok" to true, "path" to folder.absolutePath)
            }
        } catch (e: Exception) {
            mapOf("ok" to false, "needPermission" to true)
        }
    }

    /// 打开「所有文件访问」授权页（Android 11+）
    private fun openAllFilesAccess() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        if (Environment.isExternalStorageManager()) return
        try {
            val intent = Intent(
                Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                Uri.parse("package:$packageName")
            )
            startActivity(intent)
        } catch (e: Exception) {
            try {
                startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
            } catch (_: Exception) {
                // 设备不支持该设置页，忽略
            }
        }
    }

    /// Android 13+ 请求通知权限（仅上传开始时请求一次；拒绝不影响前台服务运行）
    private fun ensureNotificationPermission() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(
                arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),
                notificationPermReqCode
            )
        }
    }

    /// 接收 ShareRelayActivity 已经复制好的文件清单（路径 / 名称 / 类型 / 大小）。
    ///
    /// 中转页负责「把 content:// 复制成真实文件」，主 Activity 只负责
    /// 「把清单交给 Dart」。这样从文件管理器分享进来时，MainActivity 的启动
    /// 路径与点图标完全一致，不会再出现 MIUI 上闪退的情况。
    private fun absorbRelayFiles(intent: Intent?) {
        val paths = intent?.getStringArrayListExtra("share_paths") ?: return
        val names = intent.getStringArrayListExtra("share_names") ?: arrayListOf()
        val mimes = intent.getStringArrayListExtra("share_mimes") ?: arrayListOf()
        val sizes = intent.getStringArrayListExtra("share_sizes") ?: arrayListOf()
        val failed = intent.getStringArrayListExtra("share_failed") ?: arrayListOf()
        // 立刻清掉 extra：Activity 因配置变化重建时不要重复入队
        intent.removeExtra("share_paths")
        intent.removeExtra("share_names")
        intent.removeExtra("share_mimes")
        intent.removeExtra("share_sizes")
        intent.removeExtra("share_failed")
        if (paths.isEmpty() && failed.isEmpty()) return
        val files = paths.filter { it.isNotEmpty() }.mapIndexed { i, p ->
            mapOf(
                "path" to p,
                "name" to (names.getOrNull(i) ?: File(p).name),
                "mime" to (mimes.getOrNull(i) ?: "application/octet-stream"),
                "size" to (sizes.getOrNull(i) ?: "0"),
            )
        }
        deliverShare(files, failed)
    }

    /// 把分享进来的文件交给 Dart：引擎 / Dart 未就绪时先攒着，等 consumeInitial 取。
    private fun deliverShare(files: List<Map<String, String>>, failed: List<String>) {
        if (files.isEmpty() && failed.isEmpty()) return
        val ch = shareChannel
        if (dartConsumed && ch != null) {
            ch.invokeMethod("onShare", mapOf("files" to files, "failed" to failed))
        } else {
            pendingShareFiles.addAll(files)
            pendingShareFailures.addAll(failed)
        }
    }

    /// 兜底路径：主 Activity 自己被当成分享目标时（目前 manifest 已不暴露，
    /// 保留以防系统 / 第三方直接 startActivity），把 content:// 复制到缓存再交给 Dart。
    private fun handleShareIntent(intent: Intent?) {
        if (intent == null) return
        val action = intent.action
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return
        val uris = mutableListOf<Uri>()
        if (action == Intent.ACTION_SEND) {
            val u: Uri? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(Intent.EXTRA_STREAM)
            }
            if (u != null) uris.add(u)
        } else {
            val list: ArrayList<Uri>? =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
                }
            if (list != null) uris.addAll(list)
        }
        // 部分 App 只塞 ClipData 不给 EXTRA_STREAM
        if (uris.isEmpty()) {
            intent.clipData?.let { cd ->
                for (i in 0 until cd.itemCount) cd.getItemAt(i)?.uri?.let { uris.add(it) }
            }
        }
        if (uris.isEmpty()) return
        // 复制放到后台线程（大视频同步拷会卡主线程），但目录用 files/ 而不是 cache/，
        // 并且复制完立刻校验字节数：相册里的云端照片常常给一个能打开、但读不到内容的流。
        Thread {
            val copied = mutableListOf<Map<String, String>>()
            val failed = mutableListOf<String>()
            for (u in uris) {
                try {
                    val item = copySharedToInbox(u)
                    if ((item["size"] ?: "0").toLong() > 0) {
                        copied.add(item)
                    } else {
                        failed.add(item["name"] ?: u.toString())
                    }
                } catch (e: Exception) {
                    failed.add(displayNameOf(u) ?: u.toString())
                }
            }
            if (copied.isEmpty() && failed.isEmpty()) return@Thread
            mainHandler.post { deliverShare(copied, failed) }
        }.start()
    }

    /// 把分享进来的 Uri 复制到 files/share_inbox（实现见 [ShareInbox]）
    private fun copySharedToInbox(uri: Uri): Map<String, String> =
        ShareInbox.copyToInbox(this, uri)

    /// 删除分享中转目录里超过 24 小时的文件（上传完成后才有资格清）
    private fun clearOldShareFiles() = ShareInbox.clearOld(this)

    /// 取 content:// 的显示名（各厂商相册普遍提供 DISPLAY_NAME）
    private fun displayNameOf(uri: Uri): String? = ShareInbox.displayNameOf(this, uri)

    /// 用系统「打开方式」打开已下载的文件。
    ///
    /// 两条取 Uri 的路：
    /// 1. 应用专属下载目录（/storage/emulated/0/cloudreve）与私有中转目录里是真实文件，
    ///    走 FileProvider 换成 content:// 交给目标 App（file:// 在 Android 7+ 会被拦截）；
    /// 2. 系统下载目录模式下任务记录里只有「Download/xxx」这类相对路径，文件已由
    ///    MediaStore 写入公共下载目录，改按文件名查 MediaStore 拿 content:// Uri。
    private fun openFile(path: String, fileName: String): Boolean {
        val mime = mimeTypeOf(fileName)
        val uri: Uri = try {
            val file = File(path)
            if (path.isNotEmpty() && file.exists()) {
                FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            } else {
                queryDownloadsUri(fileName)
                    ?: throw Exception("找不到文件，可能已被移动或删除")
            }
        } catch (e: IllegalArgumentException) {
            throw Exception("该目录未授权共享，无法打开：${e.message}")
        }
        val view = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mime)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            // 选择器会把 Intent 复制给目标 App，ClipData 保证读权限一并带过去
            clipData = ClipData.newRawUri(fileName, uri)
        }
        return try {
            startActivity(Intent.createChooser(view, "打开方式"))
            true
        } catch (e: ActivityNotFoundException) {
            throw Exception("没有能打开「$fileName」的应用")
        }
    }

    /// 把下载好的本地文件分享到其它 App（微信 / QQ / 邮件……）。
    /// 走 FileProvider 换 content:// 再拉起系统分享面板，不复制文件本体。
    /// 本地路径 → 可分享的 content:// Uri（FileProvider，必要时回查 MediaStore）
    private fun shareUriOf(path: String, name: String): Uri = try {
        val file = File(path)
        if (path.isNotEmpty() && file.exists()) {
            FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
        } else {
            queryDownloadsUri(name)
                ?: throw Exception("找不到文件，可能已被移动或删除")
        }
    } catch (e: IllegalArgumentException) {
        throw Exception("该目录未授权共享，无法分享：${e.message}")
    }

    /// 多文件分享：一个 chooser 里发多张 / 多个文件
    private fun shareLocalFiles(items: List<Map<String, String>>): Boolean {
        val uris = mutableListOf<Uri>()
        var firstMime: String? = null
        var clip: ClipData? = null
        for (item in items) {
            val path = item["path"] ?: ""
            val name = item["name"] ?: ""
            val uri = try {
                shareUriOf(path, name)
            } catch (_: Exception) {
                continue
            }
            uris.add(uri)
            if (firstMime == null) firstMime = mimeTypeOf(name)
            // ClipData 没有公开的无参构造，用第一条建，其余追加
            val c = clip
            if (c == null) {
                clip = ClipData.newRawUri(name, uri)
            } else {
                c.addItem(ClipData.Item(uri))
            }
        }
        if (uris.isEmpty()) throw Exception("所有文件都找不到了，可能已被移动或删除")
        val send = Intent(
            if (uris.size > 1) Intent.ACTION_SEND_MULTIPLE else Intent.ACTION_SEND
        ).apply {
            // 多个不同类型文件时只能给 */*，单个就按扩展名给准确的 mime
            type = if (uris.size > 1) "*/*" else (firstMime ?: "*/*")
            if (uris.size > 1) {
                putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(uris))
            } else {
                putExtra(Intent.EXTRA_STREAM, uris.first())
            }
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            // 微信等只认 ClipData 里的读权限
            clipData = clip
        }
        return try {
            startActivity(Intent.createChooser(send, "分享到"))
            true
        } catch (e: ActivityNotFoundException) {
            throw Exception("没有能接收这些文件的应用")
        }
    }

    private fun shareLocalFile(path: String, name: String): Boolean {
        val mime = mimeTypeOf(name)
        val uri: Uri = shareUriOf(path, name)
        val send = Intent(Intent.ACTION_SEND).apply {
            type = mime
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            // 目标 App（尤其微信）只认 ClipData 里的读权限
            clipData = ClipData.newRawUri(name, uri)
        }
        return try {
            startActivity(Intent.createChooser(send, "分享到"))
            true
        } catch (e: ActivityNotFoundException) {
            throw Exception("没有能接收「$name」的应用")
        }
    }

    /// 按文件名在系统公共下载目录里查最近的同名文件
    private fun queryDownloadsUri(fileName: String): Uri? {
        // MediaStore.Downloads 是 API 29 才有的类，低版本走不到这里也不能碰
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        if (fileName.isEmpty()) return null
        val projection = arrayOf(MediaStore.Downloads._ID)
        val selection = "${MediaStore.Downloads.DISPLAY_NAME}=?"
        contentResolver.query(
            MediaStore.Downloads.EXTERNAL_CONTENT_URI,
            projection,
            selection,
            arrayOf(fileName),
            "${MediaStore.Downloads.DATE_ADDED} DESC"
        )?.use { c ->
            if (c.moveToFirst()) {
                return ContentUris.withAppendedId(
                    MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                    c.getLong(0)
                )
            }
        }
        return null
    }

    private fun mimeTypeOf(name: String): String {
        val ext = name.substringAfterLast('.', "").lowercase()
        return when (ext) {
            "jpg", "jpeg" -> "image/jpeg"
            "png" -> "image/png"
            "gif" -> "image/gif"
            "webp" -> "image/webp"
            "bmp" -> "image/bmp"
            "mp4" -> "video/mp4"
            "mkv" -> "video/x-matroska"
            "mov" -> "video/quicktime"
            "mp3" -> "audio/mpeg"
            "wav" -> "audio/wav"
            "flac" -> "audio/flac"
            "aac" -> "audio/aac"
            "pdf" -> "application/pdf"
            "doc" -> "application/msword"
            "docx" -> "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
            "xls" -> "application/vnd.ms-excel"
            "xlsx" -> "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
            "ppt" -> "application/vnd.ms-powerpoint"
            "pptx" -> "application/vnd.openxmlformats-officedocument.presentationml.presentation"
            "txt" -> "text/plain"
            "md" -> "text/markdown"
            "zip" -> "application/zip"
            "rar" -> "application/vnd.rar"
            "7z" -> "application/x-7z-compressed"
            "apk" -> "application/vnd.android.package-archive"
            else -> "application/octet-stream"
        }
    }
}
