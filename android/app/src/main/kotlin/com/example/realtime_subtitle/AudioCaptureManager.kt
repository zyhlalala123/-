package com.example.realtime_subtitle

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.projection.MediaProjection
import android.util.Log
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Captures the audio being played by other apps (e.g. a browser) via
 * AudioPlaybackCapture (Android 10+). Delivers mono 16kHz PCM16 bytes.
 * Flutter's StandardMessageCodec does NOT support float[], so we ship raw
 * PCM16 little-endian bytes (byte[] -> Uint8List) and convert in Dart.
 */
class AudioCaptureManager(
    private val projection: MediaProjection,
    private val onPcm: (ByteArray) -> Unit
) {
    private val running = AtomicBoolean(false)
    private var audioRecord: AudioRecord? = null
    private var thread: Thread? = null

    companion object {
        private const val TAG = "AudioCapture"
        private const val SAMPLE_RATE = 16000
    }

    fun start() {
        if (running.get()) return
        try {
            val captureConfig = AudioPlaybackCaptureConfiguration.Builder(projection)
                .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
                .addMatchingUsage(AudioAttributes.USAGE_GAME)
                .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
                .build()
            CaptureState.diag("captureConfig 构建成功")

            val audioFormat = AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(SAMPLE_RATE)
                .setChannelMask(AudioFormat.CHANNEL_IN_MONO)
                .build()

            val minBuffer = AudioRecord.getMinBufferSize(
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT
            )
            val bufferSize = maxOf(minBuffer, SAMPLE_RATE / 5 * 2)
            CaptureState.diag("minBuffer=$minBuffer bufferSize=$bufferSize")

            val record = AudioRecord.Builder()
                .setAudioFormat(audioFormat)
                .setAudioPlaybackCaptureConfig(captureConfig)
                .setBufferSizeInBytes(bufferSize)
                .build()

            if (record.state != AudioRecord.STATE_INITIALIZED) {
                CaptureState.diag("❌ AudioRecord 初始化失败 state=${record.state}")
                return
            }
            CaptureState.diag("AudioRecord 初始化成功 state=${record.state}")

            audioRecord = record
            running.set(true)
            record.startRecording()
            CaptureState.diag("startRecording 调用, recordingState=${record.recordingState}")

            thread = Thread {
                val shorts = ShortArray(bufferSize / 2)
                var totalRead = 0L
                var diagCount = 0
                var peakSeen = 0
                while (running.get()) {
                    val read = record.read(shorts, 0, shorts.size)
                    if (read > 0) {
                        var peak = 0
                        for (i in 0 until read) {
                            val a = if (shorts[i] < 0) -shorts[i].toInt() else shorts[i].toInt()
                            if (a > peak) peak = a
                        }
                        if (peak > peakSeen) peakSeen = peak
                        // little-endian PCM16 -> byte[]
                        val bytes = ByteArray(read * 2)
                        for (i in 0 until read) {
                            val s = shorts[i].toInt()
                            bytes[i * 2] = (s and 0xFF).toByte()
                            bytes[i * 2 + 1] = ((s shr 8) and 0xFF).toByte()
                        }
                        totalRead += read
                        if (diagCount < 8) {
                            CaptureState.diag("read#$diagCount=$read 峰值=$peak 累计=$totalRead")
                            diagCount++
                        }
                        onPcm(bytes)
                    } else if (read < 0) {
                        CaptureState.diag("❌ AudioRecord read 错误码=$read")
                        break
                    }
                }
                CaptureState.diag("采集线程结束, 总帧=$totalRead 全局峰值=$peakSeen")
            }.apply {
                isDaemon = true
                start()
            }
        } catch (e: Exception) {
            CaptureState.diag("❌ 音频采集异常: ${e.javaClass.simpleName}: ${e.message}")
            Log.e(TAG, "audio start failed", e)
        }
    }

    fun stop() {
        CaptureState.diag("AudioCaptureManager.stop")
        running.set(false)
        try { audioRecord?.stop() } catch (_: Exception) {}
        try { audioRecord?.release() } catch (_: Exception) {}
        audioRecord = null
        thread?.interrupt()
        thread = null
    }
}
