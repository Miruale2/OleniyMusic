package dev.oleniy.oleniy_music

import android.media.audiofx.Visualizer
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import kotlin.math.sqrt

// Only two normalized levels leave the worker. Never open a microphone or
// forward raw samples. Session zero is Android's mixed playback output.
class HaloMeter : EventChannel.StreamHandler {
    private val main = Handler(Looper.getMainLooper())
    private var stop: (() -> Unit)? = null

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
        onCancel(null)
        val thread = HandlerThread("WaveSoundLevels").apply { start() }
        val worker = Handler(thread.looper)
        var meter: Visualizer? = null
        val release = {
            worker.post {
                runCatching { meter?.release() }
                thread.quitSafely()
            }
            Unit
        }
        stop = release
        worker.post {
            try {
                val v = Visualizer(0)
                meter = v
                v.setEnabled(false)
                v.captureSize = Visualizer.getCaptureSizeRange()[1].coerceAtMost(1024)
                val listener = object : Visualizer.OnDataCaptureListener {
                    override fun onWaveFormDataCapture(v: Visualizer, data: ByteArray, rate: Int) {}
                    override fun onFftDataCapture(v: Visualizer, data: ByteArray, rate: Int) {
                        var low = 0.0
                        var high = 0.0
                        for (i in 2 until data.size step 2) {
                            val re = data[i].toInt()
                            val im = data[i + 1].toInt()
                            val energy = re * re + im * im
                            val hz = (i / 2) * (rate / 1000.0) / data.size
                            if (hz < 200) low += energy else if (hz < 6000) high += energy
                        }
                        val levels = listOf((sqrt(low) / 75).coerceIn(0.0, 1.0),
                            (sqrt(high) / 100).coerceIn(0.0, 1.0))
                        main.post { if (stop === release) sink.success(levels) }
                    }
                }
                check(v.setDataCaptureListener(listener, minOf(20000, Visualizer.getMaxCaptureRate()), false, true) == Visualizer.SUCCESS)
                check(v.setEnabled(true) == Visualizer.SUCCESS)
            } catch (_: Exception) {
                main.post {
                    if (stop === release) {
                        onCancel(null)
                        sink.error("unavailable", "Визуализатор Android недоступен", null)
                    }
                }
            }
        }
    }

    override fun onCancel(arguments: Any?) {
        stop?.invoke()
        stop = null
    }
}
