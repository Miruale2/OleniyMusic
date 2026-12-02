package dev.oleniy.music.stats

import java.time.Instant
import java.time.ZoneId
import java.util.UUID

data class HeardTrack(val id: String, val title: String, val artist: String, val scope: String, val durationMs: Long)
data class HeardUpdate(
    val id: String, val sessionId: String, val track: HeardTrack, val day: String,
    val startedAt: Long, val listenedMs: Long, val plays: Int, val lastHeardAt: Long,
)

/** Counts audible progress, not UI clicks, loading time, pauses or seek jumps. */
class ListeningTracker(private val zone: () -> ZoneId = ZoneId::systemDefault) {
    private data class Point(val track: HeardTrack, val position: Long, val elapsed: Long, val playing: Boolean)
    private var point: Point? = null
    private var session = UUID.randomUUID().toString()
    private var sessionTrack = ""
    private var total = 0L
    private var counted = false
    private val records = linkedMapOf<String, HeardUpdate>()
    private val dirty = linkedSetOf<String>()

    fun newPlayback() {
        point = null; session = UUID.randomUUID().toString(); sessionTrack = ""; total = 0; counted = false
        // Service drains records before starting another playback.
    }
    fun discontinuity() { point = null }
    fun clear() { records.clear(); dirty.clear(); newPlayback() }

    fun sample(track: HeardTrack?, position: Long, playing: Boolean, elapsed: Long, wall: Long) {
        if (track == null || track.id.isEmpty()) { point = null; return }
        if (sessionTrack != track.id) { newPlayback(); sessionTrack = track.id }
        val previous = point
        point = Point(track, position, elapsed, playing)
        if (previous == null || previous.track.id != track.id || !previous.playing) return
        val realDelta = elapsed - previous.elapsed
        val mediaDelta = position - previous.position
        if (realDelta !in 1..5000 || mediaDelta !in 1..(realDelta + 1500)) return
        val heard = minOf(realDelta, mediaDelta)
        total += heard
        var from = wall - heard
        while (from < wall) {
            val localDay = Instant.ofEpochMilli(from).atZone(zone()).toLocalDate()
            val end = minOf(wall, localDay.plusDays(1).atStartOfDay(zone()).toInstant().toEpochMilli())
            val id = "$session:$localDay"
            val old = records[id]
            records[id] = HeardUpdate(id, session, track, localDay.toString(), old?.startedAt ?: from,
                (old?.listenedMs ?: 0) + end - from, old?.plays ?: 0, end)
            dirty += id
            from = end
        }
        val threshold = if (track.durationMs > 0) minOf(30_000L, (track.durationMs / 2).coerceAtLeast(1000)) else 30_000L
        if (!counted && total >= threshold) {
            val last = records.keys.lastOrNull { it.startsWith("$session:") }
            if (last != null) { records[last] = records.getValue(last).copy(plays = 1); dirty += last; counted = true }
        }
    }

    /** Cumulative rows make retries/upserts idempotent, without duplicate listening time. */
    fun drain(): List<HeardUpdate> {
        val result = dirty.mapNotNull(records::get)
        dirty.clear()
        val currentPrefix = "$session:"
        records.keys.removeAll { !it.startsWith(currentPrefix) }
        return result
    }
}
