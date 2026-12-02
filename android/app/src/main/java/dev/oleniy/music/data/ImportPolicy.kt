package dev.oleniy.music.data

import java.util.UUID

object ImportPolicy {
    const val RESERVE = 16L * 1024 * 1024
    fun isMp3(name: String) = name.substringAfterLast('/').endsWith(".mp3", ignoreCase = true)
    fun safeId(workId: String, index: Int, name: String): String =
        UUID.nameUUIDFromBytes("$workId:$index:$name".toByteArray(Charsets.UTF_8)).toString()
    fun validateEntry(size: Long, compressed: Long, free: Long) {
        require(size > 0) { "Пустой файл" }
        require(size <= free - RESERVE) { "Недостаточно свободного места" }
        require(size <= 32L * 1024 * 1024 || compressed <= 0 || size / compressed <= 1000) {
            "Подозрительная степень сжатия ZIP"
        }
    }
}
