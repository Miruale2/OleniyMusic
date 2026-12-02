package dev.oleniy.music.playback

import android.content.ComponentName
import android.content.Context
import androidx.core.content.ContextCompat
import androidx.media3.common.*
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import dev.oleniy.music.data.Track
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import java.io.File
import android.os.Bundle
import dev.oleniy.music.storage.AudioContainers

data class PlaybackState(
    val id: String = "", val title: String = "", val artist: String = "",
    val playing: Boolean = false, val buffering: Boolean = false,
    val position: Long = 0, val duration: Long = 0, val error: String? = null,
    val repeatMode: Int = Player.REPEAT_MODE_OFF,
)

class PlayerConnection(context: Context, private val scope: CoroutineScope) {
    private val state = MutableStateFlow(PlaybackState())
    val playback: StateFlow<PlaybackState> = state.asStateFlow()
    private val connected = MutableStateFlow<MediaController?>(null)
    private val future = MediaController.Builder(context,
        SessionToken(context, ComponentName(context, MusicService::class.java))).buildAsync()
    private val listener = object : Player.Listener {
        override fun onEvents(player: Player, events: Player.Events) = publish()
        override fun onPlayerError(error: PlaybackException) {
            state.value = state.value.copy(error = "Не удалось воспроизвести: ${error.errorCodeName}")
        }
    }
    init {
        future.addListener({
            runCatching { future.get() }.onSuccess { controller ->
                connected.value = controller; controller.addListener(listener); publish()
            }.onFailure { state.value = state.value.copy(error = "Не удалось подключить плеер") }
        }, ContextCompat.getMainExecutor(context))
        scope.launch {
            while (isActive) { publish(); delay(500) }
        }
    }
    private fun publish() {
        val controller = connected.value ?: return
        val item = controller.currentMediaItem
        state.value = PlaybackState(
            item?.mediaId.orEmpty(), controller.mediaMetadata.title?.toString().orEmpty(),
            controller.mediaMetadata.artist?.toString().orEmpty(), controller.isPlaying,
            controller.playbackState == Player.STATE_BUFFERING, controller.currentPosition.coerceAtLeast(0),
            controller.duration.takeIf { it != C.TIME_UNSET }?.coerceAtLeast(0) ?: 0,
            controller.playerError?.let { "Ошибка источника: ${it.errorCodeName}" }, controller.repeatMode
        )
    }
    suspend fun play(items: List<Track>, selected: Track) {
        val controller = connected.filterNotNull().first()
        val ready = items.filter { it.status == "ready" }
        val queue = withContext(Dispatchers.IO) { ready.map { track ->
            val uri = track.localPath?.takeIf { File(it).isFile }?.let(AudioContainers::playbackUri)
                ?: track.sourceUri
            MediaItem.Builder().setMediaId(track.id).setUri(uri).setMediaMetadata(
                MediaMetadata.Builder().setTitle(track.title).setArtist(track.artist).setAlbumTitle(track.album)
                    .setArtworkUri(track.artwork.takeIf { it.isNotBlank() }?.let(android.net.Uri::parse))
                    .setExtras(Bundle().apply { putString("scope", track.scope); putLong("durationMs", track.durationMs) }).build()
            ).build()
        } }
        require(queue.isNotEmpty()) { "В очереди пока нет готовых треков" }
        controller.setMediaItems(queue, ready.indexOfFirst { it.id == selected.id }.coerceAtLeast(0), 0)
        controller.prepare(); controller.play()
    }
    fun toggle() { connected.value?.let {
        if (it.isPlaying) it.pause() else { if (it.playbackState == Player.STATE_IDLE) it.prepare(); it.play() }
    } }
    fun next() { connected.value?.seekToNextMediaItem() }
    fun previous() { connected.value?.seekToPrevious() }
    fun seek(position: Long) { connected.value?.seekTo(position) }
    fun cycleRepeat() {
        connected.value?.let { it.repeatMode = when (it.repeatMode) {
            Player.REPEAT_MODE_OFF -> Player.REPEAT_MODE_ONE
            Player.REPEAT_MODE_ONE -> Player.REPEAT_MODE_ALL
            else -> Player.REPEAT_MODE_OFF
        } }
    }
    fun stop() { connected.value?.run { stop(); clearMediaItems() } }
    fun close() { connected.value?.removeListener(listener); MediaController.releaseFuture(future) }
}
