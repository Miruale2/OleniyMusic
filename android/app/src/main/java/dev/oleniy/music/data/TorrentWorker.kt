package dev.oleniy.music.data

import android.content.Context
import androidx.room.withTransaction
import androidx.work.*
import dev.oleniy.music.MusicApplication
import dev.oleniy.music.torrent.TorrentDownload
import kotlinx.coroutines.*
import java.io.File
import java.io.RandomAccessFile

class TorrentWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context,params) {
    override suspend fun getForegroundInfo() = applicationContext.importForeground(123,"P2P-загрузка музыки")
    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        val hash=inputData.getString("hash").orEmpty()
        if (!hash.matches(Regex("[0-9a-f]{40}"))) return@withContext Result.failure()
        val folder=File(applicationContext.filesDir,"torrent-tmp/$id")
        var imported=0
        try {
            setForeground(getForegroundInfo())
            folder.mkdirs()
            val graph=(applicationContext as MusicApplication).graph
            val quality = graph.preferences.current().quality
            val (manifest,data)=withTimeout(6*60*60*1000L) {
                TorrentDownload().download(hash,folder,applicationContext.allocatableBytes(folder)) {
                    setProgress(workDataOf("message" to it))
                }
            }
            val playlist="torrent:$hash"
            graph.repository.dao.playlist(Playlist(playlist,manifest.name.take(200)))
            RandomAccessFile(data,"r").use { source ->
                manifest.files.filter { it.audio && it.length>0 }.forEachIndexed { index,audio ->
                    ensureActive()
                    val trackId="torrent:$hash:$index"
                    val existing=graph.repository.dao.track(trackId)
                    if (existing?.localPath?.let { File(it).isFile }==true) {
                        graph.repository.dao.items(listOf(PlaylistItem(playlist,trackId,index)))
                        return@forEachIndexed
                    }
                    val partial=File(folder,"audio.partial")
                    try {
                        source.seek(audio.offset)
                        partial.outputStream().use { output ->
                            val buffer=ByteArray(65536); var left=audio.length
                            while (left>0) {
                                ensureActive()
                                val count=source.read(buffer,0,minOf(left,buffer.size.toLong()).toInt())
                                require(count>0)
                                output.write(buffer,0,count); left-=count
                            }
                        }
                        val (title,artist,duration)=readMetadata(partial,audio.path.substringAfterLast('/'))
                        val packed=graph.offline.store(partial, quality, consumeSource = true) { setProgress(workDataOf("message" to "$it · ${index+1}")) }
                        try {
                            graph.database.withTransaction {
                                graph.repository.dao.tracks(listOf(Track(trackId,title,artist,durationMs=duration,
                                    localPath=packed.path,liked=existing?.liked ?: false,
                                    sourceBytes=packed.sourceBytes,storedBytes=packed.storedBytes,storageCodec=packed.codec)))
                                graph.repository.dao.items(listOf(PlaylistItem(playlist,trackId,index)))
                            }
                        } catch (error: Throwable) { File(packed.path).delete(); throw error }
                        imported++
                    } finally { partial.delete() }
                }
            }
            Result.success(workDataOf("message" to "P2P: добавлено $imported треков. Раздача остановлена"))
        } catch (_: TimeoutCancellationException) {
            Result.failure(workDataOf("message" to "P2P: истекло время ожидания пиров или загрузки. Добавлено: $imported"))
        } catch (cancelled: CancellationException) { throw cancelled }
        catch (error: Exception) { Result.failure(workDataOf("message" to "${error.message ?: "Ошибка P2P"}. Добавлено: $imported")) }
        finally { folder.deleteRecursively() }
    }
}
