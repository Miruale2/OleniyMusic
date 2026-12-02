package dev.oleniy.music.torrent

import java.security.MessageDigest

data class TorrentFile(val path: String, val offset: Long, val length: Long) {
    val audio: Boolean get() = path.substringAfterLast('.', "").lowercase() in setOf("mp3", "m4a", "aac", "ogg", "opus", "flac", "wav")
}
data class TorrentManifest(val info: ByteArray, val hash: ByteArray, val pieceLength: Int,
                           val pieces: ByteArray, val files: List<TorrentFile>, val name: String) {
    val size: Long get() = files.sumOf { it.length }
    val count: Int get() = pieces.size / 20
    fun length(index: Int): Int = minOf(pieceLength.toLong(), size - index.toLong() * pieceLength).toInt()
    fun verifies(index: Int, bytes: ByteArray): Boolean = index in 0 until count && bytes.size == length(index) &&
        MessageDigest.getInstance("SHA-1").digest(bytes).contentEquals(pieces.copyOfRange(index * 20, index * 20 + 20))

    companion object {
        fun parse(info: ByteArray, expectedHash: ByteArray): TorrentManifest {
            require(MessageDigest.getInstance("SHA-1").digest(info).contentEquals(expectedHash)) { "Info-hash раздачи не совпадает" }
            val decoded = Bencode.decode(info)
            require(decoded.end == info.size)
            val map = decoded.value.dictionary()
            require(map["private"] != 1L) { "Для приватных раздач используй клиент своего трекера" }
            val name = map.text("name.utf-8").ifBlank { map.text("name") }
            require(safePart(name)) { "Небезопасное имя torrent" }
            val length = map.number("piece length")
            require(length in 16384..4*1024*1024) { "Неподдерживаемый размер куска" }
            val pieces = map["pieces"] as? ByteArray ?: error("Поддерживаются только BitTorrent v1/hybrid")
            require(pieces.isNotEmpty() && pieces.size % 20 == 0)
            var offset = 0L
            val files = (map["files"] as? List<*>)?.also { require(it.size in 1..10000) }?.map { raw ->
                val file = requireNotNull(raw).dictionary()
                require(!file.text("attr").contains('l')) { "Символические ссылки запрещены" }
                val path = (file["path.utf-8"] ?: file["path"]) as List<*>
                val parts = path.map { (it as ByteArray).toString(Charsets.UTF_8) }
                require(parts.isNotEmpty() && parts.all(::safePart)) { "Небезопасный путь torrent" }
                val size = file.number("length")
                require(size in 0..MAX_SIZE && offset <= MAX_SIZE-size)
                TorrentFile(parts.joinToString("/"), offset, size).also { offset += size }
            } ?: listOf(TorrentFile(name, 0, map.number("length")))
            val total = files.sumOf { it.length }
            require(total in 1..MAX_SIZE && (total+length-1)/length == pieces.size/20L)
            require(files.map { it.path }.distinct().size == files.size) { "Повтор путей в torrent" }
            require(files.any { it.audio && it.length > 0 }) { "В раздаче нет поддерживаемых аудиофайлов" }
            return TorrentManifest(info, expectedHash, length.toInt(), pieces, files, name)
        }
        private const val MAX_SIZE = 20L * 1024 * 1024 * 1024
        private fun safePart(part: String) = part.isNotBlank() && part != "." && part != ".." &&
            part.length <= 255 && part.none { it == '/' || it == '\\' || it == ':' || it.code < 32 }
    }
}
