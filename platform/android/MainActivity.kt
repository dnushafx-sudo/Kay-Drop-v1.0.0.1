package com.kay.kay_drop

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.view.WindowManager
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/** Native helpers used by the Dart side (channel "kaydrop/multicast"). */
class MainActivity : FlutterActivity() {
    private var lock: WifiManager.MulticastLock? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kaydrop/multicast")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        // Android drops UDP multicast unless a MulticastLock is held (device discovery)
                        "acquire" -> {
                            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
                            if (lock == null) {
                                lock = wifi.createMulticastLock("kaydrop").apply { setReferenceCounted(false) }
                            }
                            lock?.acquire()
                            result.success(true)
                        }
                        "release" -> {
                            lock?.let { if (it.isHeld) it.release() }
                            result.success(true)
                        }
                        "keepAwake" -> {
                            val on = call.argument<Boolean>("on") ?: false
                            runOnUiThread {
                                if (on) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                                else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
                            result.success(true)
                        }
                        // Foreground service (+ wake lock + Wi-Fi lock) while files transfer
                        "startService", "updateService" -> {
                            TransferService.start(applicationContext, call.argument<String>("text") ?: "Transferring files")
                            result.success(true)
                        }
                        "stopService" -> {
                            TransferService.stop(applicationContext)
                            result.success(true)
                        }
                        "isIgnoringBattery" -> {
                            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                            result.success(pm.isIgnoringBatteryOptimizations(packageName))
                        }
                        "requestIgnoreBattery" -> {
                            try {
                                startActivity(
                                    Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
                                        .setData(Uri.parse("package:$packageName"))
                                )
                            } catch (e: Exception) {
                                startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                            }
                            result.success(true)
                        }
                        "abis" -> result.success(Build.SUPPORTED_ABIS.toList())
                        "installApk" -> result.success(installApk(call.argument<String>("path") ?: ""))
                        "openUrl" -> {
                            startActivity(
                                Intent(Intent.ACTION_VIEW, Uri.parse(call.argument<String>("url") ?: ""))
                                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            )
                            result.success(true)
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("native_error", e.message, null)
                }
            }
    }

    /** Opens the system package installer for a downloaded (and already SHA-256 verified) APK. */
    private fun installApk(path: String): String {
        val file = File(path)
        if (!file.exists()) return "missing"
        if (Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
            startActivity(
                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName"))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
            return "needs_permission"
        }
        val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        startActivity(intent)
        return "started"
    }

    override fun onDestroy() {
        lock?.let { if (it.isHeld) it.release() }
        super.onDestroy()
    }
}
