package im.rinagi.telegram_client

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private var pendingInstallPath: String? = null
    private var pendingScanResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // 给 Dart 侧提供 Android 数据目录、nativeLibraryDir、外部链接打开与 APK 安装能力
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "nagigram/platform")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "nativeLibraryDir" -> result.success(applicationInfo.nativeLibraryDir)
                    "filesDir" -> result.success(filesDir.absolutePath)
                    "deviceInfo" -> {
                        val manufacturer = Build.MANUFACTURER?.trim().orEmpty()
                        val model = Build.MODEL?.trim().orEmpty()
                        val fullModel = if (
                            manufacturer.isNotEmpty() &&
                            model.isNotEmpty() &&
                            !model.contains(manufacturer, ignoreCase = true)
                        ) {
                            "$manufacturer $model"
                        } else {
                            model
                        }
                        result.success(
                            mapOf(
                                "model" to fullModel.ifEmpty { "Android" },
                                "systemVersion" to "Android ${Build.VERSION.RELEASE}",
                            )
                        )
                    }
                    "openFile" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrBlank()) {
                            result.success(false)
                        } else {
                            try {
                                val file = File(path)
                                if (!file.exists()) {
                                    result.success(false)
                                } else {
                                    val uri = FileProvider.getUriForFile(
                                        this,
                                        "$packageName.fileprovider",
                                        file,
                                    )
                                    val mime = contentResolver.getType(uri) ?: "*/*"
                                    val intent = Intent(Intent.ACTION_VIEW).apply {
                                        setDataAndType(uri, mime)
                                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                                    }
                                    startActivity(Intent.createChooser(intent, null))
                                    result.success(true)
                                }
                            } catch (_: Exception) {
                                result.success(false)
                            }
                        }
                    }
                    "scanQr" -> {
                        if (pendingScanResult != null) {
                            result.error("busy", "扫码进行中", null)
                        } else {
                            pendingScanResult = result
                            try {
                                startActivityForResult(
                                    Intent(this, QrScanActivity::class.java),
                                    REQUEST_SCAN_QR,
                                )
                            } catch (e: Exception) {
                                pendingScanResult = null
                                result.error("failed", e.message ?: "无法打开相机", null)
                            }
                        }
                    }
                    "installApk" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrBlank()) {
                            result.success("missing")
                        } else {
                            installApk(path, result)
                        }
                    }
                    "openUrl" -> {
                        val url = call.argument<String>("url")
                        if (url.isNullOrBlank()) {
                            result.success(false)
                        } else {
                            try {
                                startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
                                result.success(true)
                            } catch (_: Exception) {
                                result.success(false)
                            }
                        }
                    }
                    "systemAccentColor" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                            try {
                                val color = resources.getColor(android.R.color.system_accent1_500, theme)
                                result.success(color)
                            } catch (_: Exception) {
                                result.success(null)
                            }
                        } else {
                            result.success(null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    // 调起系统 APK 安装器；Android 8+ 未授权「安装未知应用」时先跳授权页，
    // 用户允许返回后由 onResume / onActivityResult 自动继续安装。
    private fun installApk(path: String, result: MethodChannel.Result) {
        val file = File(path)
        if (!file.exists()) {
            result.success("missing")
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !packageManager.canRequestPackageInstalls()
        ) {
            pendingInstallPath = path
            try {
                val intent = Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName"),
                )
                @Suppress("DEPRECATION")
                startActivityForResult(intent, REQUEST_INSTALL_PERMISSION)
                result.success("permission")
            } catch (_: Throwable) {
                pendingInstallPath = null
                result.success("failed")
            }
            return
        }
        result.success(launchApkInstaller(path))
    }

    private fun launchApkInstaller(path: String): String {
        val file = File(path)
        if (!file.exists()) return "missing"
        return try {
            val uri = FileProvider.getUriForFile(
                this,
                "$packageName.fileprovider",
                file,
            )
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            "started"
        } catch (_: Throwable) {
            "failed"
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQUEST_SCAN_QR) {
            val pending = pendingScanResult
            pendingScanResult = null
            val text = data?.getStringExtra(QrScanActivity.EXTRA_RESULT)
            pending?.success(text)
            return
        }
        if (requestCode == REQUEST_INSTALL_PERMISSION) {
            val path = pendingInstallPath
            pendingInstallPath = null
            if (path != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                packageManager.canRequestPackageInstalls()
            ) {
                launchApkInstaller(path)
            }
        }
    }

    override fun onResume() {
        super.onResume()
        val apk = pendingInstallPath
        if (apk != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.canRequestPackageInstalls()
        ) {
            pendingInstallPath = null
            launchApkInstaller(apk)
        }
    }

    companion object {
        private const val REQUEST_INSTALL_PERMISSION = 9005
        private const val REQUEST_SCAN_QR = 9006
    }
}