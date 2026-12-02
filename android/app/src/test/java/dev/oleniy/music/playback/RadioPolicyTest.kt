package dev.oleniy.music.playback

import dev.oleniy.music.data.Track
import org.junit.Assert.*
import org.junit.Test

class RadioPolicyTest {
    private fun song(id: String, genre: String = "6") = Track(id, id, "Artist", genre = genre)

    @Test fun metadataGenreMappingNeverDefaultsUnknownToPopular() {
        assertEquals("6", RadioPolicy.genre("Rock"))
        assertEquals("7", RadioPolicy.genre("Alternative"))
        assertEquals("3", RadioPolicy.genre("Hip-Hop/Rap"))
        assertEquals("75", RadioPolicy.genre("75"))
        assertNull(RadioPolicy.genre(""))
        assertNull(RadioPolicy.genre("Unknown obscure microgenre"))
    }
    @Test fun recommendationsStartFromSelectedSongNotUnrelatedSearchResults() {
        val first = song("first", "2"); val seed = song("seed")
        assertEquals(listOf(seed), RadioPolicy.initialQueue(listOf(first, seed), seed, true))
    }
    @Test fun playlistAndFavoritesKeepTheirOriginalQueue() {
        val tracks = listOf(song("a"), song("b"))
        assertEquals(tracks, RadioPolicy.initialQueue(tracks, tracks.last(), false))
    }
    @Test fun candidatesStayInGenreAndExcludePlayedDuplicatesAndUnreadyTracks() {
        val list = listOf(song("seed"), song("good"), song("good"), song("pop","2"),
            song("not-ready").copy(status = "pending"))
        assertEquals(listOf("good"), RadioPolicy.candidates(list, "6", setOf("seed")).map { it.id })
        assertTrue(RadioPolicy.candidates(listOf(song("pop", "2")), "6", emptySet()).isEmpty())
    }
}
