package im.rinagi.telegram_client

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import java.io.File
import kotlin.math.abs

/// Android 通知渠道、权限检查与消息通知构建。
object NagigramNotifications {
    const val CHANNEL_ID = "nagigram_messages"
    const val GROUP_KEY = "im.rinagi.nagigram.messages"
    const val PREFS = "nagigram_fcm"
    const val EXTRA_CHAT_ID = "nagigram_chat_id"
    const val EXTRA_MESSAGE_ID = "nagigram_message_id"

    fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "消息通知",
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = "Nagigram 新消息提醒"
            enableVibration(true)
            enableLights(true)
            lockscreenVisibility = android.app.Notification.VISIBILITY_PRIVATE
        }
        manager.createNotificationChannel(channel)
    }

    fun enabled(context: Context): Boolean {
        return context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getBoolean("notifications_enabled", true)
    }

    fun setEnabled(context: Context, value: Boolean) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .putBoolean("notifications_enabled", value)
            .apply()
    }

    fun canPost(context: Context): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            return ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.POST_NOTIFICATIONS,
            ) == PackageManager.PERMISSION_GRANTED
        }
        return true
    }

    private fun avatarDir(context: Context): File =
        File(context.filesDir, "notif_avatars").apply { if (!exists()) mkdirs() }

    /// Flutter 下载到会话头像后写入应用私有目录，推送进程被杀后仍可直接读取。
    fun cacheAvatar(context: Context, chatId: Long, bytes: ByteArray?): Boolean {
        if (bytes == null || bytes.isEmpty() || bytes.size > 2 * 1024 * 1024) return false
        return try {
            val file = File(avatarDir(context), "$chatId.img")
            val temp = File(file.parentFile, "${file.name}.tmp")
            temp.writeBytes(bytes)
            if (!temp.renameTo(file)) {
                file.writeBytes(bytes)
                temp.delete()
            }
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun loadAvatar(context: Context, chatId: Long?, title: String): Bitmap {
        if (chatId != null && chatId != 0L) {
            val dir = avatarDir(context)
            val candidates = listOf(chatId, abs(chatId), -abs(chatId)).distinct()
            for (id in candidates) {
                val file = File(dir, "$id.img")
                if (!file.exists()) continue
                val bitmap = runCatching { BitmapFactory.decodeFile(file.absolutePath) }.getOrNull()
                if (bitmap != null) {
                    val size = 192
                    return if (bitmap.width == size && bitmap.height == size) {
                        bitmap
                    } else {
                        Bitmap.createScaledBitmap(bitmap, size, size, true).also {
                            if (it !== bitmap) bitmap.recycle()
                        }
                    }
                }
            }
        }
        // 没有缓存头像时按会话名生成首字头像，避免所有通知都退回软件图标。
        return letterAvatar(title)
    }

    private fun letterAvatar(title: String): Bitmap {
        val size = 192
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        val palette = intArrayOf(
            0xFF6D5BD0.toInt(),
            0xFF1F9D8B.toInt(),
            0xFFD05A5A.toInt(),
            0xFF2F7FD1.toInt(),
            0xFFB36B1F.toInt(),
            0xFF7A4FB5.toInt(),
            0xFF2E8B57.toInt(),
            0xFFC2507A.toInt(),
        )
        val name = title.trim()
        val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        val hash = name.fold(0) { acc, ch -> acc * 31 + ch.code }
        paint.color = palette[abs(hash) % palette.size]
        canvas.drawCircle(size / 2f, size / 2f, size / 2f, paint)
        val letter = if (name.isEmpty()) "?" else String(Character.toChars(name.codePointAt(0)))
        paint.color = Color.WHITE
        paint.textAlign = Paint.Align.CENTER
        paint.typeface = Typeface.DEFAULT_BOLD
        paint.textSize = size * 0.46f
        val metrics = paint.fontMetrics
        val baseline = size / 2f - (metrics.ascent + metrics.descent) / 2f
        canvas.drawText(letter, size / 2f, baseline, paint)
        return bitmap
    }

    fun showMessage(
        context: Context,
        title: String,
        body: String,
        chatId: Long?,
        messageId: Long?,
    ) {
        if (!enabled(context) || !canPost(context)) return
        ensureChannel(context)
        val safeTitle = title.trim().ifEmpty { "Nagigram" }
        val safeBody = body.trim().ifEmpty { "收到一条新消息" }
        val notificationId = when {
            chatId != null && chatId != 0L -> (chatId xor (chatId ushr 32)).toInt() and 0x7fffffff
            else -> (System.currentTimeMillis() and 0x7fffffff).toInt()
        }.let { if (it == 0) 1 else it }

        val intent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            if (chatId != null) putExtra(EXTRA_CHAT_ID, chatId)
            if (messageId != null) putExtra(EXTRA_MESSAGE_ID, messageId)
        }
        val pendingIntent = PendingIntent.getActivity(
            context,
            notificationId,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setLargeIcon(loadAvatar(context, chatId, safeTitle))
            .setContentTitle(safeTitle)
            .setContentText(safeBody)
            .setStyle(NotificationCompat.BigTextStyle().bigText(safeBody))
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)
            .setGroup(GROUP_KEY)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            builder.setDefaults(NotificationCompat.DEFAULT_ALL)
        }
        try {
            NotificationManagerCompat.from(context).notify(notificationId, builder.build())
        } catch (_: SecurityException) {
            // 权限在检查后被撤销时静默忽略，避免推送服务崩溃。
        }
    }
}