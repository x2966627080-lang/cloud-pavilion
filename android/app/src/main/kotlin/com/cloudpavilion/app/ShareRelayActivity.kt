package com.cloudpavilion.app

import android.app.Activity
import android.content.Intent
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.util.TypedValue
import android.view.Gravity
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import android.widget.Toast

/**
 * 「发送到云阁」中转页。
 *
 * 为什么不直接在 MainActivity 上挂 ACTION_SEND：
 * 从第三方相册 / 文件管理器把 Flutter 主 Activity 当分享目标拉起时，
 * 在 MIUI 上会出现「闪一下又退回文件管理器」——主 Activity 的启动路径
 * 和点图标启动并不一样（外部 App 拉起 + singleTop + 复用 audio_service 的
 * FlutterEngine）。这里换成一个独立的原生中转页：
 *
 *   1. 接收 ACTION_SEND / ACTION_SEND_MULTIPLE 的 content:// 文件；
 *   2. 在后台线程把它们复制进 files/share_inbox（不占 cache，避免被系统清掉）；
 *   3. 用和点图标启动完全一样的方式拉起 MainActivity，把路径通过 extra 传过去；
 *   4. 自己立刻 finish，用户看到的就是「云阁」正常打开。
 *
 * 复制期间显示一张很小的卡片，避免大视频（几百 MB）时用户以为没反应。
 */
class ShareRelayActivity : Activity() {
    private var titleView: TextView? = null
    private var subView: TextView? = null

    @Suppress("DEPRECATION")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // 转场不做动画：从分享面板进来不要有推入感
        overridePendingTransition(0, 0)
        window.addFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
        window.setDimAmount(0.38f)

        val uris = collectUris(intent)
        if (uris.isEmpty()) {
            // 分享的是纯文本 / 链接这类没有文件的内容：给一句提示再退出，
            // 否则用户点了「发送到云阁」会以为应用没反应
            Toast.makeText(this, "没有可上传的文件", Toast.LENGTH_SHORT).show()
            finish()
            return
        }
        setContentView(buildView(uris.size))
        copyAsync(uris)
    }

    /// 从分享 Intent 里取出所有 content:// （部分 App 只塞 ClipData 不给 EXTRA_STREAM）
    private fun collectUris(intent: Intent?): List<Uri> {
        if (intent == null) return emptyList()
        val action = intent.action
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) {
            return emptyList()
        }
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
        if (uris.isEmpty()) {
            intent.clipData?.let { cd ->
                for (i in 0 until cd.itemCount) cd.getItemAt(i)?.uri?.let { uris.add(it) }
            }
        }
        // 同一个 Uri 重复出现（部分系统会同时塞 EXTRA_STREAM 和 ClipData）
        return uris.distinctBy { it.toString() }
    }

    private fun copyAsync(uris: List<Uri>) {
        Thread {
            val paths = ArrayList<String>()
            val names = ArrayList<String>()
            val mimes = ArrayList<String>()
            val sizes = ArrayList<String>()
            val failed = ArrayList<String>()
            uris.forEachIndexed { i, uri ->
                val name = ShareInbox.displayNameOf(this, uri) ?: uri.toString()
                postSub(if (uris.size > 1) "${i + 1}/${uris.size} · $name" else name)
                try {
                    val item = ShareInbox.copyToInbox(this, uri)
                    val size = (item["size"] ?: "0").toLongOrNull() ?: 0L
                    if (size > 0) {
                        paths.add(item["path"] ?: "")
                        names.add(item["name"] ?: name)
                        mimes.add(item["mime"] ?: "application/octet-stream")
                        sizes.add(size.toString())
                    } else {
                        failed.add(item["name"] ?: name)
                    }
                } catch (_: Exception) {
                    failed.add(name)
                }
            }
            runOnUiThread { openApp(paths, names, mimes, sizes, failed) }
        }.start()
    }

    private fun postSub(text: String) {
        runOnUiThread { subView?.text = text }
    }

    /// 用和点桌面图标一致的方式拉起主界面，并把已复制好的文件交过去
    @Suppress("DEPRECATION")
    private fun openApp(
        paths: List<String>,
        names: List<String>,
        mimes: List<String>,
        sizes: List<String>,
        failed: List<String>,
    ) {
        if (isFinishing || isDestroyed) return
        if (paths.isEmpty() && failed.isEmpty()) {
            finish()
            return
        }
        val i = Intent(this, MainActivity::class.java).apply {
            action = Intent.ACTION_MAIN
            addCategory(Intent.CATEGORY_LAUNCHER)
            addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP
            )
            putStringArrayListExtra("share_paths", ArrayList(paths))
            putStringArrayListExtra("share_names", ArrayList(names))
            putStringArrayListExtra("share_mimes", ArrayList(mimes))
            putStringArrayListExtra("share_sizes", ArrayList(sizes))
            putStringArrayListExtra("share_failed", ArrayList(failed))
        }
        try {
            startActivity(i)
        } catch (_: Exception) {
        }
        finish()
        overridePendingTransition(0, 0)
    }

    private fun buildView(count: Int): ViewGroup {
        val root = FrameLayout(this).apply {
            setBackgroundColor(Color.TRANSPARENT)
        }
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(dp(26), dp(22), dp(26), dp(22))
            background = GradientDrawable().apply {
                cornerRadius = dp(18).toFloat()
                setColor(Color.parseColor("#F2FFFFFF"))
            }
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.CENTER
            )
        }
        val bar = ProgressBar(this).apply {
            isIndeterminate = true
            indeterminateTintList = ColorStateList.valueOf(Color.parseColor("#3A7AFE"))
            layoutParams = LinearLayout.LayoutParams(dp(30), dp(30)).apply {
                bottomMargin = dp(12)
            }
        }
        titleView = TextView(this).apply {
            text = "正在接收文件…"
            setTextColor(Color.parseColor("#1B1B1F"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            gravity = Gravity.CENTER
        }
        subView = TextView(this).apply {
            text = if (count > 1) "共 $count 个文件" else ""
            setTextColor(Color.parseColor("#8A8A8F"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
            gravity = Gravity.CENTER
            maxLines = 2
            setPadding(0, dp(5), 0, 0)
        }
        card.addView(bar)
        card.addView(titleView)
        card.addView(subView)
        root.addView(card)
        root.setOnClickListener { /* 吞掉点击，避免误触底层界面 */ }
        return root
    }

    private fun dp(v: Int): Int = TypedValue.applyDimension(
        TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), resources.displayMetrics
    ).toInt()
}
