package dev.oleniy.oleniy_music

import android.app.Notification
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.support.v4.media.MediaBrowserCompat
import android.support.v4.media.session.MediaControllerCompat
import android.support.v4.media.session.PlaybackStateCompat
import com.ryanheise.audioservice.AudioService

/** Read-only diagnostics of the actual audio_service session; never re-posts notifications. */
class SystemMediaBridge(private val context: Context) {
    private var controller: MediaControllerCompat? = null
    private var connecting = false
    private var closed = false
    private val notificationManager = context.getSystemService(NotificationManager::class.java)
    private val browser: MediaBrowserCompat by lazy { MediaBrowserCompat(context, ComponentName(context, AudioService::class.java),
        object : MediaBrowserCompat.ConnectionCallback() {
            override fun onConnected() {
                if (closed) return
                connecting = false
                controller = MediaControllerCompat(context, browser.sessionToken)
            }
            override fun onConnectionFailed() { connecting = false }
            override fun onConnectionSuspended() {
                connecting = false
                controller = null
            }
        }, null) }

    fun ensureConnected() {
        if (!closed && !browser.isConnected && !connecting) {
            connecting = true
            browser.connect()
        }
    }
    fun status(): Map<String, Any> {
        val channel = notificationManager.getNotificationChannel("dev.oleniy.music.playback")
        val session = controller
        return mapOf(
            "notificationsAllowed" to notificationManager.areNotificationsEnabled(),
            "channelAllowed" to (channel == null || channel.importance != NotificationManager.IMPORTANCE_NONE),
            "sessionConnected" to (session != null && browser.isConnected),
            "handlerAttached" to AudioService.hasServiceListener(),
            "commandCount" to AudioService.getTransportCommandCount(),
            "lastCommand" to AudioService.getLastTransportCommand(),
            "playbackState" to (session?.playbackState?.state ?: PlaybackStateCompat.STATE_NONE),
            "title" to (session?.metadata?.description?.title?.toString().orEmpty()),
            "queueSize" to (session?.queue?.size ?: 0),
            "transportNotification" to notificationManager.activeNotifications.any {
                it.notification.extras.containsKey(Notification.EXTRA_MEDIA_SESSION)
            },
        )
    }
    fun close() {
        closed = true
        browser.disconnect()
        controller = null
    }
}
