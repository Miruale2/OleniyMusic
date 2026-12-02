package dev.oleniy.music.data

import kotlinx.coroutines.runBlocking
import okhttp3.*
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test

class HitmoxArtistsTest {
    private fun fixture(name: String) = requireNotNull(javaClass.getResource("/hitmox/$name.html")).readText()

    @Test fun realSmallArtistSearchIncludesRelativeUrlsAndArtistResults() {
        val parsed = HitmoxCatalog.parse(fixture("small-search"), HitmoxCatalog.pageUrl("ксюшенька.", "", 0))
        assertEquals(7, parsed.tracks.size)
        assertTrue(parsed.tracks.all { HitmoxCatalog.artistMatches(it.artist, "ксюшенька") })
        assertTrue(parsed.artists.any { it.id == "763269" && it.name == "ксюшенька." })
        assertTrue(parsed.audio.values.any { it.first.startsWith("${HitmoxCatalog.ORIGIN}/get/music/") })
    }

    @Test fun actualArtistPageNoLongerDropsMostTracks() {
        val parsed = HitmoxCatalog.parse(fixture("small-artist"), "${HitmoxCatalog.ORIGIN}/artist/763269")
        assertEquals(6, parsed.tracks.size)
        assertEquals("От края к краю", parsed.tracks.first().title)
        assertTrue(parsed.audio.getValue(parsed.tracks.first().remoteId).first.startsWith("${HitmoxCatalog.ORIGIN}/get/music/"))
    }

    @Test fun circusArtistIsNotConfusedWithSongsNamedCircusByOtherArtists() {
        val parsed = HitmoxCatalog.parse(fixture("circus-search"), HitmoxCatalog.pageUrl("Бродячий цирк", "", 0))
        assertTrue(parsed.artists.any { it.name == "Бродячий Цирк" && it.id == "497339" })
        val songs = parsed.tracks.filter { HitmoxCatalog.artistMatches(it.artist, "БРОДЯЧИЙ ЦИРК") }
        assertTrue(songs.isNotEmpty())
        assertTrue(songs.none { it.artist == "Алиса" })
    }

    @Test fun relativeReferencesCannotBypassHttpsHostValidation() {
        val base = "${HitmoxCatalog.ORIGIN}/search?q=test"
        assertEquals("${HitmoxCatalog.ORIGIN}/get/music/test.mp3", HitmoxCatalog.mediaReference("/get/music/test.mp3", base))
        for (value in listOf("", "javascript:alert(1)", "file:///secret", "//evil.example/song.mp3", "http://ru.hitmox.net/song.mp3",
            "https://ru.hitmox.net.evil.example/song.mp3")) assertEquals(value, "", HitmoxCatalog.mediaReference(value, base))
        for (value in listOf("https://evil.example/artist/12","${HitmoxCatalog.ORIGIN}/artist/12?q=1",
            "${HitmoxCatalog.ORIGIN}/artist/12/../secret")) assertNull(HitmoxCatalog.artistId(value))
    }

    @Test fun unicodeSearchAndArtistNamesPreserveEncodingAndIgnoreTrailingPunctuation() {
        assertEquals("ксюшенька. новый трек", HitmoxCatalog.normalizeSearch("  ксюшенька.\u00a0  новый \n трек "))
        assertTrue(HitmoxCatalog.artistMatches("КСЮШЕНЬКА.", "ксюшенька"))
        assertTrue(HitmoxCatalog.artistMatches("YOUNG LARI, ксюшенька.", "ксюшенька."))
        assertFalse(HitmoxCatalog.artistMatches("Алиса", "Бродячий цирк"))
        assertTrue(HitmoxCatalog.pageUrl("A & Б+", "", 0).contains("%26"))
    }

    @Test fun artistLookupFollowsExactArtistNotSidebarAndKeepsPagination() = runBlocking {
        val urls = mutableListOf<String>()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val url = chain.request().url
            urls += url.toString()
            val html = when {
                url.encodedPath.startsWith("/search") -> fixture("small-search") +
                    """<aside><a href="/artist/999">Unrelated top artist</a></aside>"""
                url.encodedPath.startsWith("/artist") -> fixture("small-artist") +
                    """<div class="pagination"><a href="/artist/763269/start/48">2</a></div>"""
                else -> "<html></html>"
            }
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("OK")
                .body(html.toResponseBody()).build()
        }.build()
        val result = HitmoxCatalog(http = client).artistPage("ксюшенька.")
        assertEquals(6, result.tracks.size)
        assertEquals("763269", result.artists.single().id)
        assertEquals(48, result.nextOffset)
        assertTrue(urls.any { it.endsWith("/artist/763269") })
        assertTrue(urls.none { it.contains("/artist/999") })
    }

    @Test fun genreListingsCarryTheirGenreForRadio() {
        val parsed = HitmoxCatalog.parse(fixture("top"), HitmoxCatalog.pageUrl("", "6", 0))
        assertTrue(parsed.tracks.all { it.genre == "6" })
    }

    @Test fun liveSmallArtistAndCircusSearchAndDiscography() = runBlocking {
        assumeTrue(System.getenv("OLENIY_LIVE_ARTISTS") == "1")
        val provider = HitmoxCatalog()
        for (name in listOf("ксюшенька.", "Бродячий цирк")) {
            val search = provider.page(name, "", 0)
            assertTrue("Search lost tracks for $name", search.tracks.size >= 20)
            val artist = search.artists.first { HitmoxCatalog.artistMatches(it.name, name) }
            val page = provider.artistPage(artist.name, artist.id)
            assertTrue("Empty artist page for $name", page.tracks.isNotEmpty())
            assertTrue(page.tracks.any { HitmoxCatalog.artistMatches(it.artist, name) })
            println("Live artist $name: search=${search.tracks.size}, id=${artist.id}, artist tracks=${page.tracks.size}")
        }
    }
}
