@file:androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
package dev.oleniy.music.storage

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.datasource.*
import java.io.File
import java.io.IOException

object AudioContainers {
    fun playbackUri(path: String): String = if (path.endsWith(".opv"))
        "oleniy-vault://tracks/${File(path).name}" else Uri.fromFile(File(path)).toString()
}

/** Random-access decryption into Media3 buffers only; no decrypted file is created. */
class EncryptedAudioDataSource(
    private val folder: File, private val key: AudioKey,
) : BaseDataSource(false) {
    private var reader: EncryptedAudio.Reader? = null
    private var uri: Uri? = null
    private var remaining = 0L
    private var opened = false

    override fun open(dataSpec: DataSpec): Long {
        transferInitializing(dataSpec)
        val name = dataSpec.uri.lastPathSegment.orEmpty()
        if (dataSpec.uri.scheme != "oleniy-vault" || dataSpec.uri.host != "tracks" ||
            dataSpec.uri.pathSegments.size != 1 || !name.matches(Regex("[0-9a-f-]{36}\\.opv")))
            throw IOException("Неверный адрес офлайн-контейнера")
        val file = File(folder, name)
        if (file.canonicalFile.parentFile != folder.canonicalFile) throw IOException("Неверный путь аудио")
        try {
            val stream = EncryptedAudio.Reader(file, key.existing())
            reader = stream
            stream.seek(dataSpec.position)
            remaining = stream.length - dataSpec.position
            if (dataSpec.length != C.LENGTH_UNSET.toLong()) remaining = minOf(remaining, dataSpec.length)
            uri = dataSpec.uri
            opened = true
            transferStarted(dataSpec)
            return remaining
        } catch (error: Throwable) {
            reader?.close(); reader = null
            throw error
        }
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        if (length == 0) return 0
        if (remaining == 0L) return C.RESULT_END_OF_INPUT
        val n = requireNotNull(reader).read(buffer, offset, minOf(length.toLong(), remaining).toInt())
        if (n > 0) { remaining -= n; bytesTransferred(n) }
        return n
    }
    override fun getUri(): Uri? = uri
    override fun close() {
        try { reader?.close() }
        finally {
            reader = null; uri = null; remaining = 0
            if (opened) { opened = false; transferEnded() }
        }
    }
}

class ContainerDataSourceFactory(
    private val delegate: DataSource.Factory, private val folder: File, private val key: AudioKey,
) : DataSource.Factory {
    override fun createDataSource(): DataSource = object : DataSource {
        private val listeners = mutableListOf<TransferListener>()
        private var active: DataSource? = null
        override fun addTransferListener(listener: TransferListener) { listeners += listener; active?.addTransferListener(listener) }
        override fun open(dataSpec: DataSpec): Long {
            val source = if (dataSpec.uri.scheme == "oleniy-vault") EncryptedAudioDataSource(folder, key)
                else delegate.createDataSource()
            active = source
            listeners.forEach(source::addTransferListener)
            return source.open(dataSpec)
        }
        override fun read(buffer: ByteArray, offset: Int, length: Int): Int = requireNotNull(active).read(buffer, offset, length)
        override fun getUri(): Uri? = active?.uri
        override fun getResponseHeaders(): Map<String, List<String>> = active?.responseHeaders ?: emptyMap()
        override fun close() { try { active?.close() } finally { active = null } }
    }
}
