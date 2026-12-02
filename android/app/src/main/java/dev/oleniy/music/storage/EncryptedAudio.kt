package dev.oleniy.music.storage

import java.io.Closeable
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Seekable authenticated audio container. Each 32 KiB block has a fresh random
 * 96-bit nonce and a 128-bit GCM tag. Header, block index and order are authenticated.
 * Only one decrypted block is retained by Reader, and it is wiped on replacement/close.
 */
object EncryptedAudio {
    const val BLOCK_SIZE = 32 * 1024
    const val HEADER_SIZE = 40
    private const val OVERHEAD = 12 + 16
    private val MAGIC = "OPVAULT1".toByteArray(Charsets.US_ASCII)

    fun write(input: File, output: File, key: SecretKey, checkCancelled: () -> Unit = {}) {
        val length = input.length()
        require(length > 0 && input.canonicalFile != output.canonicalFile) { "Invalid audio input" }
        val header = ByteBuffer.allocate(HEADER_SIZE).put(MAGIC).putInt(1).putInt(BLOCK_SIZE)
            .putLong(length).put(ByteArray(16).also(SecureRandom()::nextBytes)).array()
        try {
            FileOutputStream(output).use { sink ->
                sink.write(header)
                input.inputStream().use { source ->
                    val buffer = ByteArray(BLOCK_SIZE)
                    try {
                        var index = 0L
                        var remaining = length
                        while (remaining > 0) {
                            checkCancelled()
                            val count = minOf(BLOCK_SIZE.toLong(), remaining).toInt()
                            var read = 0
                            while (read < count) {
                                val n = source.read(buffer, read, count - read)
                                if (n < 0) throw IOException("Audio changed while encrypting")
                                read += n
                            }
                            // Android Keystore generates the IV; never reuse or supply a deterministic IV.
                            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                            cipher.init(Cipher.ENCRYPT_MODE, key)
                            check(cipher.iv.size == 12)
                            cipher.updateAAD(header)
                            cipher.updateAAD(ByteBuffer.allocate(8).putLong(index).array())
                            sink.write(cipher.iv)
                            sink.write(cipher.doFinal(buffer, 0, count))
                            buffer.fill(0)
                            remaining -= count
                            index++
                        }
                        if (source.read() != -1) throw IOException("Audio changed while encrypting")
                    } finally { buffer.fill(0) }
                }
                sink.fd.sync()
            }
        } catch (error: Throwable) {
            output.delete()
            throw error
        }
    }

    class Reader(file: File, private val key: SecretKey) : Closeable {
        private val input = RandomAccessFile(file, "r")
        private val header = ByteArray(HEADER_SIZE)
        val length: Long
        private var position = 0L
        private var blockIndex = -1L
        private var plaintext = ByteArray(0)

        init {
            try {
                input.readFully(header)
                val data = ByteBuffer.wrap(header)
                val magic = ByteArray(8).also(data::get)
                if (!magic.contentEquals(MAGIC) || data.int != 1 || data.int != BLOCK_SIZE)
                    throw IOException("Unsupported or corrupted audio container")
                length = data.long
                if (length <= 0 || length > (1L shl 40)) throw IOException("Invalid container length")
                val blocks = (length + BLOCK_SIZE - 1) / BLOCK_SIZE
                if (input.length() != HEADER_SIZE + length + blocks * OVERHEAD)
                    throw IOException("Truncated or extended audio container")
            } catch (error: Throwable) { input.close(); throw error }
        }

        fun seek(offset: Long) {
            if (offset !in 0..length) throw IOException("Invalid seek position")
            position = offset
            if (blockIndex != offset / BLOCK_SIZE) wipe()
        }

        fun read(target: ByteArray, offset: Int, count: Int): Int {
            require(offset >= 0 && count >= 0 && offset <= target.size - count)
            if (count == 0) return 0
            if (position == length) return -1
            val index = position / BLOCK_SIZE
            if (blockIndex != index) {
                wipe()
                val size = minOf(BLOCK_SIZE.toLong(), length - index * BLOCK_SIZE).toInt()
                input.seek(HEADER_SIZE + index * (BLOCK_SIZE + OVERHEAD))
                val nonce = ByteArray(12).also(input::readFully)
                val ciphertext = ByteArray(size + 16).also(input::readFully)
                try {
                    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                    cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, nonce))
                    cipher.updateAAD(header)
                    cipher.updateAAD(ByteBuffer.allocate(8).putLong(index).array())
                    plaintext = cipher.doFinal(ciphertext)
                    blockIndex = index
                } catch (error: Exception) {
                    throw IOException("Audio authentication failed", error)
                } finally { ciphertext.fill(0) }
            }
            val inBlock = (position % BLOCK_SIZE).toInt()
            val n = minOf(count, plaintext.size - inBlock)
            plaintext.copyInto(target, offset, inBlock, inBlock + n)
            position += n
            return n
        }

        private fun wipe() { plaintext.fill(0); plaintext = ByteArray(0); blockIndex = -1 }
        override fun close() { wipe(); input.close() }
    }
}
