package dev.oleniy.music.playback

import android.content.Context
import android.graphics.Bitmap
import android.graphics.drawable.BitmapDrawable
import android.net.Uri
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import coil.ImageLoader
import coil.request.ImageRequest
import dev.oleniy.music.MusicApplication
import dev.oleniy.music.artwork.ArtworkQuery
import dev.oleniy.music.data.HitmoxCatalog
import kotlinx.coroutines.*
import java.io.ByteArrayOutputStream

/** Publishes actual bounded bitmap bytes for Media3 notifications and OEM lock-screen clients. */
class SessionArtwork(private val context: Context, private val player: Player) : Player.Listener {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val loader = ImageLoader(context)
    private var job: Job? = null
    private var generation = 0L
    private var identity = ""

    override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
        val next = "${mediaItem?.mediaMetadata?.extras?.getString("queueId")}:${mediaItem?.mediaId}"
        if (next == identity && reason == Player.MEDIA_ITEM_TRANSITION_REASON_PLAYLIST_CHANGED) return
        identity = next
        job?.cancel()
        val revision = ++generation
        val item = mediaItem ?: return
        if (item.mediaMetadata.artworkData != null) return
        job = scope.launch {
            val metadata = item.mediaMetadata
            val source = metadata.artworkUri?.toString().orEmpty()
            // Publish source first; high quality lookup remains independent of playback.
            suspend fun publish(model: String) {
                if (model.isBlank()) return
                val request = ImageRequest.Builder(context).data(model).size(512).allowHardware(false)
                    .setHeader("User-Agent", HitmoxCatalog.USER_AGENT)
                    .setHeader("Referer", HitmoxCatalog.ORIGIN + "/").build()
                val drawable = loader.execute(request).drawable as? BitmapDrawable ?: return
                val bytes = withContext(Dispatchers.IO) {
                    ByteArrayOutputStream().use { out ->
                        drawable.bitmap.compress(Bitmap.CompressFormat.JPEG, 85, out)
                        out.toByteArray()
                    }
                }
                ensureActive()
                val current = player.currentMediaItem ?: return
                if (generation != revision || current.mediaId != item.mediaId) return
                val replacement = current.buildUpon().setMediaMetadata(current.mediaMetadata.buildUpon()
                    .setArtworkData(bytes, MediaMetadata.PICTURE_TYPE_FRONT_COVER).build()).build()
                player.replaceMediaItem(player.currentMediaItemIndex, replacement)
            }
            try {
                publish(source)
                val graph = (context.applicationContext as MusicApplication).graph
                val highQuality = graph.artwork.find(ArtworkQuery(metadata.artist?.toString().orEmpty(),
                    metadata.title?.toString().orEmpty(), metadata.albumTitle?.toString().orEmpty()))
                if (highQuality != null) publish(highQuality)
            } catch (cancelled: CancellationException) { throw cancelled }
            catch (_: Exception) { /* Artwork failure must never interrupt audio. */ }
        }
    }

    fun close() { job?.cancel(); scope.cancel(); loader.shutdown() }
}
