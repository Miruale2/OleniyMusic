package dev.oleniy.oleniy_music

import com.ryanheise.audioservice.AudioServiceActivity
import android.Manifest
import io.flutter.plugin.common.EventChannel
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.net.ConnectivityManager
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest

class MainActivity : AudioServiceActivity() {
    private var permissionResult: MethodChannel.Result? = null
    private val halo = HaloMeter()

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        if (code == 7051) {
            permissionResult?.success(results.firstOrNull() == PackageManager.PERMISSION_GRANTED)
            permissionResult = null
        }
    }

    override fun onPause() {
        halo.onCancel(null)
        super.onPause()
    }

    override fun onDestroy() {
        permissionResult?.success(false)
        permissionResult = null
        halo.onCancel(null)
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        EventChannel(messenger, "wavesound/levels").setStreamHandler(halo)
        MethodChannel(messenger, "wavesound/halo").setMethodCallHandler { call, result ->
            when {
                call.method != "enable" -> result.notImplemented()
                checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED -> result.success(true)
                permissionResult != null -> result.success(false)
                else -> {
                    permissionResult = result
                    requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), 7051)
                }
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.oleniy.music/updates")
            .setMethodCallHandler { call, result ->
                if (call.method == "unmetered") {
                    val network = getSystemService(CONNECTIVITY_SERVICE) as ConnectivityManager
                    result.success(network.activeNetwork != null && !network.isActiveNetworkMetered)
                    return@setMethodCallHandler
                }
                if (call.method != "install") { result.notImplemented(); return@setMethodCallHandler }
                try {
                    val path = call.argument<String>("path") ?: error("missing path")
                    val expectedBuild = call.argument<Number>("build")?.toLong() ?: error("missing version")
                    val file = File(path).canonicalFile
                    val root = File(filesDir, "library-v1/updates").canonicalFile
                    require(file.parentFile == root && file.isFile && file.extension == "apk")
                    val flags = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES
                    @Suppress("DEPRECATION")
                    val archive = packageManager.getPackageArchiveInfo(file.path, flags)
                        ?: error("invalid APK")
                    require(archive.packageName == packageName)
                    @Suppress("DEPRECATION")
                    val own = packageManager.getPackageInfo(packageName, flags)
                    @Suppress("DEPRECATION")
                    val offeredCode = if (Build.VERSION.SDK_INT >= 28) archive.longVersionCode else archive.versionCode.toLong()
                    @Suppress("DEPRECATION")
                    val currentCode = if (Build.VERSION.SDK_INT >= 28) own.longVersionCode else own.versionCode.toLong()
                    require(offeredCode == expectedBuild && expectedBuild > currentCode)
                    val expected = "64e6dd07529381caa08d5ac29034a012f635a1e52b0287964bd064c828fdda33"
                    @Suppress("DEPRECATION")
                    val signers = (if (Build.VERSION.SDK_INT >= 28) archive.signingInfo?.apkContentsSigners else archive.signatures) ?: error("unsigned APK")
                    require(signers.size == 1)
                    val digest = MessageDigest.getInstance("SHA-256").digest(signers.single().toByteArray())
                        .joinToString("") { "%02x".format(it.toInt() and 255) }
                    require(digest == expected)
                    if (Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
                        startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
                        result.success("permission")
                    } else {
                        val uri = FileProvider.getUriForFile(this, "$packageName.updates", file)
                        startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(uri, "application/vnd.android.package-archive")
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
                        result.success("installer")
                    }
                } catch (_: Exception) { result.error("UPDATE_REJECTED", "Не удалось проверить или установить обновление", null) }
            }
    }
}
