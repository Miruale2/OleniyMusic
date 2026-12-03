package dev.oleniy.oleniy_music

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.os.SystemClock
import android.view.KeyEvent
import android.widget.RemoteViews
import com.ryanheise.audioservice.MediaButtonReceiver
import java.io.File

class MusicWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) { ids.forEach { manager.updateAppWidget(it, view(context)) } }
    companion object {
        fun refresh(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            manager.getAppWidgetIds(ComponentName(context, MusicWidget::class.java)).forEach { manager.updateAppWidget(it, view(context)) }
        }
        private fun view(context: Context): RemoteViews {
            val prefs = context.getSharedPreferences("music-widget", Context.MODE_PRIVATE)
            val title = prefs.getString("title", "").orEmpty()
            return RemoteViews(context.packageName, R.layout.music_widget).apply {
                setTextViewText(R.id.widget_title, title.ifBlank { "Олений Music" })
                setTextViewText(R.id.widget_artist, prefs.getString("artist", "").orEmpty().ifBlank { "Открыть библиотеку" })
                val open = PendingIntent.getActivity(context, 0, Intent(context, MainActivity::class.java)
                    .putExtra("openPlayer", true).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
                setOnClickPendingIntent(R.id.widget_root, open)
                setImageViewResource(R.id.widget_artwork, R.drawable.ic_stat_music)
                val path = prefs.getString("artwork", null)
                if (path != null) runCatching {
                    val file = File(path).canonicalFile
                    val allowed = listOf(context.filesDir, context.cacheDir).any { file.path.startsWith(it.canonicalPath + "/") }
                    if (allowed && file.isFile) {
                        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                        BitmapFactory.decodeFile(file.path, bounds)
                        val options = BitmapFactory.Options().apply { inSampleSize = (maxOf(bounds.outWidth, bounds.outHeight)/128).coerceAtLeast(1) }
                        BitmapFactory.decodeFile(file.path, options)?.let { setImageViewBitmap(R.id.widget_artwork, it) }
                    }
                }
                setImageViewResource(R.id.widget_play, if (prefs.getBoolean("playing", false)) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play)
                for ((view, code) in listOf(R.id.widget_previous to KeyEvent.KEYCODE_MEDIA_PREVIOUS,
                    R.id.widget_play to KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, R.id.widget_next to KeyEvent.KEYCODE_MEDIA_NEXT)) {
                    val event = KeyEvent(SystemClock.uptimeMillis(), SystemClock.uptimeMillis(), KeyEvent.ACTION_DOWN, code, 0)
                    val intent = Intent(Intent.ACTION_MEDIA_BUTTON).setComponent(ComponentName(context, MediaButtonReceiver::class.java))
                        .putExtra(Intent.EXTRA_KEY_EVENT, event)
                    setOnClickPendingIntent(view, if (title.isBlank()) open else PendingIntent.getBroadcast(context, code, intent,
                        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
                }
            }
        }
    }
}
