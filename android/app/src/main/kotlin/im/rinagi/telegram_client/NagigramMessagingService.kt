package im.rinagi.telegram_client

import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import org.json.JSONArray
import org.json.JSONObject

/// 接收 FCM 推送：Telegram 加密推送下发单字段 `p`，解密后得到
/// loc_key / loc_args / custom；兼容未加密的明文字段负载。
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
        val raw = message.data
        val prefs = getSharedPreferences(NagigramNotifications.PREFS, MODE_PRIVATE)
        val data = decodePayload(raw, prefs.getString("push_auth_key_hex", null))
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

    private fun decodePayload(raw: Map<String, String>, secretHex: String?): Map<String, String> {
        val encrypted = raw["p"]?.trim().orEmpty()
        if (encrypted.isNotEmpty() && !secretHex.isNullOrBlank()) {
            val json = NagigramPushCrypto.decryptPayload(secretHex, encrypted)
            if (json != null) {
                val obj = runCatching { JSONObject(json) }.getOrNull()
                if (obj != null) return jsonObjectToMap(obj)
            }
        }
        // 兼容未加密的 data 字段，以及把整份 JSON 塞进 data 字段的实现。
        if (!raw.containsKey("loc_key") && !raw.containsKey("loc_args")) {
            val wrapped = raw["data"]?.trim().orEmpty()
            if (wrapped.startsWith("{")) {
                val obj = runCatching { JSONObject(wrapped) }.getOrNull()
                if (obj != null) return jsonObjectToMap(obj)
            }
        }
        return raw
    }

    private fun jsonObjectToMap(obj: JSONObject): Map<String, String> {
        val out = HashMap<String, String>()
        val keys = obj.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            when (val value = obj.opt(key)) {
                null, JSONObject.NULL -> {}
                is JSONObject, is JSONArray -> out[key] = value.toString()
                is Boolean -> out[key] = if (value) "1" else "0"
                else -> out[key] = value.toString()
            }
        }
        return out
    }
}