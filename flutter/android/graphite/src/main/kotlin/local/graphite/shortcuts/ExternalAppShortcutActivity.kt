package local.graphite.shortcuts

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/** Small transparent launcher entry that opens an already installed system app. */
abstract class ExternalAppShortcutActivity : Activity() {
    protected abstract val packageNameToLaunch: String

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val launch = packageManager.getLaunchIntentForPackage(packageNameToLaunch)
            ?: Intent(Intent.ACTION_MAIN)
                .addCategory(Intent.CATEGORY_LAUNCHER)
                .setPackage(packageNameToLaunch)
        try {
            startActivity(launch)
        } catch (_: android.content.ActivityNotFoundException) {
            android.widget.Toast.makeText(this, "Приложение не установлено", android.widget.Toast.LENGTH_SHORT).show()
        } finally {
            finish()
        }
    }
}

class PhoneShortcutActivity : ExternalAppShortcutActivity() {
    override val packageNameToLaunch = "com.android.dialer"
}

class MessagesShortcutActivity : ExternalAppShortcutActivity() {
    override val packageNameToLaunch = "com.android.messaging"
}

class CameraShortcutActivity : ExternalAppShortcutActivity() {
    override val packageNameToLaunch = "app.grapheneos.camera"
}

class BrowserShortcutActivity : ExternalAppShortcutActivity() {
    override val packageNameToLaunch = "app.vanadium.browser"
}
