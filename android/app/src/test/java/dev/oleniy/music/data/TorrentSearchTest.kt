package dev.oleniy.music.data

import org.junit.Assert.*
import org.junit.Test

class TorrentSearchTest {
    @Test fun noResultsSentinelAndNonAudioOrInvalidHashesAreIgnored() {
        assertTrue(TorrentSearch.parse("""[{"id":"0","info_hash":"0000000000000000000000000000000000000000","name":"No results"}]""").isEmpty())
        assertTrue(TorrentSearch.parse("""[{"id":"123","category":"200","info_hash":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","name":"Video"}]""").isEmpty())
        assertTrue(TorrentSearch.parse("""[{"id":"123","category":"101","info_hash":"not-a-hash","name":"Bad"}]""").isEmpty())
    }
    @Test fun musicMetadataAndMagnetAreEncodedWithoutExecutableUrls() {
        val result = TorrentSearch.parse("""[{"id":"123","category":"101","info_hash":"ABCDEFABCDEFABCDEFABCDEFABCDEFABCDEFABCD","name":"Artist & Альбом","seeders":"12","leechers":"3","size":"10000000"}]""").single()
        assertEquals(12, result.seeders)
        assertEquals(10000000L, result.bytes)
        assertTrue(result.magnet.startsWith("magnet:?xt=urn:btih:abcdef"))
        assertTrue(result.magnet.contains("%26"))
        assertFalse(result.magnet.contains("Альбом"))
        assertFalse(result.magnet.contains("http"))
    }
}
