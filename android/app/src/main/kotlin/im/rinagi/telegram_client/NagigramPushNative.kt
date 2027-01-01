package im.rinagi.telegram_client

import android.content.Context
import org.json.JSONObject

/// 从 FCM data 解析出的本地通知内容（字段由 Rust 推送解析器填充）。
data class TelegramPushContent(
    val title: String,
    val body: String,
    val chatId: Long?,
    val messageId: Long?,
)

/// Android 推送系统桥接：只负责 SharedPreferences 存取、FCM data 序列化与读取通知字段；
/// 推送密钥生成、MTProto AES-IGE 解密与 Telegram 推送文案解析全部在 Rust。
object NagigramPushNative {
    private const val KEY_PUSH_SECRET_HEX = "push_auth_key_hex"

    init {
        System.loadLibrary("telegram_core")
    }

    @JvmStatic
    private external fun randomPushSecretHex(): String?

    @JvmStatic
    private external fun decodeAndParsePush(rawJson: String, secretHex: String): String?

    fun getOrCreateSecretHex(context: Context): String {
        try {
            val prefs = context.getSharedPreferences(NagigramNotifications.PREFS, Context.MODE_PRIVATE)
            val existing = prefs.getString(KEY_PUSH_SECRET_HEX, null)?.trim()?.lowercase().orEmpty()
            if (existing.length == 512 && existing.all { it in '0'..'9' || it in 'a'..'f' }) {
                return existing
            }
            val hex = randomPushSecretHex()?.trim()?.lowercase().orEmpty()
            if (hex.length != 512) return ""
            // 用 commit 确保紧接着 registerDevice 前一定落盘，FCM 进程也能立刻读到同一把 key。
            prefs.edit().putString(KEY_PUSH_SECRET_HEX, hex).commit()
            return hex
        } catch (t: Throwable) {
            CrashLogger.log(context, "push_secret", t)
            return ""
        }
    }

    fun decodeAndParse(
        context: Context,
        raw: Map<String, String>,
        secretHex: String?,
    ): TelegramPushContent? {
        return try {
            val rawJson = JSONObject().apply {
                for ((key, value) in raw) put(key, value)
            }.toString()
            val out = decodeAndParsePush(rawJson, secretHex.orEmpty()) ?: return null
            val obj = runCatching { JSONObject(out) }.getOrNull() ?: return null
            TelegramPushContent(
                title = obj.optString("title"),
                body = obj.optString("body"),
                chatId = if (obj.isNull("chatId")) null else obj.optLong("chatId"),
                messageId = if (obj.isNull("messageId")) null else obj.optLong("messageId"),
            )
        } catch (t: Throwable) {
            CrashLogger.log(context, "push_decode", t)
            null
        }
    }
}
