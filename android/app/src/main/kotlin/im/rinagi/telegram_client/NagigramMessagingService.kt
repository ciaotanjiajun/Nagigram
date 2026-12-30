package im.rinagi.telegram_client

import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

/// 接收 FCM 推送：Telegram 下发的是 loc_key / loc_args / custom 数据负载，
/// 需要先在本地解析成具体发送者与会话内容，再展示通知。
class NagigramMessagingService : FirebaseMessagingService() {
    override fun onNewToken(token: String) {
        super.onNewToken(token)
        if (token.isBlank()) return
        getSharedPreferences(NagigramNotifications.PREFS, MODE_PRIVATE)
            .edit()
            .putString("fcm_token", token)
            .apply()
        NagigramFcmBus.publishToken(token)
    }

    override fun onMessageReceived(message: RemoteMessage) {
        super.onMessageReceived(message)
        val data = message.data
        if (data["is_silent"] == "1") return
        val parsed = TelegramPushParser.parse(data) ?: return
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
    }
}