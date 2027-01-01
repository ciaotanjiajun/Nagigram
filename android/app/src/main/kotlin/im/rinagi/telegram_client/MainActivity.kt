package im.rinagi.telegram_client

import android.Manifest
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaMetadataRetriever
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.net.Uri
import android.app.KeyguardManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.SystemClock
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.webkit.MimeTypeMap
import androidx.core.content.ContextCompat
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
    private var pendingCallPermissionResult: MethodChannel.Result? = null
    private var pendingCallWantsVideo: Boolean = false
    private var pendingRecordStartResult: MethodChannel.Result? = null
    private var voiceRecorder: MediaRecorder? = null
    private var voiceRecordFile: File? = null
    private var voiceRecordStartedAt: Long = 0L
    private var audioPlayer: MediaPlayer? = null
    private var audioPrepared: Boolean = false
    private var audioCompleted: Boolean = false
    private var audioError: String? = null
    private var pendingAudioOpen: MethodChannel.Result? = null
    private var pendingBiometricResult: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        CrashLogger.install(this)
    }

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
        val cameraChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "nagigram/camera")
        NagigramCamera.attach(cameraChannel)
        cameraChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "startCamera" -> result.success(NagigramCamera.start(this))
                "stopCamera" -> {
                    NagigramCamera.stop()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "takeInitialLink" -> {
                        val link = pendingDeepLink
                        pendingDeepLink = null
                        result.success(link)
                    }
                    "openLinkSettings" -> {
                        val pkgUri = Uri.parse("package:$packageName")
                        val candidates = listOf(
                            Intent(Settings.ACTION_APP_OPEN_BY_DEFAULT_SETTINGS, pkgUri),
                            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, pkgUri).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            },
                        )
                        var opened = false
                        for (intent in candidates) {
                            try {
                                startActivity(intent)
                                opened = true
                                break
                            } catch (_: Exception) {
                                // 部分 ROM 没有默认打开链接设置页，回退到应用详情页。
                            }
                        }
                        result.success(opened)
                    }
                    "isBiometricAvailable" -> {
                        val km = getSystemService(KeyguardManager::class.java)
                        result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && km?.isDeviceSecure == true)
                    }
                    "authenticateBiometric" -> {
                        if (pendingBiometricResult != null) {
                            result.error("BUSY", "已有身份验证正在进行", null)
                            return@setMethodCallHandler
                        }
                        val km = getSystemService(KeyguardManager::class.java)
                        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M || km?.isDeviceSecure != true) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        try {
                            val intent = km.createConfirmDeviceCredentialIntent(
                                "解锁 Nagigram",
                                call.argument<String>("reason") ?: "验证身份",
                            )
                            if (intent == null) {
                                result.success(false)
                            } else {
                                pendingBiometricResult = result
                                startActivityForResult(intent, REQUEST_BIOMETRIC)
                            }
                        } catch (_: Throwable) {
                            pendingBiometricResult = null
                            result.success(false)
                        }
                    }
                    "nativeLibraryDir" -> result.success(applicationInfo.nativeLibraryDir)
                    "filesDir" -> result.success(filesDir.absolutePath)
                    "cacheNotificationAvatar" -> {
                        val chatId = (call.argument<Any>("chat_id") as? Number)?.toLong()
                        val bytes = call.argument<ByteArray>("bytes")
                        if (chatId == null || bytes == null) {
                            result.success(false)
                        } else {
                            result.success(
                                NagigramNotifications.cacheAvatar(this, chatId, bytes)
                            )
                        }
                    }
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
                    "audioOpen" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrBlank()) {
                            result.success(false)
                        } else {
                            openAudio(path, result)
                        }
                    }
                    "audioPlay" -> result.success(playAudio())
                    "audioPause" -> {
                        pauseAudio()
                        result.success(true)
                    }
                    "audioSeek" -> {
                        val ms = call.argument<Number>("position")?.toLong() ?: 0L
                        seekAudio(ms)
                        result.success(true)
                    }
                    "audioStop" -> {
                        releaseAudio()
                        result.success(true)
                    }
                    "audioState" -> {
                        val player = audioPlayer
                        var playing = false
                        var position = 0L
                        var duration = 0L
                        if (player != null && audioPrepared) {
                            try {
                                playing = player.isPlaying
                            } catch (_: Exception) {
                                playing = false
                            }
                            try {
                                position = player.currentPosition.toLong()
                                duration = player.duration.toLong()
                            } catch (_: Exception) {
                                // 状态切换瞬间读取失败时保持 0。
                            }
                        }
                        if (audioCompleted && duration > 0) position = duration
                        result.success(
                            mapOf(
                                "prepared" to audioPrepared,
                                "playing" to playing,
                                "completed" to audioCompleted,
                                "position" to position,
                                "duration" to duration,
                                "error" to audioError,
                            )
                        )
                    }
                    "startVoiceRecord" -> startVoiceRecord(result)
                    "stopVoiceRecord" -> stopVoiceRecord(result)
                    "cancelVoiceRecord" -> {
                        cancelVoiceRecord()
                        result.success(true)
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
                    "pickFiles" -> {
                        if (pendingPickResult != null) {
                            result.error("busy", "文件选择进行中", null)
                        } else {
                            pendingPickResult = result
                            val kind = call.argument<String>("type") ?: "any"
                            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                                type = when (kind) {
                                    "image" -> "image/*"
                                    "video" -> "video/*"
                                    "audio" -> "audio/*"
                                    else -> "*/*"
                                }
                            }
                            try {
                                startActivityForResult(intent, REQUEST_PICK_FILES)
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
            runOnUiThread {
                try {
                    if (!isFinishing && !isDestroyed) {
                        fcm.invokeMethod("fcmTokenChanged", token)
                    }
                } catch (t: Throwable) {
                    CrashLogger.log(applicationContext, "fcm_token_channel", t)
                }
            }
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
                "getPushSecret" -> {
                    // 256 字节 hex；Dart 注册推送时作为 account.registerDevice 的 secret，
                    // Kotlin 侧只负责存取，生成与解密都在 Rust。
                    result.success(NagigramPushNative.getOrCreateSecretHex(this))
                }
                "ensureCallPermissions" -> {
                    val wantsVideo = call.argument<Boolean>("video") == true
                    val audioGranted = ContextCompat.checkSelfPermission(
                        this,
                        Manifest.permission.RECORD_AUDIO,
                    ) == PackageManager.PERMISSION_GRANTED
                    val cameraGranted = ContextCompat.checkSelfPermission(
                        this,
                        Manifest.permission.CAMERA,
                    ) == PackageManager.PERMISSION_GRANTED
                    if (audioGranted && (!wantsVideo || cameraGranted)) {
                        result.success(true)
                    } else if (pendingCallPermissionResult != null) {
                        result.error("busy", "正在请求通话权限", null)
                    } else {
                        pendingCallPermissionResult = result
                        pendingCallWantsVideo = wantsVideo
                        val needed = mutableListOf(Manifest.permission.RECORD_AUDIO)
                        if (wantsVideo && !cameraGranted) {
                            needed.add(Manifest.permission.CAMERA)
                        }
                        requestPermissions(needed.toTypedArray(), REQUEST_CALL_PERMISSION)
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
                "importGoogleServices" -> {
                    val raw = call.argument<String>("json").orEmpty()
                    val ok = raw.isNotBlank() &&
                        FirebaseBootstrap.saveImportedConfig(this, raw.trim())
                    result.success(ok)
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
        if (channel == null) {
            pendingDeepLink = link
            return
        }
        channel.invokeMethod("openDeepLink", link, object : MethodChannel.Result {
            override fun success(result: Any?) {}
            override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                // Flutter 侧尚未完成初始化时先暂存，等 takeInitialLink 取走。
                pendingDeepLink = link
            }
            override fun notImplemented() {
                pendingDeepLink = link
            }
        })
    }

    // 把系统文件选择器返回的 content URI 复制到应用缓存目录，供自研 MTProto 上传。
    private fun copyPickedUri(uri: Uri): Map<String, Any> {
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
        val dir = File(cacheDir, "picked_files")
        if (!dir.exists()) dir.mkdirs()
        val dest = File(dir, "${System.currentTimeMillis()}_${System.nanoTime()}_$safeName")
        val input = contentResolver.openInputStream(uri)
            ?: throw IllegalStateException("无法打开所选文件")
        input.use { src ->
            dest.outputStream().use { out -> src.copyTo(out) }
        }
        return mapOf(
            "path" to dest.absolutePath,
            "name" to safeName,
            "mime" to mime,
            "size" to dest.length(),
        ) + readMediaMetadata(dest.absolutePath, mime, safeName)
    }

    private fun finishPickFile(uri: Uri, result: MethodChannel.Result) {
        Thread {
            try {
                val payload = copyPickedUri(uri)
                runOnUiThread { result.success(payload) }
            } catch (e: Exception) {
                runOnUiThread {
                    result.error("copy_failed", e.message ?: "无法读取所选文件", null)
                }
            }
        }.start()
    }

    private fun finishPickFiles(uris: List<Uri>, result: MethodChannel.Result) {
        Thread {
            try {
                val payloads = uris.map { copyPickedUri(it) }
                runOnUiThread { result.success(payloads) }
            } catch (e: Exception) {
                runOnUiThread {
                    result.error("copy_failed", e.message ?: "无法读取所选文件", null)
                }
            }
        }.start()
    }

    // 读取视频时长与宽高、音频时长，供 TDLib inputVideo / inputAudio / inputVoiceNote 填写元数据。
    private fun readMediaMetadata(
        path: String,
        mime: String,
        name: String,
    ): Map<String, Any> {
        val lower = name.lowercase()
        val looksVideo = mime.startsWith("video/") ||
            lower.endsWith(".mp4") || lower.endsWith(".mov") || lower.endsWith(".mkv") ||
            lower.endsWith(".webm") || lower.endsWith(".avi") || lower.endsWith(".m4v")
        val looksAudio = !looksVideo && (
            mime.startsWith("audio/") ||
                lower.endsWith(".mp3") || lower.endsWith(".m4a") ||
                lower.endsWith(".wav") || lower.endsWith(".ogg") ||
                lower.endsWith(".opus") || lower.endsWith(".flac") ||
                lower.endsWith(".aac")
            )
        if (!looksVideo && !looksAudio) return emptyMap()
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
            if (looksAudio) {
                return mapOf("duration" to duration)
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

    // 应用内音频播放：MediaPlayer 支持本地音频的播放 · 暂停 · 进度与自动完成回调。
    private fun openAudio(path: String, result: MethodChannel.Result) {
        releaseAudio()
        val file = File(path)
        if (!file.exists()) {
            result.success(false)
            return
        }
        audioPrepared = false
        audioCompleted = false
        audioError = null
        pendingAudioOpen = result
        val player = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            MediaPlayer()
        } else {
            @Suppress("DEPRECATION")
            MediaPlayer()
        }
        audioPlayer = player
        try {
            player.setAudioAttributes(
                android.media.AudioAttributes.Builder()
                    .setUsage(android.media.AudioAttributes.USAGE_MEDIA)
                    .setContentType(android.media.AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build()
            )
            player.setDataSource(path)
            player.setOnPreparedListener {
                if (audioPlayer !== player) return@setOnPreparedListener
                audioPrepared = true
                val cb = pendingAudioOpen
                pendingAudioOpen = null
                cb?.success(true)
            }
            player.setOnCompletionListener {
                if (audioPlayer !== player) return@setOnCompletionListener
                audioCompleted = true
            }
            player.setOnErrorListener { _, what, extra ->
                if (audioPlayer === player) {
                    audioError = "音频播放失败 · $what/$extra"
                    audioPrepared = false
                    val cb = pendingAudioOpen
                    pendingAudioOpen = null
                    cb?.success(false)
                }
                true
            }
            player.prepareAsync()
        } catch (e: Exception) {
            audioError = e.message ?: "无法打开音频文件"
            audioPrepared = false
            val cb = pendingAudioOpen
            pendingAudioOpen = null
            cb?.success(false)
            releaseAudio()
        }
    }

    private fun playAudio(): Boolean {
        val player = audioPlayer
        if (player == null || !audioPrepared) return false
        return try {
            if (!player.isPlaying) {
                if (audioCompleted) {
                    player.seekTo(0)
                    audioCompleted = false
                }
                player.start()
            }
            true
        } catch (e: Exception) {
            audioError = e.message ?: "音频播放失败"
            false
        }
    }

    private fun pauseAudio() {
        val player = audioPlayer
        if (player == null || !audioPrepared) return
        try {
            if (player.isPlaying) player.pause()
        } catch (_: Exception) {
            // 状态切换异常时忽略。
        }
    }

    private fun seekAudio(positionMs: Long) {
        val player = audioPlayer
        if (player == null || !audioPrepared) return
        try {
            val target = positionMs.coerceAtLeast(0L).toInt()
            player.seekTo(target)
            audioCompleted = false
        } catch (_: Exception) {
            // 忽略 seek 失败。
        }
    }

    private fun releaseAudio() {
        val player = audioPlayer
        audioPlayer = null
        audioPrepared = false
        audioCompleted = false
        pendingAudioOpen?.success(false)
        pendingAudioOpen = null
        try {
            player?.stop()
        } catch (_: Exception) {
            // 尚未 prepare 时 stop 可能抛异常。
        }
        try {
            player?.release()
        } catch (_: Exception) {
            // 忽略释放异常。
        }
    }

    // 录制语音消息：首次使用先申请麦克风权限，成功后在应用缓存目录生成 M4A 文件。
    private fun startVoiceRecord(result: MethodChannel.Result) {
        if (voiceRecorder != null) {
            result.error("busy", "已有录音进行中", null)
            return
        }
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            beginVoiceRecord(result)
            return
        }
        if (pendingRecordStartResult != null) {
            result.error("busy", "正在请求麦克风权限", null)
            return
        }
        pendingRecordStartResult = result
        requestPermissions(
            arrayOf(Manifest.permission.RECORD_AUDIO),
            REQUEST_RECORD_AUDIO_PERMISSION,
        )
    }

    private fun beginVoiceRecord(result: MethodChannel.Result) {
        if (voiceRecorder != null) {
            result.error("busy", "已有录音进行中", null)
            return
        }
        val dir = File(cacheDir, "voice_notes")
        if (!dir.exists()) dir.mkdirs()
        val file = File(dir, "voice_${System.currentTimeMillis()}.m4a")
        val recorder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            MediaRecorder(this)
        } else {
            @Suppress("DEPRECATION")
            MediaRecorder()
        }
        try {
            recorder.setAudioSource(MediaRecorder.AudioSource.MIC)
            recorder.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            recorder.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            recorder.setAudioChannels(1)
            recorder.setAudioSamplingRate(44100)
            recorder.setAudioEncodingBitRate(64000)
            recorder.setOutputFile(file.absolutePath)
            recorder.prepare()
            recorder.start()
            voiceRecorder = recorder
            voiceRecordFile = file
            voiceRecordStartedAt = SystemClock.elapsedRealtime()
            result.success(true)
        } catch (e: Exception) {
            try {
                recorder.release()
            } catch (_: Exception) {
                // 忽略释放异常
            }
            try {
                file.delete()
            } catch (_: Exception) {
                // 忽略清理异常
            }
            result.error("record_failed", e.message ?: "无法开始录音", null)
        }
    }

    private fun stopVoiceRecord(result: MethodChannel.Result) {
        val recorder = voiceRecorder
        val file = voiceRecordFile
        if (recorder == null || file == null) {
            result.error("not_recording", "当前没有正在进行的录音", null)
            return
        }
        val elapsed = if (voiceRecordStartedAt > 0L) {
            SystemClock.elapsedRealtime() - voiceRecordStartedAt
        } else {
            0L
        }
        val duration = if (elapsed > 0L) {
            ((elapsed + 500L) / 1000L).toInt().coerceAtLeast(1)
        } else {
            1
        }
        try {
            recorder.stop()
        } catch (e: RuntimeException) {
            clearVoiceRecorder(deleteFile = true)
            result.error("too_short", "录音时间太短，请重试", null)
            return
        }
        clearVoiceRecorder(deleteFile = false)
        if (!file.exists() || file.length() <= 0L) {
            try {
                file.delete()
            } catch (_: Exception) {
                // 忽略清理异常
            }
            result.error("empty", "录音文件生成失败", null)
            return
        }
        result.success(
            mapOf(
                "path" to file.absolutePath,
                "name" to file.name,
                "size" to file.length(),
                "duration" to duration,
                "mime" to "audio/mp4",
            )
        )
    }

    private fun cancelVoiceRecord() {
        val recorder = voiceRecorder
        if (recorder != null) {
            try {
                recorder.stop()
            } catch (_: Exception) {
                // 录音过短或未启动完成时 stop 可能抛异常，仍需清理文件。
            }
        }
        clearVoiceRecorder(deleteFile = true)
    }

    private fun clearVoiceRecorder(deleteFile: Boolean) {
        val recorder = voiceRecorder
        val file = voiceRecordFile
        voiceRecorder = null
        voiceRecordFile = null
        voiceRecordStartedAt = 0L
        try {
            recorder?.release()
        } catch (_: Exception) {
            // 忽略释放异常
        }
        if (deleteFile && file != null) {
            try {
                file.delete()
            } catch (_: Exception) {
                // 忽略清理异常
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
        if (requestCode == REQUEST_PICK_FILES) {
            val pending = pendingPickResult
            pendingPickResult = null
            val uris = mutableListOf<Uri>()
            if (resultCode == RESULT_OK && data != null) {
                val clip = data.clipData
                if (clip != null) {
                    for (i in 0 until clip.itemCount) {
                        clip.getItemAt(i)?.uri?.let { uris.add(it) }
                    }
                } else {
                    data.data?.let { uris.add(it) }
                }
            }
            if (pending != null) {
                if (uris.isNotEmpty()) {
                    finishPickFiles(uris, pending)
                } else {
                    pending.success(emptyList<Map<String, Any>>())
                }
            }
            return
        }
        if (requestCode == REQUEST_BIOMETRIC) {
            val pending = pendingBiometricResult
            pendingBiometricResult = null
            pending?.success(resultCode == RESULT_OK)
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
            return
        }
        if (requestCode == REQUEST_CALL_PERMISSION) {
            val pending = pendingCallPermissionResult
            val wantsVideo = pendingCallWantsVideo
            pendingCallPermissionResult = null
            pendingCallWantsVideo = false
            if (pending == null) return
            val granted = mutableMapOf<String, Boolean>()
            for (i in permissions.indices) {
                granted[permissions[i]] = grantResults.getOrNull(i) == PackageManager.PERMISSION_GRANTED
            }
            val audioOk = granted[Manifest.permission.RECORD_AUDIO]
                ?: (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED)
            val cameraOk = !wantsVideo || (
                granted[Manifest.permission.CAMERA]
                    ?: (ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED)
                )
            if (audioOk && cameraOk) {
                pending.success(true)
            } else if (!audioOk) {
                pending.error("permission_denied", "需要麦克风权限才能通话", null)
            } else {
                pending.error("permission_denied", "需要相机权限才能视频通话", null)
            }
            return
        }
        if (requestCode == REQUEST_RECORD_AUDIO_PERMISSION) {
            val pending = pendingRecordStartResult
            pendingRecordStartResult = null
            if (pending == null) return
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            if (granted) {
                beginVoiceRecord(pending)
            } else {
                pending.error("permission_denied", "需要麦克风权限才能录制语音", null)
            }
        }
    }

    override fun onDestroy() {
        cancelVoiceRecord()
        releaseAudio()
        NagigramFcmBus.listener = null
        super.onDestroy()
    }

    companion object {
        private const val REQUEST_INSTALL_PERMISSION = 9005
        private const val REQUEST_SCAN_QR = 9006
        private const val REQUEST_PICK_FILE = 9007
        private const val REQUEST_NOTIFICATION_PERMISSION = 9008
        private const val REQUEST_RECORD_AUDIO_PERMISSION = 9009
        private const val REQUEST_PICK_FILES = 9010
        private const val REQUEST_CALL_PERMISSION = 9011
        private const val REQUEST_BIOMETRIC = 9012
    }
}