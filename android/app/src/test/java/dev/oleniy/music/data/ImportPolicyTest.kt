package dev.oleniy.music.data

import org.junit.Assert.*
import org.junit.Test

class ImportPolicyTest {
    @Test fun nestedMp3AndCyrillicNamesAccepted() {
        assertTrue(ImportPolicy.isMp3("Папка/Песня.MP3"))
        assertFalse(ImportPolicy.isMp3("report.json"))
        assertFalse(ImportPolicy.isMp3("file.mp3.exe"))
    }
    @Test fun archivePathsBecomeOpaqueStableIds() {
        val id = ImportPolicy.safeId("job", 1, "../../escape.mp3")
        assertEquals(id, ImportPolicy.safeId("job", 1, "../../escape.mp3"))
        assertFalse(id.contains('/'))
        assertNotEquals(id, ImportPolicy.safeId("other-job", 1, "../../escape.mp3"))
    }
    @Test fun mp3Over256MiBAllowedWhenDiskHasRoom() {
        ImportPolicy.validateEntry(600L * 1024 * 1024, 590L * 1024 * 1024, 2L * 1024 * 1024 * 1024)
    }
    @Test(expected = IllegalArgumentException::class) fun diskFullRejected() {
        ImportPolicy.validateEntry(100L, 100L, ImportPolicy.RESERVE)
    }
    @Test(expected = IllegalArgumentException::class) fun zipBombRejected() {
        ImportPolicy.validateEntry(100L * 1024 * 1024, 10L, 2L * 1024 * 1024 * 1024)
    }
    @Test fun credentialsCannotBeSentToDifferentOrigins() {
        assertTrue(ServerAddress.sameOrigin("https://music.example/api/stream/123", "https://music.example"))
        assertFalse(ServerAddress.sameOrigin("https://music.example.evil.test", "https://music.example"))
        assertFalse(ServerAddress.sameOrigin("http://music.example", "https://music.example"))
        assertFalse(ServerAddress.sameOrigin("https://music.example:444", "https://music.example"))
    }
    @Test fun localServerHttpAcceptedAndPublicHttpRejected() {
        assertEquals("http://192.168.1.10:8080", ServerAddress.normalize("http://192.168.1.10:8080/"))
        assertEquals("https://music.example", ServerAddress.normalize("https://music.example"))
        assertTrue(runCatching { ServerAddress.normalize("http://example.com") }.isFailure)
        assertTrue(runCatching { ServerAddress.normalize("https://user:pass@example.com") }.isFailure)
    }
}
