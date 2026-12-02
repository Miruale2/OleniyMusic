package dev.oleniy.music.data

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.nio.file.Files
import java.security.MessageDigest
import java.util.zip.CRC32
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

class StreamingImportTest {
    private fun archive(vararg entries: Pair<String, ByteArray>, stored: Boolean = false): ByteArray = ByteArrayOutputStream().use { out ->
        ZipOutputStream(out).use { zip -> entries.forEach { (name, bytes) ->
            val entry = ZipEntry(name)
            if (stored) {
                entry.method = ZipEntry.STORED; entry.size = bytes.size.toLong(); entry.compressedSize = bytes.size.toLong()
                entry.crc = CRC32().apply { update(bytes) }.value
            }
            zip.putNextEntry(entry); zip.write(bytes); zip.closeEntry()
        } }
        out.toByteArray()
    }
    private fun sha(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it.toInt() and 255) }

    @Test fun nonSeekableZipStreamsOneFileAndReusesContentHashesAcrossNames() = runBlocking {
        val directory = Files.createTempDirectory("zip-stream").toFile()
        val music = ByteArray(170123) { it.toByte() }
        val zip = archive("../../escape.MP3" to music, "artwork.jpg" to byteArrayOf(1,2), "album/second.flac" to music)
        val hashes = mutableListOf<String>()
        try {
            val source = object : ByteArrayInputStream(zip) { override fun markSupported() = false }
            val count = StreamingImport.archive(source, directory, { 1024L*1024*1024 }, { _,_,_ -> }) { index, name, file, hash ->
                assertEquals(index + 1, hashes.size + 1)
                assertEquals(directory.canonicalFile, file.canonicalFile.parentFile)
                assertEquals(1, directory.listFiles()!!.size)
                assertArrayEquals(music, file.readBytes())
                assertEquals(sha(music), hash)
                hashes += hash
            }
            assertEquals(2, count); assertEquals(hashes[0], hashes[1])
            assertTrue(directory.listFiles()!!.isEmpty())
        } finally { directory.deleteRecursively() }
    }

    @Test fun cancellationDeletesStagingAndDoesNotAdvanceToNextEntry() = runBlocking {
        val directory = Files.createTempDirectory("zip-cancel").toFile()
        var calls = 0
        try {
            try {
                StreamingImport.archive(ByteArrayInputStream(archive("one.mp3" to byteArrayOf(1), "two.mp3" to byteArrayOf(2))),
                    directory, { 1024L*1024*1024 }, { _,_,_ -> }) { _,_,_,_ -> calls++; throw CancellationException("cancel") }
                fail("Cancellation must propagate")
            } catch (_: CancellationException) { }
            assertEquals(1, calls); assertTrue(directory.listFiles()!!.isEmpty())
        } finally { directory.deleteRecursively() }
    }

    @Test fun badCrcNeverCommitsContainerAndCleansPlaintext() = runBlocking {
        val directory = Files.createTempDirectory("zip-crc").toFile()
        val payload = "uniquely-identifiable-audio".toByteArray()
        val bytes = archive("one.mp3" to payload, stored = true)
        val offset = bytes.indices.first { it + payload.size <= bytes.size && bytes.copyOfRange(it, it+payload.size).contentEquals(payload) }
        bytes[offset] = (bytes[offset].toInt() xor 1).toByte()
        var saved = false
        try {
            assertTrue(runCatching {
                StreamingImport.archive(ByteArrayInputStream(bytes), directory, { 1024L*1024*1024 }, { _,_,_ -> }) { _,_,_,_ -> saved = true }
            }.isFailure)
            assertFalse(saved); assertTrue(directory.listFiles()!!.isEmpty())
        } finally { directory.deleteRecursively() }
    }

    @Test fun diskBudgetIsCheckedWhileReadingEvenWhenHeaderSizeUnknown() = runBlocking {
        val directory = Files.createTempDirectory("zip-full").toFile()
        try {
            assertTrue(runCatching {
                StreamingImport.archive(ByteArrayInputStream(archive("one.mp3" to ByteArray(70000))), directory,
                    { ImportPolicy.RESERVE }, { _,_,_ -> }) { _,_,_,_ -> fail("must not save") }
            }.isFailure)
            assertTrue(directory.listFiles()!!.isEmpty())
        } finally { directory.deleteRecursively() }
    }

    @Test fun skippedEntriesAreDrainedAndEmptyArchiveFailsClearly() = runBlocking {
        val directory = Files.createTempDirectory("zip-no-audio").toFile()
        try {
            assertTrue(runCatching {
                StreamingImport.archive(ByteArrayInputStream(archive("cover.png" to byteArrayOf(1))), directory,
                    { 1024L*1024*1024 }, { _,_,_ -> }) { _,_,_,_ -> fail() }
            }.exceptionOrNull()?.message?.contains("нет поддерживаемого аудио") == true)
            assertTrue(directory.listFiles()!!.isEmpty())
        } finally { directory.deleteRecursively() }
    }

    @Test fun qualityAndDesignFallbacksKeepOldInstallChoice() {
        assertEquals(AudioQuality.COMPACT, AudioQuality.fromKbps(13))
        assertEquals(AudioQuality.BALANCED, AudioQuality.fromKbps(128))
        assertEquals(AudioQuality.HIGH, AudioQuality.fromKbps(320))
        assertEquals(AudioQuality.ORIGINAL, AudioQuality.fromKbps(0))
        assertEquals(AppDesign.GOOGLE, AppDesign.fromId("unknown"))
        assertEquals(AppDesign.CYBERPUNK, AppDesign.fromId("CYBERPUNK"))
        assertTrue(AudioQuality.COMPACT.matchesStored("AAC 64 кбит/с"))
        assertTrue(AudioQuality.BALANCED.matchesStored("AAC · цель 128 кбит/с · факт 126"))
        assertFalse(AudioQuality.HIGH.matchesStored("AAC · цель 64 кбит/с · факт 63"))
        assertFalse(AudioQuality.ORIGINAL.matchesStored("AAC 64 кбит/с"))
    }

    @Test fun fiveGiBSizeUsesLongBudgetWithout256MiBLimit() {
        ImportPolicy.validateEntry(5L*1024*1024*1024, 4L*1024*1024*1024, 12L*1024*1024*1024)
    }
}
