package dev.oleniy.music.data

import kotlinx.coroutines.runBlocking
import okhttp3.Request
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.net.URI

class HitmoxLiveTest {
    @Test fun realTopSearchGenrePaginationAndMp3() = runBlocking {
        assumeTrue(System.getenv("OLENIY_LIVE_HITMOX") == "1")
        val baseClient = HitmoxCatalog().http.newBuilder().addNetworkInterceptor { chain ->
            chain.proceed(chain.request()).also { response ->
                println("Hitmox HTTP: ${chain.request().url.host} ${chain.request().url.encodedPath.substringBeforeLast('/')} -> ${response.code}")
            }
        }.build()
        val provider = HitmoxCatalog(http = baseClient)
        val top = provider.page("", "", 0)
        assertTrue(top.tracks.size >= 10)
        assertNotNull(top.nextOffset)
        val next = provider.page("", "", top.nextOffset!!)
        assertTrue(next.tracks.isNotEmpty())
        assertNotEquals(top.tracks.first().id, next.tracks.first().id)
        val search = provider.page("ENZRO", "", 0)
        assertTrue(search.tracks.isNotEmpty())
        assertTrue(search.tracks.any { it.artist.contains("ENZRO", ignoreCase = true) })
        val genre = provider.page("", "6", 0)
        assertTrue(genre.tracks.isNotEmpty())
        val track = top.tracks.first()
        for (downloading in listOf(false, true)) {
            val url = provider.resolve(track.remoteId, downloading)
            provider.http.newCall(Request.Builder().url(url).header("Range", "bytes=0-511")
                .header("User-Agent", HitmoxCatalog.USER_AGENT).header("Referer", track.permalink)
                .header("Accept", "*/*").header("Accept-Language", "ru-RU,ru;q=0.9").build()).execute().use { response ->
                assertTrue(response.isSuccessful)
                assertTrue(response.header("Content-Type").orEmpty().startsWith("audio/"))
                assertTrue(response.body.byteStream().readNBytes(32).isNotEmpty())
                println("Live Hitmox: top=${top.tracks.size}, next=${next.tracks.size}, search=${search.tracks.size}, genre=${genre.tracks.size}, ${if (downloading) "download" else "stream"}=${response.code}, host=${URI(url).host}")
            }
        }
    }
}
