package dev.oleniy.music.data

import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import okhttp3.Request
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.net.URI

/** Explicit opt-in; normal/offline builds never depend on a live third-party service. */
class OnlineCatalogLiveTest {
    @Test fun realFeedSearchAndAudio() = runBlocking {
        assumeTrue(System.getenv("OLENIY_LIVE_CATALOG") == "1")
        val provider = OnlineCatalog()
        val feed = provider.page("", "", 0)
        assertTrue("The provider must return real tracks", feed.tracks.isNotEmpty())
        val search = provider.page("electronic", "", 0)
        assertTrue("Search must not return a placeholder", search.tracks.isNotEmpty())
        val client = OkHttpClient()
        var success = false
        for (track in feed.tracks.take(3)) {
            try {
                val url = provider.resolve(track.remoteId)
                client.newCall(Request.Builder().url(url).header("Range", "bytes=0-511").build()).execute().use { response ->
                    assertTrue(response.isSuccessful)
                    assertTrue(response.header("Content-Type").orEmpty().startsWith("audio/"))
                    val bytes = response.body.byteStream().use { it.readNBytes(32) }
                    assertTrue(bytes.size > 2)
                    println("Live Audius: feed=${feed.tracks.size}, search=${search.tracks.size}, audio=${response.code}, node=${URI(url).host}")
                    success = true
                }
            } catch (error: Exception) {
                println("Provider node unavailable for ${track.remoteId}: ${error.javaClass.simpleName}")
            }
            if (success) break
        }
        assertTrue("At least one advertised track must return actual audio bytes", success)
    }
}
