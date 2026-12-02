@file:androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
package dev.oleniy.music.storage

import android.content.Context
import android.net.Uri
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

    /** AAC-LC 64 kbit/s is supported by Android 8+. Already smaller audio is not inflated. */
    suspend fun store(source: File, onStage: suspend (String) -> Unit = {}): StoredAudio = encoding.withLock {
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
                onStage("Сжатие аудио · AAC 64 кбит/с")
                encoded.delete()
                try {
                    withTimeout(90 * 60 * 1000L) { encode(source, encoded) }
                    if (encoded.length() in 1 until size) { selected = encoded; codec = "AAC 64 кбит/с" }
                } catch (cancelled: CancellationException) { throw cancelled }
                catch (_: Exception) {
                    // Keep valid input if a device encoder cannot handle it, but still encrypt it.
                    codec = "исходный · кодировщик недоступен"
                }
                ensureActive()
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

    private suspend fun encode(source: File, destination: File) = withContext(Dispatchers.Main.immediate) {
        suspendCancellableCoroutine<Unit> { continuation ->
            val encoder = DefaultEncoderFactory.Builder(context)
                .setRequestedAudioEncoderSettings(AudioEncoderSettings.Builder().setBitrate(64_000).build()).build()
            val transformer = Transformer.Builder(context).setAudioMimeType(MimeTypes.AUDIO_AAC)
                .setEncoderFactory(encoder).addListener(object : Transformer.Listener {
                    override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                        if (continuation.isActive) continuation.resume(Unit)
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
