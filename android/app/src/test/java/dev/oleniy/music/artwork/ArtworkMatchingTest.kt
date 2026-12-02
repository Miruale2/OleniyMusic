package dev.oleniy.music.artwork

import okhttp3.HttpUrl.Companion.toHttpUrl
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ArtworkMatchingTest {
    private fun song(artist: String = "KDRR", title: String = "Ничего святого", album: String = "Всемынемного") =
        JSONObject().put("kind", "song").put("artistName", artist).put("trackName", title)
            .put("collectionName", album).put("artworkUrl100", "https://is1-ssl.mzstatic.com/image/100x100bb.jpg")

    @Test fun searchParamsEncodeUnicodeAndReservedCharacters() {
        val query = ArtworkQuery("KDRR & Ю", "Ничего + святого?")
        val url = query.url.toHttpUrl()
        assertEquals("https", url.scheme)
        assertEquals("itunes.apple.com", url.host)
        assertEquals("/search", url.encodedPath)
        assertEquals("KDRR & Ю Ничего + святого?", url.queryParameter("term"))
        assertEquals("song", url.queryParameter("entity"))
        assertEquals("10", url.queryParameter("limit"))
        assertEquals(3, url.querySize)
        assertFalse(query.url.contains("Ничего"))
    }

    @Test fun doesNotChooseFirstResultAndUsesAlbumToResolveReleases() {
        val wanted = song()
        val results = JSONArray().put(song(artist = "Someone else")).put(song(album = "Сборник")).put(wanted)
        assertSame(wanted, ArtworkMatching.select(ArtworkQuery("kdrr", "НИЧЕГО СВЯТОГО", "Всемынемного"), results))
    }

    @Test fun rejectsUnrequestedVersionsEvenWhenOnlyAlbumMentionsThem() {
        for (version in listOf("Remix", "Cover", "Live", "Acoustic", "Karaoke", "Slowed", "Instrumental",
            "Концерт", "Ремикс", "Кавер", "Акустика", "Караоке")) {
            assertNull(version, ArtworkMatching.select(ArtworkQuery("KDRR", "Ничего святого"),
                JSONArray().put(song(title = "Ничего святого ($version)"))))
            assertNull(version, ArtworkMatching.select(ArtworkQuery("KDRR", "Ничего святого"),
                JSONArray().put(song(album = version))))
        }
    }

    @Test fun explicitlyRequestedVersionsAreAllowed() {
        val live = song(title = "Ничего святого (Live)", album = "Живой студень - Single")
        assertSame(live, ArtworkMatching.select(ArtworkQuery("KDRR", "Ничего святого (Live)"), JSONArray().put(live)))
        val remix = song(title = "Ничего святого (Remix)")
        assertSame(remix, ArtworkMatching.select(ArtworkQuery("KDRR", "Ничего святого (Remix)"), JSONArray().put(remix)))
    }

    @Test fun missingUnrelatedAndUnsafeResultsAreNotMatches() {
        val query = ArtworkQuery("KDRR", "Ничего святого")
        for (result in listOf(song(title = "Другая песня"), song(artist = "Cover Band"),
            song().put("kind", "music-video"), song().put("artworkUrl100", "https://evil.example/100x100bb.jpg"),
            JSONObject())) {
            assertNull(ArtworkMatching.select(query, JSONArray().put(result)))
        }
        assertNull(ArtworkMatching.select(query, JSONArray()))
    }

    @Test fun cacheIdentityIncludesAlbumButIgnoresCaseAccentsAndPunctuation() {
        assertEquals(ArtworkQuery("Beyoncé", "  Ёлка! ", "Album").key, ArtworkQuery("BEYONCE", "елка", "album").key)
        assertNotEquals(ArtworkQuery("A", "B", "C").key, ArtworkQuery("A", "B", "D").key)
        assertNotEquals(ArtworkQuery("A B", "C").key, ArtworkQuery("A", "B C").key)
    }

    @Test fun onlyRewritesFinalSizeComponentAndOnlyAppleHttpsImages() {
        val base = "https://is1-ssl.mzstatic.com/image/100x100bb.jpg/"
        assertEquals(listOf(base + "3000x3000bb.jpg", base + "1000x1000bb.jpg", base + "100x100bb.jpg"),
            ArtworkMatching.artworkCandidates(base + "100x100bb.jpg"))
        assertEquals(listOf(base + "original.png"), ArtworkMatching.artworkCandidates(base + "original.png"))
        for (url in listOf("http://is1.mzstatic.com/100x100bb.jpg", "https://mzstatic.com.evil.example/100x100bb.jpg",
            "https://evil.example@is1.mzstatic.com/100x100bb.jpg", "file:///100x100bb.jpg")) {
            assertTrue(ArtworkMatching.artworkCandidates(url).isEmpty())
        }
    }
}
