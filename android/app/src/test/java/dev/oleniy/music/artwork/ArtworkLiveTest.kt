package dev.oleniy.music.artwork

import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.TimeUnit

class ArtworkLiveTest {
    private fun dimensions(file: File): Pair<Int, Int> {
        // java.desktop is available in the JVM test runner, not Android's compile bootclasspath.
        // Decode the real downloaded image, rather than trusting URL/Content-Type.
        val image = Class.forName("javax.imageio.ImageIO").getMethod("read", File::class.java)
            .invoke(null, file) ?: return -1 to -1
        val type = Class.forName("java.awt.image.RenderedImage")
        return (type.getMethod("getWidth").invoke(image) as Int) to
            (type.getMethod("getHeight").invoke(image) as Int)
    }

    @Test fun kdrrOriginalArtworkLoadsAndCachesWithRealImageDimensions() = runBlocking {
        assumeTrue(System.getenv("OLENIY_LIVE_ITUNES") == "1")
        val directory = Files.createTempDirectory("itunes-live").toFile()
        try {
            val urls = mutableListOf<String>()
            val http = OkHttpClient.Builder().connectTimeout(8, TimeUnit.SECONDS)
                .readTimeout(15, TimeUnit.SECONDS).callTimeout(25, TimeUnit.SECONDS)
                .followRedirects(false).addInterceptor { chain ->
                urls += chain.request().url.toString()
                try {
                    chain.proceed(chain.request()).also {
                        println("Live iTunes HTTP ${it.code}: ${chain.request().url}")
                    }
                } catch (error: java.io.IOException) {
                    println("Live iTunes network error: ${error.javaClass.simpleName}: ${error.message}")
                    throw error
                }
            }.build()
            val query = ArtworkQuery("KDRR", "Ничего святого", "Всемынемного")
            val repository = ArtworkRepository(directory, http, ::dimensions, 0)
            val path = repository.find(query)
            assertNotNull("Actual iTunes artwork must load", path)
            val size = dimensions(File(path!!))
            assertTrue(size.first > 0 && size.second > 0)
            val count = urls.size
            assertEquals(path, repository.find(query))
            assertEquals(path, ArtworkRepository(directory, http, ::dimensions, 0).find(query))
            assertEquals(count, urls.size)
            println("Live iTunes KDRR original: ${size.first}x${size.second}, bytes=${File(path).length()}, requests=$count, disk cache verified")
        } finally { directory.deleteRecursively() }
    }
}
