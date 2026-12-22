package com.example.realtime_subtitle

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.IBinder
import android.provider.Settings
import android.util.Log
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import kotlin.math.max

/** Foreground service: keeps audio capture alive and renders the subtitle overlay. */
class SubtitleService : Service() {
    private var projection: MediaProjection? = null
    private var capture: AudioCaptureManager? = null
    private var windowManager: WindowManager? = null

    private var overlayRoot: LinearLayout? = null
    private var overlayView: TextView? = null
    private var subtitleScroll: ScrollView? = null
    private var overlayParams: WindowManager.LayoutParams? = null
    private var lastScreenW = 0
    private var lastScreenH = 0

    // Current subtitle appearance; updated live from Flutter via CaptureState.
    private var fontSize = 17f
    private var textColor = Color.WHITE
    private var bgColor = Color.argb(178, 0, 0, 0)
    private var lineSpacing = 1.15
    private var fontFamily = "normal"

    companion object {
        private const val TAG = "SubtitleService"
        private const val CHANNEL_ID = "subtitle_capture"
        private const val EXTRA_CODE = "code"
        private const val EXTRA_DATA = "data"

        fun start(context: Context, code: Int, data: Intent) {
            val intent = Intent(context, SubtitleService::class.java).apply {
                putExtra(EXTRA_CODE, code)
                putExtra(EXTRA_DATA, data)
            }
            context.startForegroundService(intent)
        }
    }

    override fun onCreate() {
        super.onCreate()
        CaptureState.diag("Service.onCreate")
        createChannel()
        startForeground(1, buildNotification())
        CaptureState.diag("startForeground 完成")
        if (CaptureState.subtitleStyle.isNotEmpty()) {
            readStyle(CaptureState.subtitleStyle)
        }
        createOverlay()
        CaptureState.updateListener = { text ->
            overlayRoot?.post {
                overlayView?.text = text
                // Keep the newest subtitles visible as the wall grows.
                subtitleScroll?.post { subtitleScroll?.fullScroll(ScrollView.FOCUS_DOWN) }
            }
        }
        CaptureState.styleListener = { style ->
            readStyle(style)
            overlayRoot?.post { applyStyleToViews() }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        CaptureState.diag("Service.onStartCommand intent非空=${intent != null}")
        val code = intent?.getIntExtra(EXTRA_CODE, -1) ?: -1
        val data = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent?.getParcelableExtra(EXTRA_DATA, Intent::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent?.getParcelableExtra(EXTRA_DATA)
        }
        CaptureState.diag("收到 code=$code data非空=${data != null}")

        // RESULT_OK == -1: a successful authorization is exactly -1.
        if (code == Activity.RESULT_OK && data != null) {
            try {
                val manager = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
                projection = manager.getMediaProjection(code, data)
                CaptureState.diag("getMediaProjection 成功 projection非空=${projection != null}")
                projection?.registerCallback(object : MediaProjection.Callback() {
                    override fun onStop() {
                        CaptureState.diag("MediaProjection 被系统停止")
                        stopSelf()
                    }
                }, null)
                capture = AudioCaptureManager(projection!!) { pcm ->
                    CaptureState.emit(pcm)
                }
                capture?.start()
                CaptureState.diag("AudioCaptureManager.start 已调用")
            } catch (e: Exception) {
                CaptureState.diag("❌ 采集启动异常: ${e.javaClass.simpleName}: ${e.message}")
                Log.e(TAG, "capture start failed", e)
            }
        } else {
            CaptureState.diag("❌ code/data 无效, 未启动采集")
        }
        return START_STICKY
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID, "字幕采集", NotificationManager.IMPORTANCE_LOW
            ).apply { description = "正在采集浏览器音频以生成实时字幕" }
            getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
        }
    }

    private fun buildNotification(): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentTitle("实时字幕运行中")
            .setContentText("正在采集浏览器音频并翻译")
            .setOngoing(true)
            .build()
    }

    private fun readStyle(style: Map<String, Any?>) {
        (style["fontSize"] as? Number)?.let { fontSize = it.toFloat().coerceIn(8f, 48f) }
        (style["textColor"] as? Number)?.let { textColor = it.toInt() }
        (style["bgColor"] as? Number)?.let { bgColor = it.toInt() }
        (style["lineSpacing"] as? Number)?.let { lineSpacing = it.toDouble().coerceIn(0.8, 2.5) }
        (style["fontFamily"] as? String)?.let { fontFamily = it }
    }

    /** Apply the current style to the live overlay views. */
    private fun applyStyleToViews() {
        val tv = overlayView ?: return
        tv.textSize = fontSize
        tv.setTextColor(textColor)
        tv.setLineSpacing(4f, lineSpacing.toFloat())
        tv.typeface = when (fontFamily) {
            "serif" -> Typeface.SERIF
            "monospace" -> Typeface.MONOSPACE
            "bold" -> Typeface.DEFAULT_BOLD
            else -> Typeface.DEFAULT
        }
        tv.setBackgroundColor(bgColor)
        subtitleScroll?.setBackgroundColor(bgColor)
        overlayRoot?.setBackgroundColor(bgColor)
    }

    private fun createOverlay() {
        if (!Settings.canDrawOverlays(this)) {
            CaptureState.diag("❌ 悬浮窗权限未授予, 不创建悬浮窗")
            return
        }
        CaptureState.diag("创建悬浮窗")
        windowManager = getSystemService(WINDOW_SERVICE) as WindowManager
        val dm = resources.displayMetrics
        fun dp(v: Int) = (v * dm.density).toInt()

        val initW = max(dp(260), dm.widthPixels - dp(24))
        val initH = dp(230)

        // Top handle: drag the whole window around.
        val dragHandle = TextView(this).apply {
            text = "⠿  拖动移动"
            textSize = 11f
            setTextColor(Color.rgb(210, 210, 210))
            setBackgroundColor(Color.argb(220, 45, 45, 45))
            gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, dp(22)
            )
        }

        // The subtitle text itself, inside a scroll view so old lines stay reachable.
        val subtitleText = TextView(this).apply {
            text = "等待识别…"
            setPadding(dp(12), dp(8), dp(12), dp(8))
            gravity = Gravity.TOP or Gravity.START
        }
        val scroll = ScrollView(this).apply {
            isFillViewport = true
            addView(subtitleText, ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ))
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f
            )
        }

        // Bottom handle: drag to resize width and height.
        val resizeHandle = TextView(this).apply {
            text = "◢  拖动调整大小"
            textSize = 11f
            setTextColor(Color.rgb(210, 210, 210))
            setBackgroundColor(Color.argb(220, 45, 45, 45))
            gravity = Gravity.END or Gravity.CENTER_VERTICAL
            setPadding(0, 0, dp(8), 0)
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, dp(22)
            )
        }

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            addView(dragHandle)
            addView(scroll)
            addView(resizeHandle)
        }

        val params = WindowManager.LayoutParams(
            initW,
            initH,
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
            } else {
                @Suppress("DEPRECATION")
                WindowManager.LayoutParams.TYPE_PHONE
            },
            // NOT_FOCUSABLE keeps the keyboard away from the video app;
            // touch events still reach the handles and the scroll view.
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = dp(12)
            y = dm.heightPixels - initH - dp(120)
        }

        dragHandle.setOnTouchListener(object : View.OnTouchListener {
            private var sx = 0f
            private var sy = 0f
            private var ox = 0
            private var oy = 0
            override fun onTouch(v: View, e: MotionEvent): Boolean {
                when (e.action) {
                    MotionEvent.ACTION_DOWN -> {
                        sx = e.rawX; sy = e.rawY; ox = params.x; oy = params.y
                    }
                    MotionEvent.ACTION_MOVE -> {
                        params.x = ox + (e.rawX - sx).toInt()
                        params.y = oy + (e.rawY - sy).toInt()
                        runCatching { windowManager?.updateViewLayout(root, params) }
                    }
                }
                return true
            }
        })

        resizeHandle.setOnTouchListener(object : View.OnTouchListener {
            private var sx = 0f
            private var sy = 0f
            private var ow = 0
            private var oh = 0
            override fun onTouch(v: View, e: MotionEvent): Boolean {
                when (e.action) {
                    MotionEvent.ACTION_DOWN -> {
                        sx = e.rawX; sy = e.rawY; ow = params.width; oh = params.height
                    }
                    MotionEvent.ACTION_MOVE -> {
                        params.width = max(dp(200), ow + (e.rawX - sx).toInt())
                        params.height = max(dp(120), oh + (e.rawY - sy).toInt())
                        runCatching { windowManager?.updateViewLayout(root, params) }
                    }
                }
                return true
            }
        })

        try {
            windowManager?.addView(root, params)
            overlayRoot = root
            overlayView = subtitleText
            subtitleScroll = scroll
            overlayParams = params
            lastScreenW = dm.widthPixels
            lastScreenH = dm.heightPixels
            applyStyleToViews()
            CaptureState.diag("悬浮窗已添加(可拖动/缩放/滚动) 屏幕=${lastScreenW}x${lastScreenH}")
        } catch (e: Exception) {
            CaptureState.diag("❌ 悬浮窗添加失败: ${e.message}")
            Log.e(TAG, "Failed to add overlay", e)
        }
    }

    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {
        super.onConfigurationChanged(newConfig)
        CaptureState.diag("屏幕配置变化 ${newConfig.orientation}")
        // Screen rotated / entered fullscreen: re-fit the overlay back on screen.
        //-post so the new displayMetrics are in effect.
        overlayRoot?.post { refitOverlay() }
    }

    // Pull the overlay back into the visible screen after a size change.
    // Also re-adds the view so it regains the highest Z-order among overlays.
    private fun refitOverlay() {
        val root = overlayRoot ?: return
        val params = overlayParams ?: return
        val wm = windowManager ?: return
        val curW = resources.displayMetrics.widthPixels
        val curH = resources.displayMetrics.heightPixels
        if (curW == lastScreenW && curH == lastScreenH) return

        CaptureState.diag("重排悬浮窗: ${lastScreenW}x${lastScreenH} → ${curW}x${curH}")
        // Clamp window size to the new screen.
        params.width = params.width.coerceAtMost(curW - 16)
        params.height = params.height.coerceAtMost(curH - 16)
        // Clamp position so the window stays fully visible.
        params.x = params.x.coerceIn(0, (curW - params.width).coerceAtLeast(0))
        params.y = params.y.coerceIn(0, (curH - params.height).coerceAtLeast(0))
        lastScreenW = curW
        lastScreenH = curH
        try {
            // Re-add to refresh Z-order above the video layer, then update layout.
            wm.removeViewImmediate(root)
            wm.addView(root, params)
            CaptureState.diag("悬浮窗重排完成 pos=(${params.x},${params.y}) size=${params.width}x${params.height}")
        } catch (e: Exception) {
            CaptureState.diag("悬浮窗重排异常: ${e.message}")
        }
    }

    override fun onDestroy() {
        CaptureState.diag("Service.onDestroy")
        capture?.stop()
        projection?.stop()
        overlayRoot?.let { runCatching { windowManager?.removeView(it) } }
        overlayRoot = null
        overlayView = null
        subtitleScroll = null
        overlayParams = null
        CaptureState.updateListener = null
        CaptureState.styleListener = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
