@file:OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
package dev.oleniy.music.data

import android.content.Context
import androidx.room.withTransaction
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.util.UUID

class MusicRepository(val context: Context, val db: MusicDatabase, val api: ApiClient) {
    val dao = db.music()
    val tracks = combine(dao.observeTracks(), api.sessions.current) { items, session ->
        items.filter { it.scope == "device" || it.scope == session.scope }
    }
    val playlists = api.sessions.current.flatMapLatest { dao.playlists(it.scope) }
    val history = api.sessions.current.flatMapLatest { dao.history(it.scope) }

    suspend fun seed() {
        if (dao.track("demo-aurora") != null) return
        val demos = listOf(
            Track("demo-aurora", "Северное сияние", "Лесная станция", durationMs = 30000,
                sourceUri = "asset:///aurora.opus", kind = "demo"),
            Track("demo-pulse", "Пульс леса", "Олений оркестр", durationMs = 30000,
                sourceUri = "asset:///pulse.opus", kind = "demo"),
            Track("demo-dawn", "Утро над озером", "Тихая сторона", durationMs = 30000,
                sourceUri = "asset:///dawn.opus", kind = "demo")
        )
        db.withTransaction {
            dao.tracks(demos); dao.playlist(Playlist("demo", "Знакомство с плеером", kind = "demo"))
            dao.items(demos.mapIndexed { index, track -> PlaylistItem("demo", track.id, index) })
        }
    }

    private suspend fun remote(json: JSONObject, session: SessionState): Track {
        val id = "server:${session.scope}:${json.getString("id")}"
        val previous = dao.track(id)
        return Track(id, json.optString("title"), json.optString("artist"), json.optString("album"),
            json.optLong("duration_ms"), session.base + "/api/stream/" + json.getString("id"),
            previous?.localPath, "server", session.scope, json.getString("id"),
            json.optBoolean("liked"), json.optString("status", "ready"),
            sourceBytes = previous?.sourceBytes ?: 0, storedBytes = previous?.storedBytes ?: 0,
            storageCodec = previous?.storageCodec.orEmpty())
    }

    suspend fun sync() = withContext(Dispatchers.IO) {
        val session = api.sessions.current.value
        if (!session.signedIn) return@withContext
        val items = api.tracks().map { remote(it, session) }
        val playlists = api.call("/api/catalog/playlists").getJSONArray("items")
        if (api.sessions.current.value.scope != session.scope) return@withContext
        db.withTransaction {
            dao.tracks(items)
            for (index in 0 until playlists.length()) {
                val item = playlists.getJSONObject(index)
                dao.playlist(Playlist("server:${session.scope}:${item.getString("id")}", item.getString("title"),
                    session.scope, "server", item.getString("id"), item.optInt("count")))
            }
        }
    }

    suspend fun playlist(id: String): List<Track> {
        val playlist = dao.playlist(id) ?: return emptyList()
        if (playlist.kind == "server" && api.sessions.current.value.scope == playlist.scope) {
            val session = api.sessions.current.value
            val items = api.playlistTracks(playlist.remoteId).map { remote(it, session) }
            db.withTransaction {
                dao.tracks(items); dao.items(items.mapIndexed { index, track -> PlaylistItem(id, track.id, index) })
            }
        }
        return dao.playlistTracks(id)
    }

    suspend fun toggleLike(track: Track) {
        if (track.kind == "server") {
            require(track.scope == api.sessions.current.value.scope) { "Войдите в аккаунт владельца трека" }
            api.call("/api/catalog/tracks/${track.remoteId}/favorite", if (track.liked) "DELETE" else "PUT")
        }
        if (track.kind in listOf("audius", "hitmox")) saveCatalogTrack(track.copy(liked = !track.liked))
        else dao.like(track.id, !track.liked)
    }

    suspend fun saveCatalogTrack(track: Track): Track {
        val previous = dao.track(track.id)
        val result = track.copy(localPath = previous?.localPath ?: track.localPath,
            genre = track.genre.ifBlank { previous?.genre.orEmpty() })
            .let { updated -> previous?.let { updated.copy(sourceBytes = it.sourceBytes,
                storedBytes = it.storedBytes, storageCodec = it.storageCodec) } ?: updated }
        dao.tracks(listOf(result))
        return result
    }

    suspend fun storage(): StorageSummary = withContext(Dispatchers.IO) {
        val scope = api.sessions.current.value.scope
        val files = dao.localTracks().filter { it.scope == "device" || it.scope == scope }
        var bytes = 0L
        var original = 0L
        var protected = 0
        var legacy = 0
        for (track in files) {
            val file = java.io.File(track.localPath ?: continue)
            if (!file.isFile) continue
            bytes += file.length()
            original += track.sourceBytes.takeIf { it > 0 } ?: file.length()
            if (file.name.endsWith(".opv")) protected++ else legacy++
        }
        StorageSummary(bytes, original, protected, legacy)
    }
}

data class StorageSummary(val bytes: Long = 0, val originalBytes: Long = 0, val protected: Int = 0, val legacy: Int = 0)
