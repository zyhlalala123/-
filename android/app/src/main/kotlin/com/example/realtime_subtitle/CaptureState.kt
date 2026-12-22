package com.example.realtime_subtitle

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/** Cross-component state shared between the Activity, the foreground service and Flutter. */
object CaptureState {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var eventSink: EventChannel.EventSink? = null
    private var methodChannel: MethodChannel? = null
    private val diagLines = ArrayList<String>()
    private const val MAX_DIAG_LINES = 200

    // Audio emit diagnostics: whether the native->Dart handoff is happening.
    private var emitOk = 0
    private var emitNull = 0
    private var emitErr = 0

    var updateListener: ((String) -> Unit)? = null

    // Latest subtitle style pushed from Flutter; the service applies it on
    // creation and whenever this value changes at runtime.
    @Volatile
    var subtitleStyle: Map<String, Any?> = mapOf()
    var styleListener: ((Map<String, Any?>) -> Unit)? = null

    fun applyStyle(style: Map<String, Any?>) {
        subtitleStyle = style
        mainHandler.post { styleListener?.invoke(style) }
    }

    fun bindMethodChannel(channel: MethodChannel?) {
        methodChannel = channel
        replayDiag()
    }

    /** Send a diagnostic line to Flutter. Buffered until a channel is available. */
    fun diag(msg: String) {
        android.util.Log.d("CaptureDiag", msg)
        synchronized(diagLines) {
            diagLines.add(msg)
            if (diagLines.size > MAX_DIAG_LINES) {
                diagLines.subList(0, diagLines.size - MAX_DIAG_LINES).clear()
            }
        }
        mainHandler.post {
            methodChannel?.invokeMethod("onDiag", msg)
        }
    }

    private fun replayDiag() {
        val snapshot: List<String>
        synchronized(diagLines) { snapshot = ArrayList(diagLines) }
        mainHandler.post {
            for (line in snapshot) methodChannel?.invokeMethod("onDiag", line)
        }
    }

    fun setSink(sink: EventChannel.EventSink?) {
        eventSink = sink
        diag("eventSink set? ${sink != null}")
    }

    /**
     * Hand PCM bytes to Dart.
     *
     * eventSink.success() is annotated @UiThread — calling it from the capture
     * thread throws "Methods marked with @UiThread must be executed on the
     * main thread". So we hop to the main looper here. The foreground service
     * keeps the process alive, so the main looper keeps running in background.
     */
    fun emit(pcm: ByteArray) {
        mainHandler.post {
            val sink = eventSink
            if (sink == null) {
                emitNull++
                if (emitNull <= 3 || emitNull % 200 == 0) {
                    methodChannel?.invokeMethod("onDiag", "emit丢帧: sink=null 累计=$emitNull")
                }
                return@post
            }
            try {
                sink.success(pcm)
                emitOk++
                if (emitOk <= 3 || emitOk % 100 == 0) {
                    methodChannel?.invokeMethod("onDiag", "emit成功: 累计=$emitOk 最近=${pcm.size}字节")
                }
            } catch (e: Exception) {
                emitErr++
                if (emitErr <= 3) {
                    methodChannel?.invokeMethod("onDiag", "emit异常: ${e.javaClass.simpleName}: ${e.message}")
                }
            }
        }
    }

    fun updateSubtitle(text: String) {
        mainHandler.post { updateListener?.invoke(text) }
    }
}
