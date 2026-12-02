package dev.oleniy.music.playback

import android.os.Bundle
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.common.Timeline
import dev.oleniy.music.AppGraph
import dev.oleniy.music.artwork.ArtworkQuery
import dev.oleniy.music.data.HitmoxCatalog
import kotlinx.coroutines.*

/** Runs with the foreground playback service, including when the UI is closed. */
class GenreRadio(private val graph: AppGraph, private val player: Player) : Player.Listener {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var job: Job? = null
    private var queueId = ""
    private var genre: String? = null
    private var nextOffset: Int? = 0
    private var failed = false

    override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) { refill() }
    override fun onTimelineChanged(timeline: Timeline, reason: Int) { refill() }

    private fun message(value: String) {
        val item = player.currentMediaItem ?: return
        if (item.mediaMetadata.extras?.getString("queueId") != queueId) return
        val extras = Bundle(item.mediaMetadata.extras ?: Bundle()).apply { putString("radioMessage", value) }
        player.replaceMediaItem(player.currentMediaItemIndex, item.buildUpon()
            .setMediaMetadata(item.mediaMetadata.buildUpon().setExtras(extras).build()).build())
    }
    private fun refill() {
        val item = player.currentMediaItem
        val extras = item?.mediaMetadata?.extras
        val id = extras?.getString("queueId").orEmpty()
        if (id != queueId) {
            job?.cancel(); job = null; queueId = id; genre = null; nextOffset = 0; failed = false
        }
        if (item == null || extras?.getBoolean("radio") != true || id.isBlank() ||
            job?.isActive == true || failed || nextOffset == null ||
            player.mediaItemCount - player.currentMediaItemIndex > 4) return
        val expectedQueue = queueId
        val task = scope.launch(start = CoroutineStart.LAZY) {
            try {
                genre = genre ?: RadioPolicy.genre(extras.getString("radioGenre").orEmpty()) ?: run {
                    message("Определяем жанр для автопродолжения…")
                    val song = graph.artwork.matchingSong(ArtworkQuery(item.mediaMetadata.artist?.toString().orEmpty(),
                        item.mediaMetadata.title?.toString().orEmpty(), item.mediaMetadata.albumTitle?.toString().orEmpty()))
                    RadioPolicy.genre(song?.optString("primaryGenreName").orEmpty())
                }
                val selectedGenre = genre
                if (selectedGenre == null) {
                    failed = true
                    message("Жанр не определён. Для автопродолжения выбери трек в подборке жанра.")
                    return@launch
                }
                val excluded = (0 until player.mediaItemCount).map { player.getMediaItemAt(it).mediaId }.toSet()
                var added = false
                repeat(3) {
                    if (added) return@repeat
                    val offset = nextOffset ?: return@repeat
                    val page = graph.hitmox.page("", selectedGenre, offset)
                    ensureActive()
                    if (queueId != expectedQueue || player.currentMediaItem?.mediaMetadata?.extras?.getString("queueId") != expectedQueue)
                        return@launch
                    nextOffset = page.nextOffset
                    val candidates = RadioPolicy.candidates(page.tracks.shuffled(), selectedGenre, excluded)
                    if (candidates.isNotEmpty()) {
                        val saved = candidates.map { graph.repository.saveCatalogTrack(it) }
                        ensureActive()
                        if (player.currentMediaItem?.mediaMetadata?.extras?.getString("queueId") != expectedQueue) return@launch
                        player.addMediaItems(saved.map { QueueItems.create(it, true, selectedGenre, expectedQueue) })
                        if (player.currentMediaItemIndex > 20) player.removeMediaItems(0, player.currentMediaItemIndex - 20)
                        // If metadata arrived after a very short seed finished, resume only an ended,
                        // still-playWhenReady queue; never override a user's pause.
                        if (player.playbackState == Player.STATE_ENDED && player.playWhenReady && player.hasNextMediaItem()) {
                            player.seekToNextMediaItem(); player.prepare()
                        }
                        added = true
                    }
                }
                message(if (added) "Дальше — ${HitmoxCatalog.GENRES[selectedGenre] ?: selectedGenre}"
                    else "В этом жанре больше нет новых треков")
            } catch (cancelled: CancellationException) { throw cancelled }
            catch (_: Exception) {
                failed = true
                message("Рекомендации недоступны. Текущий трек продолжит играть.")
            }
        }
        job = task
        task.start()
    }
    fun close() { job?.cancel(); scope.cancel() }
}
