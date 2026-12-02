@file:androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
package dev.oleniy.music.storage

import android.content.Context
import android.net.Uri
import dev.oleniy.music.data.AudioQuality
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.transformer.*
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.File
import java.util.UUID
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

data class StoredAudio(val path: String, val sourceBytes: Long, val storedBytes: Long, val codec: String)

class CompactAudioStore(private val context: Context) {
    private val encoding = Mutex()
    val key = AudioKey()

    /** Always keep the original when the requested conversion cannot reduce size. */
    suspend fun store(source: File, quality: AudioQuality, consumeSource: Boolean = false,
                      onStage: suspend (String) -> Unit = {}): StoredAudio = encoding.withLock {
        withContext(Dispatchers.IO) {
            val folder = File(context.filesDir, "tracks").apply { mkdirs() }
            // Immutable unique container versions: replacing an offline copy cannot corrupt
            // a DataSource already reading the prior file, or an earlier saved DB reference.
            val version = UUID.randomUUID().toString()
            val encoded = File(folder, "$version.encoding.m4a")
            val partial = File(folder, "$version.encrypting")
            val destination = File(folder, "$version.opv")
            val size = source.length()
            require(size > 0) { "Пустой аудиофайл" }
            var selected = source
            var codec = "исходный"
            try {
                encoded.delete()
                if (quality != AudioQuality.ORIGINAL) {
                    onStage("Сжатие аудио · AAC ${quality.kbps} кбит/с")
                    try {
                        val result = withTimeout(90 * 60 * 1000L) { encode(source, encoded, quality.kbps * 1000) }
                        if (encoded.length() in 1 until size) {
                            selected = encoded
                            val actual = result.averageAudioBitrate.takeIf { it > 0 }?.let { (it + 500)/1000 }
                            codec = "AAC · цель ${quality.kbps} кбит/с" + (actual?.let { " · факт $it" } ?: "")
                        } else codec = "исходный · сжатие не уменьшило размер"
                    } catch (cancelled: CancellationException) { throw cancelled }
                    catch (_: Exception) {
                        // Never silently use 64 when the user requested 128/320.
                        codec = "исходный · AAC ${quality.kbps} недоступен"
                    }
                }
                ensureActive()
                // Encoding has finished; only one plaintext input remains alongside the
                // selected representation during encryption, not input+encoded+container.
                if (selected == encoded) {
                    if (consumeSource) source.delete()
                } else encoded.delete()
                onStage("Шифрование офлайн-контейнера")
                val job = currentCoroutineContext()
                EncryptedAudio.write(selected, partial, key.getOrCreate()) { job.ensureActive() }
                ensureActive()
                check(partial.renameTo(destination)) { "Не удалось сохранить защищённый трек" }
                StoredAudio(destination.absolutePath, size, destination.length(), codec)
            } finally {
                encoded.delete()
                partial.delete()
            }
        }
    }

    private suspend fun encode(source: File, destination: File, bitrate: Int) = withContext(Dispatchers.Main.immediate) {
        suspendCancellableCoroutine<ExportResult> { continuation ->
            val encoder = DefaultEncoderFactory.Builder(context)
                .setRequestedAudioEncoderSettings(AudioEncoderSettings.Builder().setBitrate(bitrate).build()).build()
            val transformer = Transformer.Builder(context).setAudioMimeType(MimeTypes.AUDIO_AAC)
                .setEncoderFactory(encoder).addListener(object : Transformer.Listener {
                    override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                        if (continuation.isActive) continuation.resume(exportResult)
                    }
                    override fun onError(composition: Composition, exportResult: ExportResult, exportException: ExportException) {
                        if (continuation.isActive) continuation.resumeWithException(exportException)
                    }
                }).build()
            continuation.invokeOnCancellation {
                android.os.Handler(android.os.Looper.getMainLooper()).post { transformer.cancel() }
            }
            try {
                val edited = EditedMediaItem.Builder(MediaItem.fromUri(Uri.fromFile(source))).setRemoveVideo(true).build()
                transformer.start(edited, destination.absolutePath)
            } catch (error: Exception) {
                transformer.cancel()
                if (continuation.isActive) continuation.resumeWithException(error)
            }
        }
    }
}
