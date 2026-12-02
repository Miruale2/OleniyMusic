package dev.oleniy.music.playback

import android.net.Uri
import android.os.Bundle
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import dev.oleniy.music.data.Track
import dev.oleniy.music.storage.AudioContainers
import java.io.File

object QueueItems {
    fun create(track: Track, recommendations: Boolean, radioGenre: String = track.genre,
               queueId: String = java.util.UUID.randomUUID().toString()): MediaItem {
        val uri = track.localPath?.takeIf { File(it).isFile }?.let(AudioContainers::playbackUri) ?: track.sourceUri
        return MediaItem.Builder().setMediaId(track.id).setUri(uri).setMediaMetadata(
            MediaMetadata.Builder().setTitle(track.title).setArtist(track.artist).setAlbumTitle(track.album)
                .setArtworkUri(track.artwork.takeIf { it.isNotBlank() }?.let(Uri::parse))
                .setExtras(Bundle().apply {
                    putString("scope", track.scope); putLong("durationMs", track.durationMs)
                    putBoolean("radio", recommendations); putString("radioGenre", radioGenre)
                    putString("queueId", queueId)
                }).build()).build()
    }
}
