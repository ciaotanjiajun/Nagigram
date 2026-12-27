package im.rinagi.telegram_client

import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

/// 接收 FCM 推送：静默数据推送会在前台/后台本地展示通知；系统自动展示的通知点击后同样带会话参数。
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
        val title = message.notification?.title
            ?: data["sender_name"]
            ?: data["author_name"]
            ?: data["from_name"]
            ?: data["chat_title"]
            ?: "Nagigram"
        val body = message.notification?.body
            ?: data["text"]
            ?: data["body"]
            ?: data["message"]
            ?: if (data["has_photo"] == "1") "收到一张图片" else "收到一条新消息"
        val chatId = (data["chat_id"] ?: data["chatId"])?.trim()?.toLongOrNull()
        val messageId = (data["message_id"] ?: data["messageId"])?.trim()?.toLongOrNull()
        NagigramNotifications.showMessage(
            applicationContext,
            title,
            body,
            chatId,
            messageId,
        )
    }
}