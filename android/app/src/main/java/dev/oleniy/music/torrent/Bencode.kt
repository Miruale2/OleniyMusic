package dev.oleniy.music.torrent

import java.io.ByteArrayOutputStream

/** Bounded BEP 3 codec. Keeps bytes binary; info hashes must never pass through text. */
object Bencode {
    data class Decoded(val value: Any, val end: Int)
    fun decode(bytes: ByteArray, start: Int = 0): Decoded {
        require(bytes.size <= 8 * 1024 * 1024)
        var position = start
        var nodes = 0
        fun read(depth: Int): Any {
            require(depth <= 32 && ++nodes <= 150000 && position < bytes.size) { "Некорректные torrent-метаданные" }
            return when (bytes[position].toInt().toChar()) {
                'i' -> {
                    val begin = ++position
                    while (position < bytes.size && bytes[position] != 101.toByte()) position++
                    require(position < bytes.size && position - begin in 1..20)
                    val text = bytes.copyOfRange(begin, position++).toString(Charsets.US_ASCII)
                    require(text.matches(Regex("0|-?[1-9][0-9]*")))
                    text.toLong()
                }
                'l' -> {
                    position++
                    val list = mutableListOf<Any>()
                    while (position < bytes.size && bytes[position] != 101.toByte()) list += read(depth + 1)
                    require(position < bytes.size); position++; list
                }
                'd' -> {
                    position++
                    val map = linkedMapOf<String, Any>()
                    while (position < bytes.size && bytes[position] != 101.toByte()) {
                        val key = (read(depth + 1) as ByteArray).toString(Charsets.UTF_8)
                        require(key !in map) { "Повтор ключа torrent" }
                        map[key] = read(depth + 1)
                    }
                    require(position < bytes.size); position++; map
                }
                else -> {
                    val begin = position
                    while (position < bytes.size && bytes[position] in 48.toByte()..57.toByte()) position++
                    require(position < bytes.size && bytes[position] == 58.toByte() && position - begin in 1..8)
                    val length = bytes.copyOfRange(begin, position++).toString(Charsets.US_ASCII).toInt()
                    require(length >= 0 && length <= bytes.size - position)
                    bytes.copyOfRange(position, position + length).also { position += length }
                }
            }
        }
        return Decoded(read(0), position)
    }

    fun encode(value: Any): ByteArray = ByteArrayOutputStream().use { out ->
        fun write(item: Any) {
            when (item) {
                is Number -> out.write("i${item.toLong()}e".toByteArray())
                is String -> write(item.toByteArray(Charsets.UTF_8))
                is ByteArray -> { out.write("${item.size}:".toByteArray()); out.write(item) }
                is List<*> -> { out.write(108); item.forEach { write(requireNotNull(it)) }; out.write(101) }
                is Map<*, *> -> {
                    out.write(100)
                    item.keys.map { it as String }.sorted().forEach { write(it); write(requireNotNull(item[it])) }
                    out.write(101)
                }
                else -> error("Unsupported bencode type")
            }
        }
        write(value); out.toByteArray()
    }
}

@Suppress("UNCHECKED_CAST")
internal fun Any.dictionary(): Map<String, Any> = this as Map<String, Any>
internal fun Map<String, Any>.text(key: String) = (get(key) as? ByteArray)?.toString(Charsets.UTF_8).orEmpty()
internal fun Map<String, Any>.number(key: String) = (get(key) as? Long) ?: error("Missing $key")
