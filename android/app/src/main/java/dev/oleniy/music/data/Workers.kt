package dev.oleniy.music.data

import android.app.*
import android.content.Context
import android.content.pm.ServiceInfo
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.storage.StorageManager
import androidx.core.app.NotificationCompat
import androidx.core.net.toUri
import androidx.work.*
import androidx.room.withTransaction
import dev.oleniy.music.storage.StoredAudio
import dev.oleniy.music.storage.EncryptedAudio
import dev.oleniy.music.MusicApplication
import dev.oleniy.music.R
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.withLock
import okhttp3.Request
import java.io.File
import java.io.IOException

internal fun Context.importForeground(id: Int, text: String): ForegroundInfo {
    val manager = getSystemService(NotificationManager::class.java)
    manager.createNotificationChannel(NotificationChannel("imports", "Импорт музыки", NotificationManager.IMPORTANCE_LOW))
    val notification = NotificationCompat.Builder(this, "imports").setSmallIcon(R.drawable.ic_music)
        .setContentTitle("Олений Пенис").setContentText(text).setOngoing(true).setOnlyAlertOnce(true).build()
    return if (Build.VERSION.SDK_INT >= 29) ForegroundInfo(id, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
    else ForegroundInfo(id, notification)
}

internal fun readMetadata(file: File, fallback: String): Triple<String, String, Long> {
    val reader = MediaMetadataRetriever()
    try {
        reader.setDataSource(file.absolutePath)
        val title = reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_TITLE)?.takeIf { it.isNotBlank() }
            ?: fallback.substringBeforeLast('.').take(200)
        val artist = reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ARTIST) ?: "Неизвестный исполнитель"
        val duration = reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0
        require(duration > 0) { "Не удалось прочитать аудио" }
        return Triple(title, artist, duration)
    } finally { reader.release() }
}

internal fun Context.allocatableBytes(folder: File): Long {
    val storage = getSystemService(StorageManager::class.java)
    return storage.getAllocatableBytes(storage.getUuidForPath(folder))
}

class LocalImportWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun getForegroundInfo() = applicationContext.importForeground(120, "Импорт в локальную библиотеку")

    override suspend fun doWork(): Result = (applicationContext as MusicApplication).graph.localImports.withLock { import() }

    private suspend fun import(): Result = withContext(Dispatchers.IO) {
        val graph = (applicationContext as MusicApplication).graph
        val quality = graph.preferences.current().quality
        val dao = graph.repository.dao
        val uri = (inputData.getString("uri") ?: return@withContext Result.failure()).toUri()
        val name = inputData.getString("name") ?: "Моя музыка"
        val zip = inputData.getBoolean("zip", false)
        val playlistId = "import:$id"
        val folder = File(applicationContext.filesDir, "tracks").apply { mkdirs() }
        val staging = File(applicationContext.filesDir, "import-staging/$id").apply { mkdirs() }
        var imported = 0
        var reused = 0
        var skipped = 0
        var bytes = 0L
        var sourceBytes = 0L
        try {
            setForeground(getForegroundInfo())
            dao.playlist(Playlist(playlistId, name))
            suspend fun save(index: Int, entryName: String, source: File, hash: String) {
                // Content identity avoids a second container when importing the same ZIP again,
                // even under another filename. Profile/library metadata stays on the existing track.
                val trackId = "local:sha256:$hash"
                val existing = dao.track(trackId)
                if (existing?.localPath?.let { File(it).isFile } == true && quality.matchesStored(existing.storageCodec)) {
                    dao.items(listOf(PlaylistItem(playlistId, trackId, index)))
                    reused++
                    return
                }
                var stored: StoredAudio? = null
                var saved = false
                try {
                    val (title, artist, duration) = readMetadata(source, entryName.substringAfterLast('/'))
                    val packed = graph.offline.store(source, quality, consumeSource = true) { stage ->
                        setProgress(workDataOf("processed" to imported + reused + skipped,
                            "message" to "$stage · ${index + 1}"))
                    }
                    stored = packed
                    graph.database.withTransaction {
                        dao.tracks(listOf(Track(trackId, title, artist, durationMs = duration,
                            localPath = packed.path, kind = "local", liked = existing?.liked ?: false,
                            sourceBytes = packed.sourceBytes, storedBytes = packed.storedBytes, storageCodec = packed.codec)))
                        dao.items(listOf(PlaylistItem(playlistId, trackId, index)))
                    }
                    saved = true
                    existing?.localPath?.takeIf { it != packed.path }?.let { old ->
                        val file = File(old)
                        if (file.canonicalFile.parentFile == folder.canonicalFile) file.delete()
                    }
                    imported++
                    sourceBytes += packed.sourceBytes
                    bytes += packed.storedBytes
                } catch (cancelled: CancellationException) { throw cancelled }
                catch (error: IOException) { throw error }
                catch (_: IllegalArgumentException) { skipped++ }
                finally { if (!saved) stored?.let { File(it.path).delete() } }
            }
            requireNotNull(applicationContext.contentResolver.openInputStream(uri)) {
                "Нет доступа к файлу. Выберите его заново"
            }.use { source ->
                if (zip) {
                    StreamingImport.archive(source, staging, { applicationContext.allocatableBytes(folder) },
                        { audio, _, message -> setProgress(workDataOf("processed" to audio, "message" to message)) }, ::save)
                } else {
                    val partial = File(staging, "audio.partial")
                    val hash = StreamingImport.single(source, partial, { applicationContext.allocatableBytes(folder) })
                    save(0, inputData.getString("filename") ?: name, partial, hash)
                }
            }
            Result.success(workDataOf("message" to "Плейлист «$name»: добавлено $imported, повторно использовано $reused, пропущено $skipped. " +
                "Контейнеры: ${bytes/1024/1024} МБ из ${sourceBytes/1024/1024} МБ. Копия ZIP не сохраняется."))
        } catch (cancelled: CancellationException) { throw cancelled }
        catch (error: Exception) {
            Result.failure(workDataOf("message" to (error.message ?: "Ошибка импорта") + ". Уже добавлено: $imported"))
        } finally {
            staging.deleteRecursively()
            // Remove legacy v0.7 staging artifacts for this same retried WorkRequest.
            File(applicationContext.filesDir, "import-$id.zip").delete()
            File(applicationContext.filesDir, "import-$id.partial").delete()
            runCatching { applicationContext.contentResolver.releasePersistableUriPermission(uri,
                android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION) }
        }
    }
}

class DownloadWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun getForegroundInfo() = applicationContext.importForeground(121, "Скачивание в приложение")

    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        val graph = (applicationContext as MusicApplication).graph
        val quality = graph.preferences.current().quality
        val track = graph.repository.dao.track(inputData.getString("track") ?: "") ?: return@withContext Result.failure()
        val folder = File(applicationContext.filesDir, "tracks").apply { mkdirs() }
        val filename = java.util.UUID.nameUUIDFromBytes(track.id.toByteArray()).toString()
        val partial = File(folder, "$filename.download")
        try {
            setForeground(getForegroundInfo())
            var url = when (track.kind) {
                "audius" -> graph.catalog.resolve(track.remoteId, downloading = true)
                "hitmox" -> graph.hitmox.resolve(track.remoteId, downloading = true)
                else -> track.sourceUri
            }
            var completed = false
            for (redirect in 0..5) {
                ensureActive()
                val uri = java.net.URI(url)
                val session = graph.sessions.current.value
                val owned = track.kind == "server" && track.scope == session.scope &&
                    ServerAddress.sameOrigin(url, session.base)
                require(uri.scheme == "https" || owned && uri.scheme == "http") { "Источник должен использовать HTTPS" }
                val request = Request.Builder().url(url).header("User-Agent",
                    if (track.kind == "hitmox") HitmoxCatalog.USER_AGENT else "OleniyMusic/0.4")
                if (track.kind == "hitmox") request.header("Referer", "${HitmoxCatalog.ORIGIN}/song/${track.remoteId}")
                    .header("Accept", "*/*").header("Accept-Language", "ru-RU,ru;q=0.9")
                if (owned) request.header("Authorization", "Bearer " + session.token)
                (if (track.kind == "hitmox") graph.hitmox.http else graph.api.http)
                    .newCall(request.build()).execute().use { response ->
                    if (response.code in listOf(301, 302, 303, 307, 308)) {
                        url = requireNotNull(response.header("Location")) { "Нет адреса перенаправления" }
                            .let { java.net.URI(url).resolve(it).toString() }
                        return@use
                    }
                    require(response.isSuccessful) { "Источник вернул HTTP ${response.code}" }
                    val length = response.body.contentLength()
                    if (length > 0) require(length < applicationContext.allocatableBytes(folder) - ImportPolicy.RESERVE) { "Недостаточно места" }
                    var copied = 0L
                    response.body.byteStream().use { input ->
                        partial.outputStream().use { output ->
                            val buffer = ByteArray(256*1024)
                            while (true) {
                                ensureActive()
                                val size = input.read(buffer)
                                if (size < 0) break
                                output.write(buffer, 0, size); copied += size
                                if (copied % (2*1024*1024) < size) setProgress(workDataOf("message" to "Скачано ${copied/1024/1024} МБ"))
                            }
                        }
                    }
                    val metadata = readMetadata(partial, track.title)
                    val packed = graph.offline.store(partial, quality, consumeSource = true) { stage ->
                        setProgress(workDataOf("message" to stage))
                    }
                    val current = graph.repository.dao.track(track.id) ?: track
                    try {
                        graph.repository.dao.tracks(listOf(current.copy(localPath = packed.path,
                            durationMs = metadata.third, sourceBytes = packed.sourceBytes,
                            storedBytes = packed.storedBytes, storageCodec = packed.codec)))
                    } catch (error: Throwable) { File(packed.path).delete(); throw error }
                    current.localPath?.let { old ->
                        val oldFile = File(old)
                        if (old != packed.path && oldFile.canonicalFile.parentFile == folder.canonicalFile) oldFile.delete()
                    }
                    completed = true
                }
                if (completed) break
            }
            require(completed) { "Слишком много перенаправлений" }
            Result.success(workDataOf("message" to "Трек сохранён в зашифрованный офлайн-контейнер"))
        } catch (cancelled: CancellationException) { throw cancelled }
        catch (error: Exception) { Result.failure(workDataOf("message" to (error.message ?: "Ошибка скачивания"))) }
        finally { partial.delete() }
    }
}

/** Explicit user-triggered conversion; originals survive any failed conversion/DB update. */
class OptimizeLibraryWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun getForegroundInfo() = applicationContext.importForeground(122, "Оптимизация офлайн-библиотеки")
    override suspend fun doWork(): Result = (applicationContext as MusicApplication).graph.localImports.withLock { optimize() }
    private suspend fun optimize(): Result = withContext(Dispatchers.IO) {
        val graph = (applicationContext as MusicApplication).graph
        val quality = graph.preferences.current().quality
        val scope = inputData.getString("scope").orEmpty()
        val folder = File(applicationContext.filesDir, "tracks").canonicalFile
        val candidates = graph.repository.dao.localTracks().filter {
            (it.scope == "device" || it.scope == scope)
        }
        var converted = 0
        var failed = 0
        var saved = 0L
        try {
            setForeground(getForegroundInfo())
            candidates.forEachIndexed { index, track ->
                ensureActive()
                val source = File(track.localPath ?: return@forEachIndexed)
                val decoded = File(folder, "${id}-$index.partial")
                try {
                    require(source.isFile && source.canonicalFile.parentFile == folder) { "Исходник недоступен" }
                    if (quality == AudioQuality.ORIGINAL && source.extension == "opv") return@forEachIndexed
                    if (source.extension == "opv" && quality.matchesStored(track.storageCodec)) return@forEachIndexed
                    val input = if (source.extension == "opv") {
                        EncryptedAudio.Reader(source, graph.offline.key.existing()).use { reader ->
                            require(reader.length < applicationContext.allocatableBytes(folder) - ImportPolicy.RESERVE) { "Недостаточно места" }
                            decoded.outputStream().use { out ->
                                val buffer = ByteArray(64*1024)
                                try {
                                    while (true) {
                                        ensureActive()
                                        val count = reader.read(buffer,0,buffer.size)
                                        if (count < 0) break
                                        out.write(buffer,0,count)
                                    }
                                } finally { buffer.fill(0) }
                            }
                        }
                        decoded
                    } else source
                    val packed = graph.offline.store(input, quality, consumeSource = input == decoded) { stage ->
                        setProgress(workDataOf("processed" to index, "total" to candidates.size,
                            "message" to "$stage · ${index + 1}/${candidates.size}"))
                    }
                    if (source.extension == "opv" && packed.storedBytes >= source.length()) {
                        File(packed.path).delete()
                        return@forEachIndexed
                    }
                    try {
                        graph.repository.dao.offlineFile(track.id, packed.path,
                            track.sourceBytes.takeIf { it > 0 } ?: packed.sourceBytes, packed.storedBytes, packed.codec)
                    } catch (error: Throwable) { File(packed.path).delete(); throw error }
                    saved += (source.length() - packed.storedBytes).coerceAtLeast(0)
                    source.delete()
                    converted++
                } catch (cancelled: CancellationException) { throw cancelled }
                catch (_: Exception) { failed++ }
                finally { decoded.delete() }
                setProgress(workDataOf("processed" to index+1, "total" to candidates.size,
                    "message" to "Обработано $converted, ошибок $failed"))
            }
            Result.success(workDataOf("message" to "Защищено $converted треков. Освобождено ${saved/1024/1024} МБ. Ошибок: $failed"))
        } catch (cancelled: CancellationException) { throw cancelled }
        catch (error: Exception) { Result.failure(workDataOf("message" to (error.message ?: "Ошибка оптимизации"))) }
    }
}
