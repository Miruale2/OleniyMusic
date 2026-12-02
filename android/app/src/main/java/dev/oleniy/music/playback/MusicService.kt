@file:androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
package dev.oleniy.music.playback

import android.app.PendingIntent
import android.content.Intent
import androidx.core.net.toUri
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.ResolvingDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import dev.oleniy.music.MainActivity
import dev.oleniy.music.MusicApplication
import dev.oleniy.music.data.ServerAddress
import dev.oleniy.music.data.OnlineCatalog
import dev.oleniy.music.data.HitmoxCatalog
import dev.oleniy.music.storage.ContainerDataSourceFactory
import dev.oleniy.music.stats.HeardTrack
import dev.oleniy.music.stats.ListeningTracker
import androidx.media3.common.Player
import androidx.media3.common.MediaItem
import androidx.media3.exoplayer.DefaultLoadControl
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import java.io.File

class MusicService : MediaSessionService() {
    private var session: MediaSession? = null
    private var artwork: SessionArtwork? = null
    private var radio: GenreRadio? = null
    private var heardIdentity = ""
    private val handler = Handler(Looper.getMainLooper())
    private val tracker = ListeningTracker()
    private var ticks = 0
    private var statisticsRevision = 0L

    private fun currentStatisticsRevision() {
        val revision = (application as MusicApplication).graph.statistics.revision()
        if (revision != statisticsRevision) { tracker.clear(); statisticsRevision = revision }
    }
    private fun sampleListening() {
        currentStatisticsRevision()
        val player = session?.player ?: return
        val item = player.currentMediaItem
        val track = item?.let {
            HeardTrack(it.mediaId, player.mediaMetadata.title?.toString().orEmpty(),
                player.mediaMetadata.artist?.toString().orEmpty(),
                it.mediaMetadata.extras?.getString("scope") ?: "device",
                player.duration.takeIf { value -> value > 0 } ?: it.mediaMetadata.extras?.getLong("durationMs") ?: 0)
        }
        tracker.sample(track, player.currentPosition.coerceAtLeast(0), player.isPlaying,
            SystemClock.elapsedRealtime(), System.currentTimeMillis())
    }
    private fun flushListening() {
        currentStatisticsRevision()
        (application as MusicApplication).graph.statistics.record(tracker.drain())
    }
    private val accounting = object : Runnable {
        override fun run() {
            sampleListening()
            if (++ticks % 5 == 0) flushListening()
            handler.postDelayed(this, 1000)
        }
    }

    override fun onCreate() {
        super.onCreate()
        val graph = (application as MusicApplication).graph
        val network = OkHttpDataSource.Factory(graph.api.http).setUserAgent("OleniyMusic/0.4")
        val dataSource = ResolvingDataSource.Factory(DefaultDataSource.Factory(this, network)) { request ->
            val hitmoxId = HitmoxCatalog.sourceId(request.uri.toString())
            if (hitmoxId != null) return@Factory request.withUri(graph.hitmox.resolve(hitmoxId).toUri())
                .withRequestHeaders(mapOf("User-Agent" to HitmoxCatalog.USER_AGENT,
                    "Referer" to "${HitmoxCatalog.ORIGIN}/song/$hitmoxId",
                    "Accept" to "*/*", "Accept-Language" to "ru-RU,ru;q=0.9"))
            val onlineId = OnlineCatalog.sourceId(request.uri.toString())
            if (onlineId != null) return@Factory request.withUri(graph.catalog.resolve(onlineId).toUri())
                .withRequestHeaders(emptyMap())
            val account = graph.sessions.current.value
            val headers = if (account.signedIn && ServerAddress.sameOrigin(request.uri.toString(), account.base)
                && request.uri.path.orEmpty().startsWith("/api/stream/"))
                mapOf("Authorization" to "Bearer ${account.token}") else emptyMap()
            request.withRequestHeaders(headers)
        }
        val privateSources = ContainerDataSourceFactory(dataSource, File(filesDir, "tracks"), graph.offline.key)
        val loadControl = DefaultLoadControl.Builder().setBufferDurationsMs(5000, 10000, 1000, 2000)
            .setPrioritizeTimeOverSizeThresholds(true).setBackBuffer(0, false).build()
        val player = ExoPlayer.Builder(this).setMediaSourceFactory(DefaultMediaSourceFactory(privateSources))
            .setLoadControl(loadControl)
            .setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA)
                .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC).build(), true)
            .setHandleAudioBecomingNoisy(true).setWakeMode(C.WAKE_MODE_LOCAL).build()
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java)
            .putExtra("openPlayer", true).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        session = MediaSession.Builder(this, player).setSessionActivity(open).build()
        artwork = SessionArtwork(this, player).also(player::addListener)
        radio = GenreRadio(graph, player).also(player::addListener)
        statisticsRevision = graph.statistics.revision()
        player.addListener(object : Player.Listener {
            override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
                val identity = "${mediaItem?.mediaMetadata?.extras?.getString("queueId")}:${mediaItem?.mediaId}"
                if (reason == Player.MEDIA_ITEM_TRANSITION_REASON_PLAYLIST_CHANGED && identity == heardIdentity) return
                heardIdentity = identity
                flushListening(); tracker.newPlayback(); sampleListening()
            }
            override fun onIsPlayingChanged(isPlaying: Boolean) { sampleListening(); flushListening() }
            override fun onPositionDiscontinuity(oldPosition: Player.PositionInfo, newPosition: Player.PositionInfo, reason: Int) {
                tracker.discontinuity(); sampleListening(); flushListening()
            }
        })
        handler.post(accounting)
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? = session

    override fun onTaskRemoved(rootIntent: Intent?) {
        if (session?.player?.playWhenReady != true) stopSelf()
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        sampleListening(); flushListening()
        artwork?.close(); artwork = null
        radio?.close(); radio = null
        session?.run { player.release(); release() }
        session = null
        super.onDestroy()
    }
}
