package dev.oleniy.music.artwork

import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.runBlocking
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.Collections

class ArtworkRepositoryTest {
    private val query = ArtworkQuery("KDRR", "Ничего святого", "Всемынемного")
    private val original = "https://is1-ssl.mzstatic.com/image/100x100bb.jpg"
    private fun results(title: String = query.title): String = JSONObject().put("results", JSONArray().put(
        JSONObject().put("artistName", query.artist).put("trackName", title).put("collectionName", query.album)
            .put("artworkUrl100", original))).toString()

    private fun client(requests: MutableList<String>, search: String = results(),
                       image: (String) -> Pair<Int, String>): OkHttpClient =
        OkHttpClient.Builder().addInterceptor(Interceptor { chain ->
            val request = chain.request()
            assertNull("No backend credentials sent to Apple", request.header("Authorization"))
            requests.add(request.url.toString())
            val (code, body) = if (request.url.host == "itunes.apple.com") 200 to search else image(request.url.toString())
            Response.Builder().request(request).protocol(okhttp3.Protocol.HTTP_1_1).code(code).message("test")
                .body(body.toResponseBody("application/octet-stream".toMediaType())).build()
        }).build()

    // Fake image bytes encode dimensions; production uses Android BitmapFactory.
    private fun dimensions(file: File): Pair<Int, Int> =
        file.readText().toIntOrNull().let { (it ?: -1) to (it ?: -1) }

    @Test fun highQualityDownloadIsCoalescedCachedAndPersistsAcrossRepositoryRestart() = runBlocking {
        val directory = Files.createTempDirectory("artwork-test").toFile()
        try {
            val requests = Collections.synchronizedList(mutableListOf<String>())
            val http = client(requests) { 200 to "3000" }
            val repository = ArtworkRepository(directory, http, ::dimensions, 0)
            val paths = List(6) { async { repository.find(query) } }.awaitAll()
            assertNotNull(paths.first())
            assertTrue(paths.all { it == paths.first() })
            assertEquals(2, requests.size)
            assertTrue(requests.last().endsWith("3000x3000bb.jpg"))
            assertEquals(paths.first(), ArtworkRepository(directory, http, ::dimensions, 0).find(query))
            assertEquals(2, requests.size)
            repository.find(query.copy(album = "Другой альбом"))
            assertEquals(4, requests.size)
        } finally { directory.deleteRecursively() }
    }

    @Test fun missing3000FallsBackTo1000AndChecksDimensions() = runBlocking {
        checkFallback({ url -> if (url.endsWith("3000x3000bb.jpg")) 404 to "" else 200 to "1000" }, "1000", 3)
    }

    @Test fun http200SmallPlaceholderIsRejectedThenOriginalUsed() = runBlocking {
        checkFallback({ 200 to "100" }, "100", 4)
    }

    @Test fun invalidImageFallsThroughToOriginal() = runBlocking {
        checkFallback({ url -> if (url.endsWith("100x100bb.jpg")) 200 to "100" else 200 to "<html>not an image</html>" }, "100", 4)
    }

    private suspend fun checkFallback(image: (String) -> Pair<Int, String>, expected: String, count: Int) {
        val directory = Files.createTempDirectory("artwork-fallback").toFile()
        try {
            val requests = mutableListOf<String>()
            val repository = ArtworkRepository(directory, client(requests, image = image), ::dimensions, 0)
            val path = repository.find(query)
            assertNotNull(path)
            assertEquals(expected, File(path!!).readText())
            assertEquals(count, requests.size)
            assertTrue(directory.listFiles()!!.none { it.extension == "partial" })
        } finally { directory.deleteRecursively() }
    }

    @Test fun noMatchingSongKeepsProviderCoverAndNegativeCacheSurvivesRestart() = runBlocking {
        val directory = Files.createTempDirectory("artwork-no-match").toFile()
        try {
            val requests = mutableListOf<String>()
            val http = client(requests, results("Ничего святого (Live)")) { error("Must not fetch an unrelated cover") }
            val repository = ArtworkRepository(directory, http, ::dimensions, 0)
            assertNull(repository.find(query)) // UI retains its provider cover for null.
            assertNull(repository.find(query))
            assertNull(ArtworkRepository(directory, http, ::dimensions, 0).find(query))
            assertEquals(1, requests.size)
        } finally { directory.deleteRecursively() }
    }

    @Test fun unavailableArtworkReturnsNullAndDoesNotRetryOnEveryRender() = runBlocking {
        val directory = Files.createTempDirectory("artwork-unavailable").toFile()
        try {
            val requests = mutableListOf<String>()
            val repository = ArtworkRepository(directory, client(requests) { 404 to "" }, ::dimensions, 0)
            assertNull(repository.find(query))
            assertNull(repository.find(query))
            assertEquals(4, requests.size)
        } finally { directory.deleteRecursively() }
    }

    @Test fun removedCachedImageIsDownloadedAgain() = runBlocking {
        val directory = Files.createTempDirectory("artwork-evicted").toFile()
        try {
            val requests = mutableListOf<String>()
            val repository = ArtworkRepository(directory, client(requests) { 200 to "3000" }, ::dimensions, 0)
            File(repository.find(query)!!).delete()
            assertNotNull(repository.find(query))
            // Keep cached search metadata; only the evicted bitmap is fetched again.
            assertEquals(3, requests.size)
        } finally { directory.deleteRecursively() }
    }

    @Test fun searchFailureIsCachedOnDiskWithoutReplacingProviderCover() = runBlocking {
        val directory = Files.createTempDirectory("artwork-search-failed").toFile()
        try {
            var requests = 0
            val http = OkHttpClient.Builder().addInterceptor { chain ->
                requests++
                Response.Builder().request(chain.request()).protocol(okhttp3.Protocol.HTTP_1_1)
                    .code(503).message("unavailable").body("".toResponseBody()).build()
            }.build()
            assertNull(ArtworkRepository(directory, http, ::dimensions, 0).find(query))
            assertNull(ArtworkRepository(directory, http, ::dimensions, 0).find(query))
            assertEquals(1, requests)
        } finally { directory.deleteRecursively() }
    }

    @Test fun invalidRedirectHostIsNotContacted() = runBlocking {
        val directory = Files.createTempDirectory("artwork-redirect").toFile()
        try {
            var requests = 0
            val http = OkHttpClient.Builder().followRedirects(false).addInterceptor { chain ->
                requests++
                assertEquals("itunes.apple.com", chain.request().url.host)
                Response.Builder().request(chain.request()).protocol(okhttp3.Protocol.HTTP_1_1)
                    .code(302).message("redirect").header("Location", "https://evil.example/search")
                    .body("".toResponseBody()).build()
            }.build()
            assertNull(ArtworkRepository(directory, http, ::dimensions, 0).find(query))
            assertEquals(1, requests)
        } finally { directory.deleteRecursively() }
    }

    @Test fun emptyMetadataDoesNotMakeNetworkRequests() = runBlocking {
        val directory = Files.createTempDirectory("artwork-empty").toFile()
        try {
            val repository = ArtworkRepository(directory, client(mutableListOf()) { error("Unexpected network call") }, ::dimensions, 0)
            assertNull(repository.find(ArtworkQuery("", "Title")))
            assertNull(repository.find(ArtworkQuery("Artist", "")))
        } finally { directory.deleteRecursively() }
    }
}
