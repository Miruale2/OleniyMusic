package dev.oleniy.music.stats

import org.junit.Assert.*
import org.junit.Test
import java.time.Instant
import java.time.ZoneId

class ListeningTrackerTest {
    private val track = HeardTrack("track", "Title", "Artist", "device", 180000)
    private val start = Instant.parse("2026-12-02T12:00:00Z").toEpochMilli()
    private fun tracker() = ListeningTracker { ZoneId.of("UTC") }
    @Test fun thirtySecondsOfActualProgressCountsOnePlayNotButtonClicks() {
        val t = tracker()
        for (second in 0..40) t.sample(track, second*1000L, true, second*1000L, start+second*1000L)
        val rows = t.drain()
        assertEquals(40000L, rows.sumOf { it.listenedMs })
        assertEquals(1, rows.sumOf { it.plays })
        assertTrue(t.drain().isEmpty())
    }
    @Test fun pauseBufferSeekAndLargeSchedulingGapsDoNotCountAsListening() {
        val t = tracker()
        t.sample(track, 0, true, 0, start)
        t.sample(track, 1000, false, 1000, start+1000)
        t.sample(track, 1000, false, 21000, start+21000)
        t.sample(track, 90000, true, 22000, start+22000)
        t.discontinuity()
        t.sample(track, 90000, true, 22000, start+22000)
        t.sample(track, 91000, true, 23000, start+23000)
        t.sample(track, 120000, true, 52000, start+52000)
        assertEquals(2000L, t.drain().sumOf { it.listenedMs })
    }
    @Test fun repeatCreatesAnotherPlayAndSnapshotsAreIdempotent() {
        val t = tracker()
        for (second in 0..31) t.sample(track, second*1000L, true, second*1000L, start+second*1000L)
        val first = t.drain().single()
        t.sample(track, 32000, true, 32000, start+32000)
        val updated = t.drain().single()
        assertEquals(first.id, updated.id)
        assertEquals(32000L, updated.listenedMs)
        assertEquals(1, updated.plays)
        t.newPlayback()
        for (second in 0..31) t.sample(track, second*1000L, true, (40+second)*1000L, start+(40+second)*1000L)
        val repeat = t.drain().single()
        assertNotEquals(first.sessionId, repeat.sessionId)
        assertEquals(1, repeat.plays)
    }
    @Test fun shortTrackCountsAtHalfAndLocalDayBoundarySplitsTime() {
        val t = tracker()
        val midnight = Instant.parse("2026-12-03T00:00:00Z").toEpochMilli()
        val short = track.copy(durationMs = 8000)
        for (second in 0..5) t.sample(short, second*1000L, true, second*1000L, midnight-2000+second*1000L)
        val rows = t.drain()
        assertEquals(2, rows.size)
        assertEquals(2000L, rows.first { it.day=="2026-12-02" }.listenedMs)
        assertEquals(3000L, rows.first { it.day=="2026-12-03" }.listenedMs)
        assertEquals(1, rows.sumOf { it.plays })
    }
    @Test fun clearDoesNotResurrectOldCounters() {
        val t = tracker()
        for (second in 0..31) t.sample(track, second*1000L, true, second*1000L, start+second*1000L)
        t.clear()
        t.sample(track, 32000, true, 32000, start+32000)
        t.sample(track, 33000, true, 33000, start+33000)
        val row = t.drain().single()
        assertEquals(1000L, row.listenedMs)
        assertEquals(0, row.plays)
    }
}
