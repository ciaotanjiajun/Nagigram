package im.rinagi.telegram_client

import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

/// 接收 FCM 推送：解密、静默判断与 Telegram 文案解析均调用 Rust 核心，
/// 这里只做 Android 系统回调与通知桥接。
class NagigramMessagingService : FirebaseMessagingService() {
    override fun onNewToken(token: String) {
        try {
            super.onNewToken(token)
            if (token.isBlank()) return
            getSharedPreferences(NagigramNotifications.PREFS, MODE_PRIVATE)
                .edit()
                .putString("fcm_token", token)
                .apply()
            NagigramFcmBus.publishToken(token)
        } catch (t: Throwable) {
            CrashLogger.log(applicationContext, "fcm_token", t)
        }
    }

    override fun onMessageReceived(message: RemoteMessage) {
        try {
            super.onMessageReceived(message)
            val prefs = getSharedPreferences(NagigramNotifications.PREFS, MODE_PRIVATE)
            val parsed = NagigramPushNative.decodeAndParse(
                applicationContext,
                message.data,
                prefs.getString("push_auth_key_hex", null),
            ) ?: return
            val title = parsed.title.ifBlank {
                message.notification?.title?.trim().orEmpty().ifBlank { "Nagigram" }
            }
            val body = parsed.body.ifBlank {
                message.notification?.body?.trim().orEmpty().ifBlank { "收到一条新消息" }
            }
            NagigramNotifications.showMessage(
                applicationContext,
                title,
                body,
                parsed.chatId,
                parsed.messageId,
            )
        } catch (t: Throwable) {
            CrashLogger.log(applicationContext, "fcm_message", t)
        }
    }
}
