package dev.oleniy.music.stats

import androidx.room.*
import kotlinx.coroutines.flow.Flow

@Entity(tableName = "listening_entries", indices = [Index("scope"), Index("dayKey"), Index("trackId")])
data class ListeningEntry(
    @PrimaryKey val id: String, val sessionId: String, val scope: String, val trackId: String,
    val title: String, val artist: String, val dayKey: String, val startedAt: Long,
    val listenedMs: Long, val plays: Int, val lastHeardAt: Long,
)
data class ListeningSummary(val listenedMs: Long = 0, val plays: Long = 0, val tracks: Int = 0)
data class ListeningDay(val dayKey: String, val listenedMs: Long, val plays: Long)
data class TopTrack(val trackId: String, val title: String, val artist: String, val listenedMs: Long, val plays: Long)
data class Statistics(
    val all: ListeningSummary = ListeningSummary(), val today: ListeningSummary = ListeningSummary(),
    val week: ListeningSummary = ListeningSummary(), val days: List<ListeningDay> = emptyList(),
    val top: List<TopTrack> = emptyList(),
)

@Dao
interface ListeningDao {
    @Upsert suspend fun save(entries: List<ListeningEntry>)
    @Query("SELECT COALESCE(SUM(listenedMs),0) AS listenedMs, COALESCE(SUM(plays),0) AS plays, COUNT(DISTINCT trackId) AS tracks FROM listening_entries WHERE (scope='device' OR scope=:scope) AND dayKey >= :since")
    fun summary(scope: String, since: String): Flow<ListeningSummary>
    @Query("SELECT dayKey, SUM(listenedMs) AS listenedMs, SUM(plays) AS plays FROM listening_entries WHERE (scope='device' OR scope=:scope) AND dayKey >= :since GROUP BY dayKey ORDER BY dayKey")
    fun days(scope: String, since: String): Flow<List<ListeningDay>>
    @Query("SELECT trackId, MAX(title) AS title, MAX(artist) AS artist, SUM(listenedMs) AS listenedMs, SUM(plays) AS plays FROM listening_entries WHERE scope='device' OR scope=:scope GROUP BY trackId ORDER BY listenedMs DESC LIMIT 10")
    fun top(scope: String): Flow<List<TopTrack>>
    @Query("DELETE FROM listening_entries WHERE scope='device' OR scope=:scope")
    suspend fun clear(scope: String)
}
