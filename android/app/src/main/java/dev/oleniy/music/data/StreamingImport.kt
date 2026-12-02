package dev.oleniy.music.data

import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.security.MessageDigest
import java.util.UUID
import java.util.zip.ZipException
import java.util.zip.ZipInputStream

/** One staged audio file, no archive copy or path-based extraction. ZIP64 sizes remain Long. */
object StreamingImport {
    fun isAudio(name: String) = name.substringAfterLast('/').substringAfterLast('.', "").lowercase() in
        setOf("mp3", "m4a", "aac", "ogg", "opus", "flac", "wav")

    suspend fun archive(source: InputStream, temporaryDirectory: File, free: () -> Long,
                        progress: suspend (Int, Int, String) -> Unit,
                        save: suspend (Int, String, File, String) -> Unit): Int {
        temporaryDirectory.mkdirs()
        var entries = 0
        var audio = 0
        ZipInputStream(source.buffered(64 * 1024)).use { zip ->
            while (true) {
                currentCoroutineContext().ensureActive()
                val entry = zip.nextEntry ?: break
                require(++entries <= 50000) { "В ZIP больше 50000 записей" }
                val supported = !entry.isDirectory && isAudio(entry.name)
                val file = if (supported) File(temporaryDirectory, "${UUID.randomUUID()}.partial") else null
                try {
                    if (entry.size > 0) ImportPolicy.validateEntry(entry.size, entry.compressedSize,
                        if (supported) free() else Long.MAX_VALUE)
                    val digest = MessageDigest.getInstance("SHA-256")
                    var copied = 0L
                    var checked = 0L
                    val output = file?.outputStream()
                    try {
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            currentCoroutineContext().ensureActive()
                            val count = zip.read(buffer)
                            if (count < 0) break
                            copied += count
                            if (copied - checked >= 1024*1024 || checked == 0L) {
                                require(entry.compressedSize <= 0 || copied <= 32L*1024*1024 ||
                                    copied / entry.compressedSize <= 1000) { "Подозрительная степень сжатия ZIP" }
                                if (supported && free() < ImportPolicy.RESERVE + 3L*count) throw IOException("Недостаточно места")
                                // Large skipped entries still need draining/CRC; keep them bounded too.
                                require(copied <= 20L*1024*1024*1024) { "Слишком большая запись ZIP" }
                                checked = copied
                                if (supported) progress(audio, entries, "Чтение ${entry.name.substringAfterLast('/').take(100)} · ${copied/1024/1024} МБ")
                            }
                            output?.write(buffer, 0, count)
                            if (supported) digest.update(buffer, 0, count)
                        }
                    } finally { output?.close() }
                    // Force CRC/size verification before committing a container to the library.
                    zip.closeEntry()
                    if (entry.size >= 0 && copied != entry.size) throw ZipException("Размер записи ZIP не совпадает")
                    if (supported && file != null) {
                        ImportPolicy.validateEntry(copied, entry.compressedSize, Long.MAX_VALUE)
                        val hash = digest.digest().joinToString("") { "%02x".format(it.toInt() and 255) }
                        save(audio, entry.name, file, hash)
                        audio++
                    }
                } finally { file?.delete() }
            }
        }
        require(audio > 0) { "В ZIP нет поддерживаемого аудио" }
        return audio
    }

    suspend fun single(source: InputStream, destination: File, free: () -> Long): String {
        val digest = MessageDigest.getInstance("SHA-256")
        destination.outputStream().use { output ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                currentCoroutineContext().ensureActive()
                val count = source.read(buffer)
                if (count < 0) break
                if (free() < ImportPolicy.RESERVE + count*3L) throw IOException("Недостаточно места")
                output.write(buffer, 0, count); digest.update(buffer, 0, count)
            }
        }
        require(destination.length() > 0) { "Пустой аудиофайл" }
        return digest.digest().joinToString("") { "%02x".format(it.toInt() and 255) }
    }
}
