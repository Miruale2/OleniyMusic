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
import dev.oleniy.music.MusicApplication
import dev.oleniy.music.R
import kotlinx.coroutines.*
import okhttp3.Request
import java.io.File
import java.io.IOException
import java.util.zip.ZipFile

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

    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        val graph = (applicationContext as MusicApplication).graph
        val dao = graph.repository.dao
        val uri = (inputData.getString("uri") ?: return@withContext Result.failure()).toUri()
        val name = inputData.getString("name") ?: "Моя музыка"
        val zip = inputData.getBoolean("zip", false)
        val playlistId = "import:$id"
        val folder = File(applicationContext.filesDir, "tracks").apply { mkdirs() }
        val archive = File(applicationContext.filesDir, "import-$id.zip")
        val temporary = File(applicationContext.filesDir, "import-$id.partial")
        var imported = 0
        var skipped = 0
        try {
            setForeground(getForegroundInfo())
            dao.playlist(Playlist(playlistId, name))
            if (zip && !archive.exists()) {
                applicationContext.contentResolver.openInputStream(uri).use { source ->
                    requireNotNull(source) { "Нет доступа к архиву. Выберите его заново" }
                    temporary.outputStream().use { output ->
                        val buffer = ByteArray(256*1024)
                        while (true) {
                            ensureActive()
                            val size = source.read(buffer)
                            if (size < 0) break
                            output.write(buffer, 0, size)
                        }
                    }
                }
                check(temporary.renameTo(archive)) { "Не удалось сохранить архив" }
            }
            suspend fun save(index: Int, entryName: String, source: java.io.InputStream) {
                val trackId = ImportPolicy.safeId(id.toString(), index, entryName)
                val existing = dao.track(trackId)
                if (existing != null) {
                    dao.items(listOf(PlaylistItem(playlistId, trackId, index)))
                    imported++
                    return
                }
                val partial = File(folder, "$trackId.partial")
                var stored: StoredAudio? = null
                var saved = false
                try {
                    partial.outputStream().use { output ->
                        val buffer = ByteArray(256*1024)
                        while (true) {
                            ensureActive()
                            val size = source.read(buffer)
                            if (size < 0) break
                            output.write(buffer, 0, size)
                        }
                    }
                    val (title, artist, duration) = readMetadata(partial, entryName.substringAfterLast('/'))
                    val packed = graph.offline.store(partial) { stage ->
                        setProgress(workDataOf("message" to "$stage · ${index + 1}"))
                    }
                    stored = packed
                    graph.database.withTransaction {
                        dao.tracks(listOf(Track(trackId, title, artist, durationMs = duration,
                            localPath = packed.path, kind = "local", sourceBytes = packed.sourceBytes,
                            storedBytes = packed.storedBytes, storageCodec = packed.codec)))
                        dao.items(listOf(PlaylistItem(playlistId, trackId, index)))
                    }
                    saved = true
                    imported++
                } finally { partial.delete(); if (!saved) stored?.let { File(it.path).delete() } }
            }
            if (zip) {
                ZipFile(archive).use { file ->
                    val entries = file.entries().toList().filter { !it.isDirectory && ImportPolicy.isMp3(it.name) }
                    require(entries.isNotEmpty()) { "В ZIP нет MP3-файлов" }
                    require(entries.size <= 50000) { "Слишком много файлов в архиве" }
                    entries.forEachIndexed { index, entry ->
                        ensureActive()
                        try {
                            ImportPolicy.validateEntry(entry.size, entry.compressedSize, applicationContext.allocatableBytes(folder))
                            file.getInputStream(entry).use { save(index, entry.name, it) }
                        } catch (cancelled: CancellationException) { throw cancelled }
                        catch (error: IOException) { throw error }
                        catch (_: Exception) { skipped++ }
                        setProgress(workDataOf("processed" to index+1, "total" to entries.size,
                            "message" to "Добавлено $imported, пропущено $skipped"))
                    }
                }
            } else {
                applicationContext.contentResolver.openInputStream(uri).use {
                    save(0, inputData.getString("filename") ?: name, requireNotNull(it))
                }
            }
            Result.success(workDataOf("message" to "Плейлист «$name»: добавлено $imported, пропущено $skipped"))
        } catch (cancelled: CancellationException) { throw cancelled }
        catch (error: Exception) {
            Result.failure(workDataOf("message" to (error.message ?: "Ошибка импорта") +
                ". Уже добавлено: $imported"))
        } finally {
            archive.delete(); temporary.delete()
            runCatching { applicationContext.contentResolver.releasePersistableUriPermission(uri,
                android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION) }
        }
    }
}

class DownloadWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun getForegroundInfo() = applicationContext.importForeground(121, "Скачивание в приложение")

    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        val graph = (applicationContext as MusicApplication).graph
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
                    val packed = graph.offline.store(partial) { stage ->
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

/** Explicit user-triggered conversion of old .audio files. Originals survive any failed conversion. */
class OptimizeLibraryWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun getForegroundInfo() = applicationContext.importForeground(122, "Оптимизация офлайн-библиотеки")
    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        val graph = (applicationContext as MusicApplication).graph
        val scope = inputData.getString("scope").orEmpty()
        val folder = File(applicationContext.filesDir, "tracks").canonicalFile
        val candidates = graph.repository.dao.localTracks().filter {
            (it.scope == "device" || it.scope == scope) && it.localPath?.endsWith(".opv") != true
        }
        var converted = 0
        var failed = 0
        var saved = 0L
        try {
            setForeground(getForegroundInfo())
            candidates.forEachIndexed { index, track ->
                ensureActive()
                val source = File(track.localPath ?: return@forEachIndexed)
                try {
                    require(source.isFile && source.canonicalFile.parentFile == folder) { "Исходник недоступен" }
                    val packed = graph.offline.store(source) { stage ->
                        setProgress(workDataOf("processed" to index, "total" to candidates.size,
                            "message" to "$stage · ${index + 1}/${candidates.size}"))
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
                setProgress(workDataOf("processed" to index+1, "total" to candidates.size,
                    "message" to "Обработано $converted, ошибок $failed"))
            }
            Result.success(workDataOf("message" to "Защищено $converted треков. Освобождено ${saved/1024/1024} МБ. Ошибок: $failed"))
        } catch (cancelled: CancellationException) { throw cancelled }
        catch (error: Exception) { Result.failure(workDataOf("message" to (error.message ?: "Ошибка оптимизации"))) }
    }
}
