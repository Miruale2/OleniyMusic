package dev.oleniy.music.data

import androidx.room.*
import kotlinx.coroutines.flow.Flow
import dev.oleniy.music.stats.ListeningEntry
import dev.oleniy.music.stats.ListeningDao

@Entity(tableName = "tracks", indices = [Index("scope")])
data class Track(
    @PrimaryKey val id: String,
    val title: String,
    val artist: String,
    val album: String = "",
    val durationMs: Long = 0,
    val sourceUri: String = "",
    val localPath: String? = null,
    val kind: String = "local",
    val scope: String = "device",
    val remoteId: String = "",
    val liked: Boolean = false,
    val status: String = "ready",
    @ColumnInfo(defaultValue = "''") val artwork: String = "",
    @ColumnInfo(defaultValue = "''") val genre: String = "",
    @ColumnInfo(defaultValue = "''") val permalink: String = "",
    @ColumnInfo(defaultValue = "1") val downloadAllowed: Boolean = true,
    @ColumnInfo(defaultValue = "0") val sourceBytes: Long = 0,
    @ColumnInfo(defaultValue = "0") val storedBytes: Long = 0,
    @ColumnInfo(defaultValue = "''") val storageCodec: String = "",
)

@Entity(tableName = "playlists")
data class Playlist(
    @PrimaryKey val id: String,
    val title: String,
    val scope: String = "device",
    val kind: String = "local",
    val remoteId: String = "",
    val remoteCount: Int = 0,
)

@Entity(tableName = "playlist_items", primaryKeys = ["playlistId", "trackId"],
    foreignKeys = [
        ForeignKey(entity = Playlist::class, parentColumns = ["id"], childColumns = ["playlistId"], onDelete = ForeignKey.CASCADE),
        ForeignKey(entity = Track::class, parentColumns = ["id"], childColumns = ["trackId"], onDelete = ForeignKey.CASCADE)
    ], indices = [Index("trackId")])
data class PlaylistItem(val playlistId: String, val trackId: String, val position: Int)

data class PlaylistSummary(
    val id: String, val title: String, val kind: String, val remoteId: String, val count: Int,
)

@Dao
interface MusicDao {
    @Query("SELECT * FROM tracks ORDER BY title COLLATE NOCASE")
    fun observeTracks(): Flow<List<Track>>
    @Query("SELECT tracks.* FROM tracks INNER JOIN listening_entries h ON h.trackId = tracks.id WHERE (h.scope = 'device' OR h.scope = :scope) AND (tracks.scope = 'device' OR tracks.scope = :scope) GROUP BY tracks.id ORDER BY MAX(h.lastHeardAt) DESC LIMIT 500")
    fun history(scope: String): Flow<List<Track>>
    @Query("SELECT * FROM tracks WHERE id = :id")
    suspend fun track(id: String): Track?
    @Upsert suspend fun tracks(items: List<Track>)
    @Upsert suspend fun playlist(item: Playlist)
    @Query("SELECT * FROM playlists WHERE id = :id")
    suspend fun playlist(id: String): Playlist?
    @Insert(onConflict = OnConflictStrategy.REPLACE) suspend fun items(items: List<PlaylistItem>)
    @Query("SELECT tracks.* FROM tracks INNER JOIN playlist_items ON tracks.id = playlist_items.trackId WHERE playlist_items.playlistId = :id ORDER BY playlist_items.position")
    suspend fun playlistTracks(id: String): List<Track>
    @Query("SELECT p.id, p.title, p.kind, p.remoteId, CASE WHEN p.kind = 'server' AND count(i.trackId) = 0 THEN p.remoteCount ELSE count(i.trackId) END AS count FROM playlists p LEFT JOIN playlist_items i ON p.id = i.playlistId WHERE p.scope = 'device' OR p.scope = :scope GROUP BY p.id ORDER BY p.title COLLATE NOCASE")
    fun playlists(scope: String): Flow<List<PlaylistSummary>>
    @Query("UPDATE tracks SET liked = :liked WHERE id = :id")
    suspend fun like(id: String, liked: Boolean)
    @Query("UPDATE tracks SET localPath = :path WHERE id = :id")
    suspend fun downloaded(id: String, path: String)
    @Query("SELECT * FROM tracks WHERE localPath IS NOT NULL")
    suspend fun localTracks(): List<Track>
    @Query("UPDATE tracks SET localPath = :path, sourceBytes = :source, storedBytes = :stored, storageCodec = :codec WHERE id = :id")
    suspend fun offlineFile(id: String, path: String, source: Long, stored: Long, codec: String)
}

@Database(entities = [Track::class, Playlist::class, PlaylistItem::class, ListeningEntry::class], version = 3, exportSchema = true)
abstract class MusicDatabase : RoomDatabase() {
    abstract fun music(): MusicDao
    abstract fun listening(): ListeningDao

    companion object {
        val MIGRATION_1_2 = object : androidx.room.migration.Migration(1, 2) {
            override fun migrate(db: androidx.sqlite.db.SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE tracks ADD COLUMN artwork TEXT NOT NULL DEFAULT ''")
                db.execSQL("ALTER TABLE tracks ADD COLUMN genre TEXT NOT NULL DEFAULT ''")
                db.execSQL("ALTER TABLE tracks ADD COLUMN permalink TEXT NOT NULL DEFAULT ''")
                db.execSQL("ALTER TABLE tracks ADD COLUMN downloadAllowed INTEGER NOT NULL DEFAULT 1")
            }
        }
        val MIGRATION_2_3 = object : androidx.room.migration.Migration(2, 3) {
            override fun migrate(db: androidx.sqlite.db.SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE tracks ADD COLUMN sourceBytes INTEGER NOT NULL DEFAULT 0")
                db.execSQL("ALTER TABLE tracks ADD COLUMN storedBytes INTEGER NOT NULL DEFAULT 0")
                db.execSQL("ALTER TABLE tracks ADD COLUMN storageCodec TEXT NOT NULL DEFAULT ''")
                db.execSQL("CREATE TABLE IF NOT EXISTS listening_entries (id TEXT NOT NULL PRIMARY KEY, sessionId TEXT NOT NULL, scope TEXT NOT NULL, trackId TEXT NOT NULL, title TEXT NOT NULL, artist TEXT NOT NULL, dayKey TEXT NOT NULL, startedAt INTEGER NOT NULL, listenedMs INTEGER NOT NULL, plays INTEGER NOT NULL, lastHeardAt INTEGER NOT NULL)")
                db.execSQL("CREATE INDEX IF NOT EXISTS index_listening_entries_scope ON listening_entries (scope)")
                db.execSQL("CREATE INDEX IF NOT EXISTS index_listening_entries_dayKey ON listening_entries (dayKey)")
                db.execSQL("CREATE INDEX IF NOT EXISTS index_listening_entries_trackId ON listening_entries (trackId)")
            }
        }
    }
}
