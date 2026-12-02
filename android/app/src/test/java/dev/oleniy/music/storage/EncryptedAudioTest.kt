package dev.oleniy.music.storage

import org.junit.Assert.*
import org.junit.Test
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.file.Files
import javax.crypto.KeyGenerator

class EncryptedAudioTest {
    private val key = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
    private fun run(block: (File, File) -> Unit) {
        val directory = Files.createTempDirectory("encrypted-audio-test").toFile()
        try { block(File(directory, "source"), File(directory, "audio.opv")) }
        finally { directory.deleteRecursively() }
    }
    @Test fun roundTripAndRandomAccessAcrossBlockBoundaries() = run { source, output ->
        val bytes = ByteArray(EncryptedAudio.BLOCK_SIZE * 5 + 777).also(java.security.SecureRandom()::nextBytes)
        source.writeBytes(bytes); EncryptedAudio.write(source, output, key)
        assertFalse(output.readBytes().contentEquals(bytes))
        EncryptedAudio.Reader(output, key).use { reader ->
            assertEquals(bytes.size.toLong(), reader.length)
            for (position in listOf(0, 1, 32760, 32768, 65535, bytes.size-30, 9)) {
                reader.seek(position.toLong())
                val expected = bytes.copyOfRange(position, minOf(position+40, bytes.size))
                val result = ByteArray(expected.size)
                var count = 0
                while (count < result.size) count += reader.read(result, count, result.size-count)
                assertArrayEquals(expected, result)
            }
            reader.seek(bytes.size.toLong())
            assertEquals(-1, reader.read(ByteArray(10), 0, 10))
            assertEquals(0, reader.read(ByteArray(0), 0, 0))
        }
        assertTrue(output.length() < source.length() * 1.002 + 100)
    }
    @Test fun changingCiphertextOrAuthenticatedHeaderIsDetected() = run { source, output ->
        source.writeBytes(ByteArray(70000) { it.toByte() })
        for (offset in listOf(24L, EncryptedAudio.HEADER_SIZE + 15L)) {
            EncryptedAudio.write(source, output, key)
            RandomAccessFile(output, "rw").use { file -> file.seek(offset); val value = file.read(); file.seek(offset); file.write(value xor 1) }
            assertTrue(runCatching { EncryptedAudio.Reader(output, key).use { it.read(ByteArray(1), 0, 1) } }
                .exceptionOrNull() is IOException)
        }
    }
    @Test fun blockReorderingWrongKeyAndTruncationAreRejected() = run { source, output ->
        source.writeBytes(ByteArray(EncryptedAudio.BLOCK_SIZE * 3) { (it / 32768).toByte() })
        EncryptedAudio.write(source, output, key)
        val wrong = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
        assertTrue(runCatching { EncryptedAudio.Reader(output, wrong).use { it.read(ByteArray(1), 0, 1) } }.isFailure)
        val size = EncryptedAudio.BLOCK_SIZE + 28
        RandomAccessFile(output, "rw").use { file ->
            file.seek(EncryptedAudio.HEADER_SIZE.toLong()); val first = ByteArray(size).also(file::readFully)
            val second = ByteArray(size).also(file::readFully)
            file.seek(EncryptedAudio.HEADER_SIZE.toLong()); file.write(second); file.write(first)
        }
        assertTrue(runCatching { EncryptedAudio.Reader(output, key).use { it.read(ByteArray(1), 0, 1) } }.isFailure)
        EncryptedAudio.write(source, output, key)
        RandomAccessFile(output, "rw").use { it.setLength(it.length()-1) }
        assertTrue(runCatching { EncryptedAudio.Reader(output, key) }.isFailure)
    }
    @Test fun encryptionHasFreshNoncesAndCancellationLeavesNoContainer() = run { source, output ->
        source.writeBytes(ByteArray(100000) { 5 })
        EncryptedAudio.write(source, output, key); val first = output.readBytes()
        EncryptedAudio.write(source, output, key); assertFalse(first.contentEquals(output.readBytes()))
        assertTrue(runCatching { EncryptedAudio.write(source, output, key) { throw java.io.InterruptedIOException() } }.isFailure)
        assertFalse(output.exists())
        assertEquals(100000, source.length().toInt())
    }
    @Test fun onlyOnePlaintextBlockIsRetainedAndWipedOnSeekAndClose() = run { source, output ->
        source.writeBytes(ByteArray(100000) { 42 }); EncryptedAudio.write(source, output, key)
        val reader = EncryptedAudio.Reader(output, key)
        reader.read(ByteArray(1), 0, 1)
        val field = reader.javaClass.getDeclaredField("plaintext").apply { isAccessible = true }
        val old = field.get(reader) as ByteArray
        assertEquals(EncryptedAudio.BLOCK_SIZE, old.size)
        reader.seek(70000)
        assertTrue(old.all { it == 0.toByte() })
        reader.read(ByteArray(1), 0, 1)
        val last = field.get(reader) as ByteArray
        reader.close()
        assertTrue(last.all { it == 0.toByte() })
        assertEquals(0, (field.get(reader) as ByteArray).size)
    }
}
