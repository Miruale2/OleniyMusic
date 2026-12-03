package dev.oleniy.oleniy_music

import com.ryanheise.audioservice.AudioServiceActivity
import android.content.Intent
import android.os.Bundle
import android.os.Build
import android.Manifest
import android.content.pm.PackageManager
import android.provider.Settings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceActivity() {
    private var widgetChannel: MethodChannel? = null
    private var pendingPlayer = false
    private var requestedNotifications = false
    private var systemMedia: SystemMediaBridge? = null
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        pendingPlayer = intent?.getBooleanExtra("openPlayer", false) == true
    }
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        systemMedia?.close()
        systemMedia = SystemMediaBridge(this)
        widgetChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.oleniy.music/widget").apply {
            setMethodCallHandler { call, result ->
                if (call.method == "publish") {
                    val values = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                    getSharedPreferences("music-widget", MODE_PRIVATE).edit()
                        .putString("title", values["title"] as? String ?: "")
                        .putString("artist", values["artist"] as? String ?: "")
                        .putBoolean("playing", values["playing"] == true)
                        .putString("artwork", values["artwork"] as? String).apply()
                    MusicWidget.refresh(this@MainActivity)
                    if ((values["title"] as? String).orEmpty().isNotBlank()) systemMedia?.ensureConnected()
                    if (values["playing"] == true && !requestedNotifications && Build.VERSION.SDK_INT >= 33 &&
                        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                        requestedNotifications = true
                        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 731)
                    }
                    result.success(null)
                    if (pendingPlayer) { pendingPlayer = false; invokeMethod("openPlayer", null) }
                } else if (call.method == "mediaStatus") {
                    systemMedia?.ensureConnected()
                    result.success(systemMedia?.status() ?: emptyMap<String, Any>())
                } else if (call.method == "notificationSettings") {
                    startActivity(Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                        .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                        .putExtra(Settings.EXTRA_CHANNEL_ID, "dev.oleniy.music.playback"))
                    result.success(null)
                } else result.notImplemented()
            }
        }
    }
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.getBooleanExtra("openPlayer", false)) widgetChannel?.invokeMethod("openPlayer", null)
    }
    override fun onDestroy() {
        systemMedia?.close()
        systemMedia = null
        super.onDestroy()
    }
}
