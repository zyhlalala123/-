package com.example.realtime_subtitle

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val methodChannelName = "com.realtime_subtitle/control"
    private val eventChannelName = "com.realtime_subtitle/audio"
    private var methodChannel: MethodChannel? = null

    companion object {
        private const val REQ_AUDIO = 2001
        private const val REQ_SCREEN = 2002
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, methodChannelName)
        CaptureState.bindMethodChannel(methodChannel)
        methodChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "requestOverlayPermission" -> {
                    CaptureState.diag("请求悬浮窗权限")
                    if (!Settings.canDrawOverlays(this)) {
                        val intent = Intent(
                            Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                            Uri.parse("package:$packageName")
                        )
                        startActivity(intent)
                    }
                    result.success(null)
                }
                "hasOverlayPermission" -> result.success(Settings.canDrawOverlays(this))
                "getAppVersion" -> {
                    val pi = packageManager.getPackageInfo(packageName, 0)
                    @Suppress("DEPRECATION")
                    val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P)
                        pi.longVersionCode else pi.versionCode.toLong()
                    result.success(mapOf(
                        "versionName" to (pi.versionName ?: ""),
                        "versionCode" to code
                    ))
                }
                "canInstallUnknown" -> {
                    // Android 8+ (API 26+) requires explicit "install unknown apps"
                    // consent. minSdk is 29, so this is always relevant here.
                    result.success(packageManager.canRequestPackageInstalls())
                }
                "requestInstallPermission" -> {
                    val intent = Intent(
                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.parse("package:$packageName")
                    )
                    intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    try {
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        CaptureState.diag("打开安装权限设置失败: ${e.message}")
                        result.success(false)
                    }
                }
                "installApk" -> {
                    val path = call.argument<String>("path") ?: ""
                    try {
                        val file = java.io.File(path)
                        if (!file.exists()) {
                            CaptureState.diag("APK 不存在: $path")
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        val apkUri = androidx.core.content.FileProvider.getUriForFile(
                            this, "$packageName.fileprovider", file
                        )
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(apkUri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        CaptureState.diag("安装 APK 失败: ${e.message}")
                        result.success(false)
                    }
                }
                "openUrl" -> {
                    val url = call.argument<String>("url") ?: ""
                    // Only allow web URLs: prevents arbitrary schemes (file://,
                    // tel:, custom app schemes) from being launched via this channel.
                    val scheme = runCatching { Uri.parse(url).scheme }.getOrNull()?.lowercase()
                    if (scheme != "https" && scheme != "http") {
                        CaptureState.diag("拒绝打开非 http(s) 链接: $scheme")
                        result.success(false)
                    } else {
                        try {
                            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url))
                            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            CaptureState.diag("打开网址失败: ${e.message}")
                            result.success(false)
                        }
                    }
                }
                "startCapture" -> {
                    val audioOk = ContextCompat.checkSelfPermission(
                        this, Manifest.permission.RECORD_AUDIO
                    ) == PackageManager.PERMISSION_GRANTED
                    val overlayOk = Settings.canDrawOverlays(this)
                    CaptureState.diag("startCapture: 录音权限=$audioOk 悬浮窗=$overlayOk")
                    if (audioOk) {
                        requestScreenCapture()
                    } else {
                        CaptureState.diag("请求 RECORD_AUDIO 权限")
                        ActivityCompat.requestPermissions(
                            this, arrayOf(Manifest.permission.RECORD_AUDIO), REQ_AUDIO
                        )
                    }
                    result.success(null)
                }
                "stopCapture" -> {
                    CaptureState.diag("stopCapture")
                    stopService(Intent(this, SubtitleService::class.java))
                    methodChannel?.invokeMethod("onCaptureState", false)
                    result.success(null)
                }
                "updateSubtitle" -> {
                    val text = call.argument<String>("text") ?: ""
                    CaptureState.updateSubtitle(text)
                    result.success(null)
                }
                "applyStyle" -> {
                    // Numbers arrive as Long/Double; normalize to the types the
                    // service expects (Float for sizes, Int for colors).
                    val style = mapOf<String, Any?>(
                        "fontSize" to (call.argument<Number>("fontSize")?.toFloat() ?: 17f),
                        "textColor" to (call.argument<Number>("textColor")?.toInt() ?: 0xFFFFFFFF.toInt()),
                        "bgColor" to (call.argument<Number>("bgColor")?.toInt() ?: 0xB2000000.toInt()),
                        "lineSpacing" to (call.argument<Number>("lineSpacing")?.toDouble() ?: 1.15),
                        "fontFamily" to (call.argument<String>("fontFamily") ?: "normal")
                    )
                    CaptureState.applyStyle(style)
                    CaptureState.diag("applyStyle: size=${style["fontSize"]} font=${style["fontFamily"]}")
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, eventChannelName)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    CaptureState.setSink(events)
                }
                override fun onCancel(arguments: Any?) {
                    CaptureState.setSink(null)
                }
            })
        CaptureState.diag("MainActivity 就绪 SDK=${Build.VERSION.SDK_INT}")
    }

    override fun onRequestPermissionsResult(
        requestCode: Int, permissions: Array<out String>, grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        CaptureState.diag("权限回调 REQ=$requestCode granted=$granted")
        if (requestCode == REQ_AUDIO && granted) {
            requestScreenCapture()
        } else if (requestCode == REQ_AUDIO) {
            CaptureState.diag("录音权限被拒绝")
            methodChannel?.invokeMethod("onError", "需要录音权限才能采集浏览器音频")
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_SCREEN) {
            val ok = resultCode == Activity.RESULT_OK
            CaptureState.diag("投屏回调 resultCode=$resultCode ok=$ok data非空=${data != null}")
            if (ok && data != null) {
                CaptureState.diag("启动 SubtitleService")
                SubtitleService.start(this, resultCode, data)
                methodChannel?.invokeMethod("onCaptureState", true)
            } else {
                CaptureState.diag("投屏授权失败或被取消")
                methodChannel?.invokeMethod("onCaptureState", false)
            }
        }
    }

    private fun requestScreenCapture() {
        CaptureState.diag("请求投屏/录屏授权")
        val manager = getSystemService(android.content.Context.MEDIA_PROJECTION_SERVICE)
            as android.media.projection.MediaProjectionManager
        startActivityForResult(manager.createScreenCaptureIntent(), REQ_SCREEN)
    }
}
