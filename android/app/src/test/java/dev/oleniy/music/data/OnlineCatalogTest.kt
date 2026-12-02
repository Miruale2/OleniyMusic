package dev.oleniy.music.data

import kotlinx.coroutines.runBlocking
import okhttp3.*
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.ResponseBody.Companion.toResponseBody
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.nio.file.Files

class OnlineCatalogTest {
    private fun item(id: String = "Xyz123"): JSONObject = JSONObject()
        .put("id", id).put("title", "Тестовый трек").put("duration", 123)
        .put("user", JSONObject().put("name", "Исполнитель"))
        .put("genre", "Rock").put("is_available", true).put("is_streamable", true)
        .put("is_downloadable", false).put("permalink", "/artist/test-song")
        .put("artwork", JSONObject().put("480x480", "https://covers.example/test.jpg"))

    private fun fake(body: () -> JSONObject, observe: (Request) -> Unit = {}): OkHttpClient =
        OkHttpClient.Builder().addInterceptor { chain ->
            observe(chain.request())
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("OK")
                .body(body().toString().toResponseBody("application/json".toMediaType())).build()
        }.build()

    @Test fun publicMetadataHasProviderAttributionAndStableVirtualUri() {
        val track = OnlineCatalog.parseTrack(item())!!
        assertEquals("audius:Xyz123", track.id)
        assertEquals("Исполнитель", track.artist)
        assertEquals(123000L, track.durationMs)
        assertEquals("https://covers.example/test.jpg", track.artwork)
        assertEquals("https://audius.co/artist/test-song", track.permalink)
        assertEquals("Xyz123", OnlineCatalog.sourceId(track.sourceUri))
        assertFalse(track.downloadAllowed)
    }

    @Test fun deletedUnavailableAndGatedTracksAreNotPresentedAsPlayable() {
        for ((field, value) in listOf("is_delete" to true, "is_available" to false,
            "is_streamable" to false, "is_stream_gated" to true)) {
            assertNull(OnlineCatalog.parseTrack(item().put(field, value)))
        }
        assertNull(OnlineCatalog.parseTrack(item().put("access", JSONObject().put("stream", false))))
    }

    @Test fun offlineDownloadRequiresPermissionFromAuthorAndOpenAccess() {
        assertFalse(OnlineCatalog.parseTrack(item())!!.downloadAllowed)
        assertTrue(OnlineCatalog.parseTrack(item().put("is_downloadable", true))!!.downloadAllowed)
        assertFalse(OnlineCatalog.parseTrack(item().put("is_downloadable", true).put("is_download_gated", true))!!.downloadAllowed)
        assertFalse(OnlineCatalog.parseTrack(item().put("is_downloadable", true)
            .put("access", JSONObject().put("download", false)))!!.downloadAllowed)
    }

    @Test fun providerNodesPreserveSignedQueryWithoutReencoding() {
        val track = item().put("stream", JSONObject().put("url", "https://first.example/path/audio?signature=%7B%22x%22%3A1%7D")
            .put("mirrors", JSONArray().put("https://second.example").put("http://insecure.example")
                .put("https://user:password@bad.example")))
        assertEquals(listOf("https://first.example/path/audio?signature=%7B%22x%22%3A1%7D",
            "https://second.example/path/audio?signature=%7B%22x%22%3A1%7D"), OnlineCatalog.mediaCandidates(track, false))
    }

    @Test(expected = java.io.IOException::class)
    fun listeningAccessCannotBeReusedAsDownloadPermission() {
        OnlineCatalog.mediaCandidates(item().put("stream", JSONObject().put("url", "https://cdn.example/audio.mp3")), true)
    }

    @Test fun virtualSourceRejectsDifferentOriginsAndMaliciousIdentifiers() {
        assertNull(OnlineCatalog.sourceId("https://catalog.oleniy.invalid.evil/track/ABC"))
        assertNull(OnlineCatalog.sourceId("https://catalog.oleniy.invalid/track/../../secret"))
        assertNull(OnlineCatalog.sourceId("http://catalog.oleniy.invalid/track/ABC"))
        assertNull(OnlineCatalog.sourceId("https://user@catalog.oleniy.invalid/track/ABC"))
        assertNull(OnlineCatalog.sourceId("https://catalog.oleniy.invalid/track/ABC?token=secret"))
    }

    @Test fun malformedImagesAndLinksAreNotLoaded() {
        val track = OnlineCatalog.parseTrack(item().put("artwork", JSONObject().put("480x480", "file:///etc/passwd"))
            .put("permalink", "//evil.example"))!!
        assertEquals("", track.artwork)
        assertEquals("", track.permalink)
        assertNull(OnlineCatalog.parseTrack(item("../invalid")))
    }

    @Test fun searchAndGenreUseEncodedQueryAndNeverApplicationAuthToken() = runBlocking {
        val http = fake({ JSONObject().put("data", JSONArray().put(item())) }) { request ->
            assertEquals("/v1/tracks/search", request.url.encodedPath)
            assertEquals("Песня & rock", request.url.queryParameter("query"))
            assertEquals("Hip-Hop/Rap", request.url.queryParameter("genre"))
            assertEquals("30", request.url.queryParameter("offset"))
            assertNull(request.header("Authorization"))
        }
        val page = OnlineCatalog(http = http).page("Песня & rock", "Hip-Hop/Rap", 30)
        assertEquals(1, page.tracks.size)
        assertNull(page.nextOffset)
    }

    @Test fun paginationCountsRawProviderRowsEvenIfGatedTracksAreFiltered() = runBlocking {
        val data = JSONArray()
        repeat(OnlineCatalog.PAGE_SIZE) { data.put(item("ID$it").put("is_stream_gated", it == 0)) }
        val page = OnlineCatalog(http = fake({ JSONObject().put("data", data) })).page("", "", 0)
        assertEquals(OnlineCatalog.PAGE_SIZE - 1, page.tracks.size)
        assertEquals(30, page.nextOffset)
    }

    @Test fun defaultFeedCanLoadFromCacheWhenOfflineButDoesNotFakeSearchResults() = runBlocking {
        val directory = Files.createTempDirectory("catalog-test").toFile()
        try {
            val cache = java.io.File(directory, "trending.json")
            val body = JSONObject().put("data", JSONArray().put(item()))
            OnlineCatalog(cache, fake({ body })).page("", "", 0)
            assertTrue(cache.isFile)
            val offline = OkHttpClient.Builder().addInterceptor { throw java.io.IOException("offline") }.build()
            val page = OnlineCatalog(cache, offline).page("", "", 0)
            assertTrue(page.fromCache)
            assertEquals(1, page.tracks.size)
            assertTrue(runCatching { OnlineCatalog(cache, offline).page("different search", "", 0) }.isFailure)
        } finally { directory.deleteRecursively() }
    }

    @Test fun mediaResolverRefreshesTrackMetadataAndRejectsGatedDownload() {
        var count = 0
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            count++
            assertNull(chain.request().header("Authorization"))
            val response = Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("OK")
            if (chain.request().url.host == "api.audius.co") {
                val metadata = item().put("stream", JSONObject().put("url", "https://node.example/song.mp3"))
                response.body(JSONObject().put("data", metadata).toString().toResponseBody("application/json".toMediaType()))
            } else response.header("Content-Type", "audio/mpeg").body(byteArrayOf(0x49, 0x44, 0x33).toResponseBody())
            response.build()
        }.build()
        assertEquals("https://node.example/song.mp3", OnlineCatalog(http = client).resolve("Xyz123"))
        assertEquals(2, count)
        assertTrue(runCatching { OnlineCatalog(http = client).resolve("Xyz123", downloading = true) }.isFailure)
    }

    @Test fun unavailableAudioNodeFallsBackOnlyToAdvertisedMirror() {
        val contacted = mutableListOf<String>()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request()
            contacted += request.url.host
            assertNull(request.header("Authorization"))
            val response = Response.Builder().request(request).protocol(Protocol.HTTP_1_1).message("OK")
            when (request.url.host) {
                "api.audius.co" -> response.code(200).body(
                    JSONObject().put("data", item().put("stream", JSONObject()
                        .put("url", "https://unavailable.example/song.mp3?signature=abc")
                        .put("mirrors", JSONArray().put("https://backup.example"))))
                        .toString().toResponseBody("application/json".toMediaType()))
                "unavailable.example" -> response.code(503).body("offline".toResponseBody())
                "backup.example" -> response.code(206).header("Content-Type", "audio/mpeg")
                    .body(byteArrayOf(0x49, 0x44, 0x33).toResponseBody())
                else -> error("Unexpected host")
            }
            response.build()
        }.build()
        assertEquals("https://backup.example/song.mp3?signature=abc", OnlineCatalog(http = client).resolve("Xyz123"))
        assertEquals(listOf("api.audius.co", "unavailable.example", "backup.example"), contacted)
    }

    @Test fun htmlErrorPageIsNeverReturnedAsAudio() {
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val response = Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("OK")
            if (chain.request().url.host == "api.audius.co")
                response.body(JSONObject().put("data", item().put("stream",
                    JSONObject().put("url", "https://node.example/error.mp3"))).toString()
                    .toResponseBody("application/json".toMediaType()))
            else response.header("Content-Type", "text/html").body("<html>error</html>".toResponseBody())
            response.build()
        }.build()
        assertTrue(runCatching { OnlineCatalog(http = client).resolve("Xyz123") }.isFailure)
    }
}
