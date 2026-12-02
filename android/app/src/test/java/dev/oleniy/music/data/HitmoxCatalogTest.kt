package dev.oleniy.music.data

import kotlinx.coroutines.runBlocking
import okhttp3.*
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test
import java.io.IOException
import java.nio.file.Files

class HitmoxCatalogTest {
    private fun fixture(name: String): String = requireNotNull(javaClass.getResource("/hitmox/$name.html")).readText()

    @Test fun actualTopMarkupReturnsNativeMetadataAndMp3Links() {
        val page = HitmoxCatalog.parse(fixture("top"), HitmoxCatalog.pageUrl("", "", 0))
        assertEquals(3, page.tracks.size)
        val first = page.tracks[0]
        assertEquals("hitmox:81423717", first.id)
        assertEquals("Ты не бойся ночи", first.title)
        assertEquals("ENZRO", first.artist)
        assertEquals(219000L, first.durationMs)
        assertEquals("hitmox", first.kind)
        assertTrue(first.artwork.startsWith("https://statcore.hitmcdn.com/"))
        assertTrue(first.downloadAllowed)
        assertEquals(48, page.nextOffset)
        assertTrue(page.audio["81423717"]!!.first.contains("/get/cuts/"))
        assertTrue(page.audio["81423717"]!!.second.contains("/get/music/"))
    }

    @Test fun actualDetailUsesPublishedDownloadButtonAndDoesNotConfuseRelatedTracks() {
        val page = HitmoxCatalog.parse(fixture("detail"), "${HitmoxCatalog.ORIGIN}/song/81423717")
        assertEquals(1, page.tracks.size)
        assertTrue(page.tracks[0].downloadAllowed)
        assertEquals("https://ru.hitmox.net/get/music/20260506/ENZRO_-_Ty_ne_bojjsya_nochi_81423717.mp3",
            page.audio["81423717"]!!.second)
    }

    @Test fun actualSearchPaginationUsesStartOffsetAndPreservesQuery() {
        val page = HitmoxCatalog.parse(fixture("search"), HitmoxCatalog.pageUrl("ENZRO", "", 0))
        assertEquals(3, page.tracks.size)
        assertEquals(48, page.nextOffset)
        val url = HitmoxCatalog.pageUrl("ENZRO & музыка", "", 48)
        val parsed = java.net.URI(url)
        assertEquals("/search/start/48", parsed.path)
        assertFalse(parsed.rawQuery.contains(" "))
        assertTrue(parsed.rawQuery.contains("%26"))
    }

    @Test fun paginationDoesNotNavigateToAdvertisementsOrDifferentQueries() {
        val html = fixture("search")
            .replace("/search/start/48?q=ENZRO", "https://evil.example/search/start/48?q=ENZRO")
            .replace("/search/start/96?q=ENZRO", "/search/start/96?q=OTHER")
        val result = HitmoxCatalog.parse(html, HitmoxCatalog.pageUrl("ENZRO", "", 0))
        assertEquals(144, result.nextOffset)
    }

    @Test fun malformedMetadataIsSkippedWithoutExecutingEmbeddedScripts() {
        val html = fixture("top") + """<script>window.location="https://ads.example"</script>
            <div data-musmeta='not JSON'></div>
            <div data-musmeta='{"id":"track-id-123","title":"bad","url":"javascript:alert(1)"}'></div>"""
        assertEquals(3, HitmoxCatalog.parse(html, HitmoxCatalog.pageUrl("", "", 0)).tracks.size)
    }

    @Test fun unsafeHostsAndImpersonatingDomainsCannotBecomeMediaUrls() {
        assertEquals("", HitmoxCatalog.safeMedia("https://ru.hitmox.net.evil.example/song.mp3"))
        assertEquals("", HitmoxCatalog.safeMedia("http://ru.hitmox.net/get/music/test.mp3"))
        assertEquals("", HitmoxCatalog.safeMedia("https://127.0.0.1/secret.mp3"))
        assertEquals("", HitmoxCatalog.safeMedia("https://user@ru.hitmox.net/get/a.mp3"))
        assertEquals("https://cdn13.deliciousoranges.com/s1/get/a.mp3",
            HitmoxCatalog.safeMedia("https://cdn13.deliciousoranges.com/s1/get/a.mp3"))
        assertEquals("", HitmoxCatalog.image("file:///private/photo.jpg"))
        assertEquals("https://s4.deliciouspeaches.com/get/music/KDRR.mp3",
            HitmoxCatalog.safeMedia("https://s4.deliciouspeaches.com/get/music/KDRR.mp3"))
        assertEquals("", HitmoxCatalog.safeMedia("https://s4.deliciouspeaches.com.evil.test/audio.mp3"))
    }

    @Test fun newProviderIdentifiersCannotAliasOldAudiusIdsOrPathTraversal() {
        assertEquals("81423717", HitmoxCatalog.sourceId("https://hitmox.oleniy.invalid/track/81423717"))
        for (value in listOf("https://catalog.oleniy.invalid/track/81423717",
            "https://hitmox.oleniy.invalid/track/../secret", "https://hitmox.oleniy.invalid/track/123?q=1",
            "http://hitmox.oleniy.invalid/track/123")) assertNull(HitmoxCatalog.sourceId(value))
    }

    @Test fun timeParsingAndGenreUrlsMatchTheSite() {
        assertEquals(219000L, HitmoxCatalog.duration("03:39"))
        assertEquals(3723000L, HitmoxCatalog.duration("1:02:03"))
        assertEquals(0L, HitmoxCatalog.duration("99:99"))
        assertEquals(0L, HitmoxCatalog.duration("broken"))
        assertEquals("${HitmoxCatalog.ORIGIN}/genre/6/start/48", HitmoxCatalog.pageUrl("", "6", 48))
    }

    @Test fun resolverFollowsPublishedStreamRedirectWithoutForwardingBackendTokens() {
        val hosts = mutableListOf<String>()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request()
            hosts += request.url.host
            assertNull(request.header("Authorization"))
            assertEquals(HitmoxCatalog.USER_AGENT, request.header("User-Agent"))
            val response = Response.Builder().request(request).protocol(Protocol.HTTP_1_1).message("OK")
            when {
                request.url.encodedPath == "/" -> response.code(200).body("<html>home</html>".toResponseBody())
                request.url.encodedPath.startsWith("/song/") ->
                    response.code(200).body(fixture("detail").toResponseBody("text/html".toMediaType()))
                request.url.host == "ru.hitmox.net" ->
                    response.code(302).header("Location", "https://cdn13.deliciousoranges.com/s1/get/test.mp3").body("".toResponseBody())
                else -> response.code(206).header("Content-Type", "audio/mpeg")
                    .body(byteArrayOf(0x49, 0x44, 0x33).toResponseBody())
            }
            response.build()
        }.build()
        assertEquals("https://cdn13.deliciousoranges.com/s1/get/test.mp3", HitmoxCatalog(http = client).resolve("81423717"))
        assertEquals("cdn13.deliciousoranges.com", hosts.last())
    }

    @Test fun htmlAnd403AreNotPretendedToBeWorkingAudio() {
        for (status in listOf(200, 403)) {
            val client = OkHttpClient.Builder().addInterceptor { chain ->
                val response = Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).message("OK")
                if (chain.request().url.encodedPath.startsWith("/get/"))
                    response.code(status).header("Content-Type", "text/html").body("<html>blocked</html>".toResponseBody())
                else response.code(200).body(fixture("detail").toResponseBody("text/html".toMediaType()))
                response.build()
            }.build()
            assertTrue(runCatching { HitmoxCatalog(http = client).resolve("81423717") }.exceptionOrNull() is IOException)
        }
    }

    @Test fun offlineCacheIsUsedOnlyForDefaultTopAndNeverReplacesSearch() = runBlocking {
        val directory = Files.createTempDirectory("hitmox-cache").toFile()
        try {
            val cache = java.io.File(directory, "top.html").apply { writeText(fixture("top")) }
            val client = OkHttpClient.Builder().addInterceptor { throw IOException("offline") }.build()
            assertTrue(HitmoxCatalog(cache, client).page("", "", 0).fromCache)
            assertTrue(runCatching { HitmoxCatalog(cache, client).page("some query", "", 0) }.isFailure)
        } finally { directory.deleteRecursively() }
    }
}
