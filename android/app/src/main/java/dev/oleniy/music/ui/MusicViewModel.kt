package dev.oleniy.music.ui

import android.app.Application
import android.net.Uri
import android.provider.OpenableColumns
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import androidx.work.*
import dev.oleniy.music.MusicApplication
import dev.oleniy.music.data.*
import dev.oleniy.music.playback.PlayerConnection
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.*
import org.json.JSONObject
import dev.oleniy.music.stats.Statistics

data class ImportState(
    val id: String, val status: String, val message: String, val code: String,
    val url: String, val processed: Int, val total: Int, val imported: Int, val skipped: Int,
)
data class ScreenState(
    val busy: Boolean = false, val error: String = "", val pendingTrack: String = "",
    val playlistTracks: List<Track> = emptyList(), val jobs: List<ImportState> = emptyList(),
    val playbackQueue: List<Track> = emptyList(),
)
data class CatalogState(
    val tracks: List<Track> = emptyList(), val query: String = "", val genre: String = "",
    val loading: Boolean = false, val loadingMore: Boolean = false, val error: String = "",
    val nextOffset: Int? = null, val cached: Boolean = false,
    val artists: List<CatalogArtist> = emptyList(), val artistsOnly: Boolean = false,
)
data class ArtistState(val name: String = "", val id: String = "", val tracks: List<Track> = emptyList(),
                       val loading: Boolean = false, val error: String = "", val nextOffset: Int? = null)
data class MusicUiState(
    val tracks: List<Track> = emptyList(), val playlists: List<PlaylistSummary> = emptyList(),
    val session: SessionState = SessionState(), val screen: ScreenState = ScreenState(),
    val history: List<Track> = emptyList(),
)

class MusicViewModel(application: Application) : AndroidViewModel(application) {
    private val graph = (application as MusicApplication).graph
    private val repo = graph.repository
    private val work = WorkManager.getInstance(application)
    private val screen = MutableStateFlow(ScreenState())
    private val completed = mutableSetOf<String>()
    private val events = Channel<String>(Channel.BUFFERED)
    private val catalogState = MutableStateFlow(CatalogState())
    private var catalogJob: Job? = null
    private val artistState = MutableStateFlow(ArtistState())
    val artist = combine(artistState, repo.tracks) { page, saved ->
        val library = saved.associateBy { it.id }
        page.copy(tracks = page.tracks.map { track -> library[track.id]?.let {
            track.copy(liked = it.liked, localPath = it.localPath, genre = track.genre.ifBlank { it.genre }) } ?: track })
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), ArtistState())
    private var artistJob: Job? = null
    fun artistOnly(value: Boolean) { catalogState.update { it.copy(artistsOnly = value) } }
    fun loadArtist(name: String, id: String = "", more: Boolean = false) {
        val previous = artistState.value
        if (more && (previous.loading || previous.nextOffset == null)) return
        artistJob?.cancel()
        artistJob = viewModelScope.launch {
            artistState.value = if (more) previous.copy(loading = true, error = "")
                else ArtistState(name, id, loading = true)
            try {
                val page = graph.hitmox.artistPage(name, id, if (more) previous.nextOffset ?: 0 else 0)
                artistState.value = ArtistState(name, page.artists.firstOrNull()?.id ?: id,
                    (if (more) previous.tracks + page.tracks else page.tracks).distinctBy { it.id },
                    nextOffset = page.nextOffset)
            } catch (cancelled: CancellationException) { throw cancelled }
            catch (error: Exception) { artistState.update { it.copy(loading = false, error = error.message ?: "Не удалось загрузить исполнителя") } }
        }
    }
    val catalog = combine(catalogState, repo.tracks) { online, saved ->
        val library = saved.associateBy { it.id }
        online.copy(tracks = online.tracks.map { track ->
            library[track.id]?.let { track.copy(liked = it.liked, localPath = it.localPath,
                genre = track.genre.ifBlank { it.genre }) } ?: track
        })
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), CatalogState(loading = true))
    val messages = events.receiveAsFlow()
    val player = PlayerConnection(application, viewModelScope)
    val playback = player.playback
    val profileName = graph.sessions.profileName
    val preferences = graph.preferences.values.stateIn(viewModelScope, SharingStarted.Eagerly, MusicPreferences())
    fun renameProfile(name: String) = action { graph.sessions.renameProfile(name) }
    fun setQuality(value: AudioQuality) { viewModelScope.launch { graph.preferences.setQuality(value); events.send("Качество новых импортов: ${value.label}") } }
    fun setDesign(value: AppDesign) { viewModelScope.launch { graph.preferences.setDesign(value) } }
    val statistics = graph.statistics.statistics.stateIn(viewModelScope,
        SharingStarted.WhileSubscribed(5000), Statistics())
    private val stored = MutableStateFlow(StorageSummary())
    val storage = stored.asStateFlow()
    private val torrentState = MutableStateFlow(TorrentState())
    val torrents = torrentState.asStateFlow()
    private var torrentJob: Job? = null
    fun downloadTorrent(result: TorrentResult) {
        val request = OneTimeWorkRequestBuilder<TorrentWorker>()
            .setInputData(workDataOf("hash" to result.infoHash))
            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
            .addTag("music-import").build()
        work.enqueueUniqueWork("torrent:${result.infoHash}", ExistingWorkPolicy.KEEP, request)
        viewModelScope.launch { events.send("P2P-загрузка добавлена. Прогресс и отмена — в добавлении музыки") }
    }
    fun searchTorrents(query: String) {
        torrentJob?.cancel()
        torrentJob = viewModelScope.launch {
            torrentState.value = TorrentState(query, loading = true)
            try { torrentState.value = TorrentState(query, items = TorrentSearch().search(query), searched = true) }
            catch (cancelled: CancellationException) { throw cancelled }
            catch (error: Exception) { torrentState.value = TorrentState(query, error = error.message ?: "Ошибка поиска", searched = true) }
        }
    }
    val workInfo = work.getWorkInfosByTagFlow("music-import").stateIn(viewModelScope,
        SharingStarted.WhileSubscribed(5000), emptyList())
    val state = combine(repo.tracks, repo.playlists, graph.sessions.current, screen, repo.history) { tracks, playlists, session, view, history ->
        MusicUiState(tracks, playlists, session, view, history)
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), MusicUiState())
    init {
        loadCatalog()
        viewModelScope.launch {
            work.getWorkInfosByTagFlow("music-import").map { jobs -> jobs.map { it.id to it.state } }
                .distinctUntilChanged().collect { refreshStorage() }
        }
        viewModelScope.launch {
            graph.sessions.current.map { it.scope }.distinctUntilChanged().collect {
                screen.update { current -> current.copy(jobs = emptyList(), playlistTracks = emptyList(),
                    playbackQueue = emptyList(), pendingTrack = "") }
            }
        }
    }
    fun refreshStorage() {
        viewModelScope.launch { runCatching { repo.storage() }.onSuccess { stored.value = it } }
    }
    fun optimizeLibrary() {
        player.stop()
        val request = OneTimeWorkRequestBuilder<OptimizeLibraryWorker>()
            .setInputData(workDataOf("scope" to graph.sessions.current.value.scope))
            .setConstraints(Constraints.Builder().setRequiresBatteryNotLow(true).build())
            .addTag("music-import").build()
        work.enqueueUniqueWork("optimize-offline-library", ExistingWorkPolicy.KEEP, request)
        viewModelScope.launch { events.send("Оптимизация запущена. Прогресс — в разделе добавления музыки") }
    }
    fun clearStatistics() = action { graph.statistics.clear(graph.sessions.current.value.scope) }

    fun searchCatalog(query: String) {
        val limited = query.take(200)
        if (catalogState.value.query == limited) return
        catalogState.update { it.copy(query = limited, genre = if (limited.isNotBlank()) "" else it.genre,
            artistsOnly = it.artistsOnly && limited.isNotBlank()) }
        loadCatalog(debounce = true)
    }
    fun selectGenre(genre: String) {
        if (genre !in HitmoxCatalog.GENRES || genre == catalogState.value.genre) return
        catalogState.update { it.copy(genre = genre, query = "", artistsOnly = false) }
        loadCatalog()
    }
    fun loadCatalog(more: Boolean = false, debounce: Boolean = false) {
        val request = catalogState.value
        if (more && (request.loading || request.loadingMore || request.nextOffset == null)) return
        catalogJob?.cancel()
        catalogJob = viewModelScope.launch {
            catalogState.update { it.copy(
                tracks = if (more) it.tracks else emptyList(),
                loading = !more, loadingMore = more, error = "", cached = if (more) it.cached else false,
                nextOffset = if (more) it.nextOffset else null,
                artists = if (more) it.artists else emptyList(),
            ) }
            try {
                if (debounce) delay(400)
                val page = graph.hitmox.page(request.query.trim(), request.genre, if (more) request.nextOffset ?: 0 else 0)
                catalogState.update { it.copy(
                    tracks = (if (more) it.tracks + page.tracks else page.tracks).distinctBy(Track::id),
                    nextOffset = page.nextOffset, cached = page.fromCache, loading = false, loadingMore = false,
                    artists = (if (more) it.artists + page.artists else page.artists).distinctBy { artist -> artist.id },
                ) }
            } catch (cancelled: CancellationException) { throw cancelled }
            catch (error: Exception) {
                catalogState.update { it.copy(loading = false, loadingMore = false,
                    error = error.message ?: "Нет соединения с каталогом. Проверьте интернет") }
            }
        }
    }
    fun dismissError() { screen.update { it.copy(error = "") } }
    private fun action(block: suspend () -> Unit) {
        viewModelScope.launch {
            screen.update { it.copy(busy = true, error = "") }
            try { block() }
            catch (cancelled: CancellationException) { throw cancelled }
            catch (error: Exception) { screen.update { it.copy(error = error.message ?: "Не удалось выполнить действие") } }
            finally { screen.update { it.copy(busy = false) } }
        }
    }
    fun refresh() = action { repo.sync() }
    fun authenticate(base: String, email: String, password: String, name: String?) = action {
        require(password.length >= 8) { "Пароль должен быть не короче 8 символов" }
        if (name != null) require(name.isNotBlank()) { "Введите имя" }
        withContext(Dispatchers.IO) { graph.api.authenticate(base, email, password, name) }
        player.stop()
        repo.sync()
    }
    fun logout() = action {
        player.stop()
        try { graph.api.call("/api/auth/logout", "POST", JSONObject()) }
        finally { graph.sessions.clear() }
    }
    fun play(track: Track, queue: List<Track>, recommendations: Boolean = true) = action {
        require(track.status == "ready") { "Трек ещё обрабатывается" }
        if (track.kind in listOf("audius", "hitmox")) repo.saveCatalogTrack(track)
        screen.update { it.copy(pendingTrack = track.id, playbackQueue = queue) }
        player.play(queue, track, recommendations)
    }
    fun favorite(track: Track) = action { repo.toggleLike(track) }
    fun loadPlaylist(id: String) = action {
        screen.update { it.copy(playlistTracks = emptyList()) }
        val tracks = repo.playlist(id)
        screen.update { it.copy(playlistTracks = tracks) }
    }
    fun download(track: Track) {
        if (track.localPath != null || track.kind == "demo") {
            viewModelScope.launch { events.send("Этот трек уже доступен офлайн") }; return
        }
        if (track.kind in listOf("audius", "hitmox") && !track.downloadAllowed) {
            viewModelScope.launch { events.send("Для этого трека недоступна ссылка скачивания") }; return
        }
        viewModelScope.launch {
            try {
                if (track.kind in listOf("audius", "hitmox")) repo.saveCatalogTrack(track)
                val request = OneTimeWorkRequestBuilder<DownloadWorker>().setInputData(workDataOf("track" to track.id))
                    .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                    .addTag("music-import").build()
                work.enqueueUniqueWork("download:${track.id}", ExistingWorkPolicy.KEEP, request)
                events.send("Скачивание добавлено в очередь. Файл останется внутри приложения")
            } catch (cancelled: CancellationException) { throw cancelled }
            catch (error: Exception) { events.send(error.message ?: "Не удалось добавить скачивание") }
        }
    }
    fun importUri(uri: Uri, zip: Boolean, title: String) = action {
        val app = getApplication<Application>()
        withContext(Dispatchers.IO) {
            app.contentResolver.takePersistableUriPermission(uri, android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION)
            val filename = app.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                if (it.moveToFirst()) it.getString(0) else null
            } ?: if (zip) "archive.zip" else "track.mp3"
            val name = title.trim().ifBlank { filename.substringBeforeLast('.') }
            val request = OneTimeWorkRequestBuilder<LocalImportWorker>().setInputData(workDataOf(
                "uri" to uri.toString(), "zip" to zip, "name" to name, "filename" to filename
            )).addTag("music-import").build()
            work.enqueue(request)
        }
        events.send("Импорт запущен. Плейлист появится в библиотеке")
    }
    fun startYandex(includePlaylists: Boolean) = action {
        require(state.value.session.signedIn) { "Для миграции подключите сервер и войдите в аккаунт приложения" }
        graph.api.call("/api/upload/yandex", "POST", JSONObject().put("include_playlists", includePlaylists))
        refreshImportsNow()
    }
    fun refreshImports() {
        if (!graph.sessions.current.value.signedIn) return
        viewModelScope.launch { runCatching { refreshImportsNow() }.onFailure {
            screen.update { current -> current.copy(error = it.message ?: "Не удалось обновить импорт") }
        } }
    }
    private suspend fun refreshImportsNow() {
        val items = graph.api.call("/api/upload/imports").getJSONArray("items")
        val jobs = (0 until items.length()).map { index ->
            val item = items.getJSONObject(index)
            ImportState(item.getString("id"), item.getString("status"), item.optString("message"),
                item.optString("user_code"), item.optString("verification_url"), item.optInt("processed"),
                item.optInt("total"), item.optInt("imported"), item.optInt("skipped"))
        }
        screen.update { it.copy(jobs = jobs) }
        if (jobs.any { it.status in listOf("done", "partial") && completed.add(it.id) }) repo.sync()
    }
    fun cancelImport(id: String) = action {
        graph.api.call("/api/upload/imports/$id/cancel", "POST", JSONObject())
        refreshImportsNow()
    }
    fun cancelWork(id: java.util.UUID) { work.cancelWorkById(id) }
    override fun onCleared() { player.close(); super.onCleared() }
}
