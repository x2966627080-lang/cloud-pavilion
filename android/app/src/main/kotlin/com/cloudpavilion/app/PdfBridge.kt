package com.cloudpavilion.app

import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.Executors

/// PDF 渲染桥：用系统自带的 [PdfRenderer]（API 21+）把 PDF 逐页画成 JPEG 交给 Flutter。
///
/// 之所以不用第三方 PDF 库：一是省 APK 体积，二是系统渲染器的字体 / 加密 /
/// 页面尺寸行为跟系统 PDF 阅读器一致，不会出现某些字体缺字的排版错乱。
///
/// 注意两点：
/// * [PdfRenderer] 不是线程安全的，所有调用都串行丢进单线程池；
/// * 同一个文件反复翻页不要反复 open（open 一次要解析 xref），这里按路径缓存，
///   最多保留 3 份，超出就关掉最久没用的。
object PdfBridge {
    private const val MAX_CACHED = 3

    private val executor = Executors.newSingleThreadExecutor()

    /// accessOrder = true 的 LRU：最近用过的排到队尾
    private val cache = LinkedHashMap<String, PdfRenderer>(4, 0.75f, true)

    /// 串行执行（PdfRenderer 内部持有原生句柄，不能并发）
    fun execute(task: () -> Unit) = executor.execute(task)

    fun pageCount(path: String): Int = obtain(path).pageCount

    /// 把第 [index] 页渲染成宽 [targetWidth] 的 JPEG 字节
    fun render(path: String, index: Int, targetWidth: Int): ByteArray {
        val renderer = obtain(path)
        if (index < 0 || index >= renderer.pageCount) {
            throw IllegalArgumentException("页码超出范围")
        }
        var page: PdfRenderer.Page? = null
        var bitmap: Bitmap? = null
        try {
            page = renderer.openPage(index)
            val width = targetWidth.coerceIn(320, 2400)
            val height = (width * page.height.toFloat() / page.width.toFloat())
                .toInt().coerceAtLeast(1)
            bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            // PdfRenderer 只画内容不铺底色，透明区域会变黑，先刷白
            bitmap.eraseColor(Color.WHITE)
            page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
            val out = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.JPEG, 88, out)
            return out.toByteArray()
        } finally {
            try {
                page?.close()
            } catch (_: Exception) {
            }
            try {
                bitmap?.recycle()
            } catch (_: Exception) {
            }
        }
    }

    fun close(path: String) {
        val removed = cache.remove(path)
        try {
            removed?.close()
        } catch (_: Exception) {
        }
    }

    fun closeAll() {
        cache.values.forEach {
            try {
                it.close()
            } catch (_: Exception) {
            }
        }
        cache.clear()
    }

    private fun obtain(path: String): PdfRenderer {
        cache[path]?.let { return it }
        val file = File(path)
        if (!file.exists()) throw IllegalStateException("文件不存在")
        if (file.length() <= 0L) throw IllegalStateException("文件内容为空")
        val pfd = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
        // PdfRenderer 会接管这个 fd，异常时自己负责关掉，避免泄漏
        val renderer = try {
            PdfRenderer(pfd)
        } catch (e: Exception) {
            try {
                pfd.close()
            } catch (_: Exception) {
            }
            throw e
        }
        cache[path] = renderer
        // 超出上限：关掉最久没用的那些
        while (cache.size > MAX_CACHED) {
            val eldest = cache.entries.iterator().next()
            cache.remove(eldest.key)
            try {
                eldest.value.close()
            } catch (_: Exception) {
            }
        }
        return renderer
    }
}
