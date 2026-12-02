package dev.oleniy.music.data

import dev.oleniy.music.storage.EncryptedAudio
import kotlinx.coroutines.runBlocking
import okhttp3.Request
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.nio.file.Files
import java.security.MessageDigest
import javax.crypto.KeyGenerator

class KdrrLiveTest {
    @Test fun kdrrNothingSacredFullDownloadAndEncryptedRandomAccess() = runBlocking {
        assumeTrue(System.getenv("OLENIY_LIVE_KDRR") == "1")
        val provider = HitmoxCatalog()
        val results = provider.page("KDRR Ничего святого", "", 0)
        val track = results.tracks.first { it.artist.contains("KDRR", true) && it.title.contains("Ничего святого", true) }
        val directory = Files.createTempDirectory("kdrr-regression").toFile()
        try {
            val source = java.io.File(directory, "track.mp3")
            val destination = java.io.File(directory, "track.opv")
            val url = provider.resolve(track.remoteId, downloading = true)
            assertTrue(url.contains("deliciouspeaches.com") || url.contains("deliciousoranges.com"))
            provider.http.newCall(Request.Builder().url(url).header("User-Agent", HitmoxCatalog.USER_AGENT)
                .header("Referer", track.permalink).header("Accept", "*/*").build()).execute().use { response ->
                assertTrue(response.isSuccessful)
                source.outputStream().use { out -> response.body.byteStream().use { it.copyTo(out) } }
                assertTrue(source.length() > 100000)
            }
            val key = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
            EncryptedAudio.write(source, destination, key)
            val digest = MessageDigest.getInstance("SHA-256")
            EncryptedAudio.Reader(destination, key).use { reader ->
                val buffer = ByteArray(16384)
                while (true) { val count = reader.read(buffer, 0, buffer.size); if (count < 0) break; digest.update(buffer, 0, count) }
                reader.seek(50000)
                val sample = ByteArray(33)
                assertEquals(33, reader.read(sample, 0, 33))
                java.io.RandomAccessFile(source, "r").use { file ->
                    file.seek(50000); val expected = ByteArray(33).also(file::readFully); assertArrayEquals(expected, sample)
                }
            }
            assertArrayEquals(MessageDigest.getInstance("SHA-256").digest(source.readBytes()), digest.digest())
            println("KDRR full download OK: id=${track.remoteId}, bytes=${source.length()}, encrypted=${destination.length()}, SHA256 roundtrip and seek passed")
        } finally { directory.deleteRecursively() }
    }
}
