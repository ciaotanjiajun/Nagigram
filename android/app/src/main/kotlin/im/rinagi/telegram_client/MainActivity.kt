package im.rinagi.telegram_client

import android.Manifest
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import com.google.firebase.messaging.FirebaseMessaging
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private var pendingInstallPath: String? = null
    private var pendingScanResult: MethodChannel.Result? = null
    private var pendingPickResult: MethodChannel.Result? = null
    private var platformChannel: MethodChannel? = null
    private var fcmChannel: MethodChannel? = null
    private var pendingDeepLink: String? = null
    private var pendingNotificationChatId: Long? = null
    private var pendingNotificationPermission: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        if (pendingDeepLink == null) {
            pendingDeepLink = extractTelegramDeepLink(intent)
        }
        if (pendingNotificationChatId == null) {
            pendingNotificationChatId = extractNotificationChatId(intent)
        }
        // 给 Dart 侧提供 Android 数据目录、nativeLibraryDir、外部链接打开与 APK 安装能力
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "nagigram/platform")
        platformChannel = channel
        channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "takeInitialLink" -> {
                        val link = pendingDeepLink
                        pendingDeepLink = null
                        result.success(link)
                    }
                    "openLinkSettings" -> {
                        try {
                            val intent = Intent(
                                Settings.ACTION_APP_OPEN_BY_DEFAULT_SETTINGS,
                                Uri.parse("package:$packageName"),
                            )
                            startActivity(intent)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "nativeLibraryDir" -> result.success(applicationInfo.nativeLibraryDir)
                    "filesDir" -> result.success(filesDir.absolutePath)
                    "saveToDownloads" -> {
                        val path = call.argument<String>("path")
                        val name = call.argument<String>("name") ?: "tg_media"
                        if (path.isNullOrBlank()) {
                            result.success("")
                        } else {
                            saveToDownloads(path, name, result)
                        }
                    }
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
                    "playVideo" -> {
                        val url = call.argument<String>("url")
                        val path = call.argument<String>("path")
                        try {
                            val uri: android.net.Uri? = when {
                                !url.isNullOrBlank() -> android.net.Uri.parse(url)
                                !path.isNullOrBlank() -> {
                                    val file = File(path)
                                    if (!file.exists()) null else FileProvider.getUriForFile(
                                        this,
                                        "$packageName.fileprovider",
                                        file,
                                    )
                                }
                                else -> null
                            }
                            if (uri == null) {
                                result.success(false)
                            } else {
                                val intent = Intent(this, VideoPlayerActivity::class.java).apply {
                                    setDataAndType(uri, "video/*")
                                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                }
                                startActivity(intent)
                                result.success(true)
                            }
                        } catch (_: Exception) {
                            result.success(false)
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
                    "pickFile" -> {
                        if (pendingPickResult != null) {
                            result.error("busy", "文件选择进行中", null)
                        } else {
                            pendingPickResult = result
                            val kind = call.argument<String>("type") ?: "any"
                            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = when (kind) {
                                    "image" -> "image/*"
                                    "video" -> "video/*"
                                    "audio" -> "audio/*"
                                    else -> "*/*"
                                }
                            }
                            try {
                                startActivityForResult(intent, REQUEST_PICK_FILE)
                            } catch (e: Exception) {
                                pendingPickResult = null
                                result.error("failed", e.message ?: "无法打开文件选择器", null)
                            }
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

        val fcm = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "nagigram/fcm")
        fcmChannel = fcm
        NagigramFcmBus.listener = { token ->
            fcm.invokeMethod("fcmTokenChanged", token)
        }
        fcm.setMethodCallHandler { call, result ->
            when (call.method) {
                "fcmStatus" -> {
                    val configured = FirebaseBootstrap.ensureInitialized(this)
                    result.success(
                        mapOf(
                            "configured" to configured,
                            "permissionGranted" to NagigramNotifications.canPost(this),
                            "notificationsEnabled" to NagigramNotifications.enabled(this),
                        )
                    )
                }
                "getFcmToken" -> {
                    if (!FirebaseBootstrap.ensureInitialized(this)) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    val cached = NagigramFcmBus.consumePendingToken()
                        ?: getSharedPreferences(NagigramNotifications.PREFS, MODE_PRIVATE)
                            .getString("fcm_token", null)
                    try {
                        FirebaseMessaging.getInstance().token.addOnCompleteListener { task ->
                            val token = if (task.isSuccessful) task.result else cached
                            if (!token.isNullOrBlank()) {
                                getSharedPreferences(NagigramNotifications.PREFS, MODE_PRIVATE)
                                    .edit()
                                    .putString("fcm_token", token)
                                    .apply()
                            }
                            runOnUiThread { result.success(token) }
                        }
                    } catch (_: Exception) {
                        result.success(cached)
                    }
                }
                "requestNotificationPermission" -> {
                    if (NagigramNotifications.canPost(this)) {
                        result.success(true)
                    } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        if (pendingNotificationPermission != null) {
                            result.error("busy", "通知权限请求进行中", null)
                        } else {
                            pendingNotificationPermission = result
                            requestPermissions(
                                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                                REQUEST_NOTIFICATION_PERMISSION,
                            )
                        }
                    } else {
                        result.success(true)
                    }
                }
                "setNotificationsEnabled" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: true
                    NagigramNotifications.setEnabled(this, enabled)
                    result.success(true)
                }
                "takeInitialNotificationChat" -> {
                    val chatId = pendingNotificationChatId
                    pendingNotificationChatId = null
                    result.success(chatId)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun extractNotificationChatId(intent: Intent?): Long? {
        val raw = intent?.getLongExtra(NagigramNotifications.EXTRA_CHAT_ID, 0L) ?: 0L
        return if (raw == 0L) null else raw
    }

    // 处理外部默认打开点进来的 t.me / telegram.me / tg:// 链接。
    private fun extractTelegramDeepLink(intent: Intent?): String? {
        if (intent?.action != Intent.ACTION_VIEW) return null
        val uri = intent.data ?: return null
        val scheme = uri.scheme?.lowercase() ?: return null
        if (scheme == "tg") return uri.toString()
        if (scheme == "https" || scheme == "http") {
            val host = uri.host?.lowercase() ?: return null
            if (
                host == "t.me" ||
                host == "www.t.me" ||
                host == "telegram.me" ||
                host == "www.telegram.me" ||
                host == "telegram.dog" ||
                host == "www.telegram.dog"
            ) {
                return uri.toString()
            }
        }
        return null
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val chatId = extractNotificationChatId(intent)
        if (chatId != null) {
            val fcm = fcmChannel
            if (fcm != null) {
                fcm.invokeMethod("openNotificationChat", chatId)
            } else {
                pendingNotificationChatId = chatId
            }
        }
        val link = extractTelegramDeepLink(intent) ?: return
        val channel = platformChannel
        if (channel != null) {
            channel.invokeMethod("openDeepLink", link)
        } else {
            pendingDeepLink = link
        }
    }

    // 把系统文件选择器返回的 content URI 复制到应用缓存目录，供 TDLib 本地文件上传。
    private fun finishPickFile(uri: Uri, result: MethodChannel.Result) {
        var rawName = "file_${System.currentTimeMillis()}"
        try {
            contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) {
                        cursor.getString(idx)?.takeIf { it.isNotBlank() }?.let { rawName = it }
                    }
                }
            }
        } catch (_: Exception) {
            // 查询不到文件名时退回使用时间戳占位名。
        }
        val safeName = rawName.replace(Regex("[\\\\/:*?\"<>|\\u0000-\\u001f]"), "_")
            .trim()
            .ifEmpty { "picked_file" }
        val mime = contentResolver.getType(uri) ?: "application/octet-stream"
        Thread {
            try {
                val dir = File(cacheDir, "picked_files")
                if (!dir.exists()) dir.mkdirs()
                val dest = File(dir, "${System.currentTimeMillis()}_$safeName")
                val input = contentResolver.openInputStream(uri)
                    ?: throw IllegalStateException("无法打开所选文件")
                input.use { src ->
                    dest.outputStream().use { out -> src.copyTo(out) }
                }
                val payload = mapOf(
                    "path" to dest.absolutePath,
                    "name" to safeName,
                    "mime" to mime,
                    "size" to dest.length(),
                ) + readVideoMetadata(dest.absolutePath, mime, safeName)
                runOnUiThread { result.success(payload) }
            } catch (e: Exception) {
                runOnUiThread {
                    result.error("copy_failed", e.message ?: "无法读取所选文件", null)
                }
            }
        }.start()
    }

    // 读取视频时长与宽高，供 TDLib inputVideo 填写元数据，避免发送后显示 0:00。
    private fun readVideoMetadata(
        path: String,
        mime: String,
        name: String,
    ): Map<String, Any> {
        val lower = name.lowercase()
        val looksVideo = mime.startsWith("video/") ||
            lower.endsWith(".mp4") || lower.endsWith(".mov") || lower.endsWith(".mkv") ||
            lower.endsWith(".webm") || lower.endsWith(".avi") || lower.endsWith(".m4v")
        if (!looksVideo) return emptyMap()
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(path)
            val durationMs = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull() ?: 0L
            val duration = if (durationMs > 0) {
                ((durationMs + 500) / 1000).toInt().coerceAtLeast(1)
            } else {
                0
            }
            var width = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
                ?.toIntOrNull() ?: 0
            var height = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
                ?.toIntOrNull() ?: 0
            val rotation = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)
                ?.toIntOrNull() ?: 0
            if (rotation == 90 || rotation == 270) {
                val temp = width
                width = height
                height = temp
            }
            mapOf(
                "duration" to duration,
                "width" to width.coerceAtLeast(0),
                "height" to height.coerceAtLeast(0),
            )
        } catch (_: Exception) {
            emptyMap()
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
                // 忽略释放异常
            }
        }
    }

    // 把已下载完成的媒体保存到系统公共下载目录的 Telegram 文件夹，保留 Telegram 原始文件名。
    // 原版 Android 的「保存到 Downloads」目录为 Download/Telegram，不使用桌面端的 Telegram Desktop。
    private fun saveToDownloads(sourcePath: String, rawName: String, result: MethodChannel.Result) {
        Thread {
            try {
                val source = File(sourcePath)
                if (!source.exists()) {
                    runOnUiThread { result.success("") }
                    return@Thread
                }
                val safeName = rawName.replace(Regex("[\\\\/:*?\"<>|\\u0000-\\u001f]"), "_")
                    .trim()
                    .ifEmpty { "tg_media" }
                val dot = safeName.lastIndexOf('.')
                val ext = if (dot >= 0) safeName.substring(dot + 1).lowercase() else ""
                val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
                    ?: "application/octet-stream"
                val savedPath: String
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    val values = ContentValues().apply {
                        put(MediaStore.Downloads.DISPLAY_NAME, safeName)
                        put(MediaStore.Downloads.MIME_TYPE, mime)
                        put(
                            MediaStore.Downloads.RELATIVE_PATH,
                            "${Environment.DIRECTORY_DOWNLOADS}/Telegram",
                        )
                        put(MediaStore.Downloads.IS_PENDING, 1)
                    }
                    val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                        ?: throw IllegalStateException("无法创建下载文件")
                    try {
                        source.inputStream().use { input ->
                            val output = contentResolver.openOutputStream(uri)
                                ?: throw IllegalStateException("无法写入下载文件")
                            output.use { input.copyTo(it) }
                        }
                        val done = ContentValues().apply {
                            put(MediaStore.Downloads.IS_PENDING, 0)
                        }
                        contentResolver.update(uri, done, null, null)
                    } catch (e: Exception) {
                        contentResolver.delete(uri, null, null)
                        throw e
                    }
                    savedPath = "Download/Telegram/$safeName"
                } else {
                    val dir = File(
                        Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                        "Telegram",
                    )
                    if (!dir.exists()) dir.mkdirs()
                    val dest = File(dir, safeName)
                    source.inputStream().use { input ->
                        dest.outputStream().use { output -> input.copyTo(output) }
                    }
                    savedPath = dest.absolutePath
                }
                runOnUiThread { result.success(savedPath) }
            } catch (_: Exception) {
                runOnUiThread { result.success("") }
            }
        }.start()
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
        if (requestCode == REQUEST_PICK_FILE) {
            val pending = pendingPickResult
            pendingPickResult = null
            val uri = if (resultCode == RESULT_OK) data?.data else null
            if (pending != null) {
                if (uri != null) {
                    finishPickFile(uri, pending)
                } else {
                    pending.success(null)
                }
            }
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

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_NOTIFICATION_PERMISSION) {
            val pending = pendingNotificationPermission
            pendingNotificationPermission = null
            pending?.success(NagigramNotifications.canPost(this))
        }
    }

    override fun onDestroy() {
        NagigramFcmBus.listener = null
        super.onDestroy()
    }

    companion object {
        private const val REQUEST_INSTALL_PERMISSION = 9005
        private const val REQUEST_SCAN_QR = 9006
        private const val REQUEST_PICK_FILE = 9007
        private const val REQUEST_NOTIFICATION_PERMISSION = 9008
    }
}