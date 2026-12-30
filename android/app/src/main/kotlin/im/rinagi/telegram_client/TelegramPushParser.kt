package im.rinagi.telegram_client

import org.json.JSONArray
import org.json.JSONObject

/// 从 FCM data 解析出的本地通知内容。
data class TelegramPushContent(
    val title: String,
    val body: String,
    val chatId: Long?,
    val messageId: Long?,
)

/// Telegram 推送负载解析：服务端下发的是 loc_key / loc_args / custom，而不是现成的标题正文。
/// 参考 https://core.telegram.org/api/push-updates 。
object TelegramPushParser {
    private val ignoredKeys = setOf(
        "READ_HISTORY",
        "READ_REACTION",
        "READ_STORIES",
        "MESSAGE_DELETED",
        "STORY_DELETED",
        "GEO_LIVE_PENDING",
        "MESSAGE_MUTED",
        "SESSION_REVOKE",
        "DC_UPDATE",
    )

    fun parse(data: Map<String, String>): TelegramPushContent? {
        val locKey = data["loc_key"]?.trim()?.uppercase().orEmpty()
        val args = parseArgs(data["loc_args"])
        val custom = parseObject(data["custom"])
        val directMessage = data["message"]?.trim().orEmpty()

        if (locKey.isNotEmpty()) {
            if (locKey in ignoredKeys) return null
            val content = formatLocKey(locKey, args, directMessage)
            if (content != null) {
                return content.copy(
                    title = content.title.ifBlank { "Nagigram" },
                    body = content.body.ifBlank { "收到一条新消息" },
                    chatId = resolveChatId(data, custom),
                    messageId = resolveMessageId(data, custom),
                )
            }
        }

        // 兼容非 Telegram 标准负载或未来服务端直接下发文本的情况。
        val title = firstNonBlank(
            data["sender_name"],
            data["author_name"],
            data["from_name"],
            data["chat_title"],
            directMessage,
            "Nagigram",
        )
        val body = firstNonBlank(
            data["text"],
            data["body"],
            data["message"],
            if (data["has_photo"] == "1") "收到一张图片" else "",
            "收到一条新消息",
        )
        return TelegramPushContent(
            title = title,
            body = body,
            chatId = resolveChatId(data, custom),
            messageId = resolveMessageId(data, custom),
        )
    }

    private fun formatLocKey(
        rawKey: String,
        args: List<String>,
        directMessage: String,
    ): TelegramPushContent? {
        // 兼容两种写法：CHAT_MESSAGE_TEXT 与 chat-message-text。
        val key = rawKey.replace('-', '_')
        return when {
            key == "MESSAGE_ANNOUNCEMENT" -> TelegramPushContent(
                title = "Nagigram",
                body = directMessage.ifBlank { "收到一条新消息" },
                chatId = null,
                messageId = null,
            )
            key.startsWith("CHAT_MESSAGE_") -> formatChatMessage(key.removePrefix("CHAT_MESSAGE_"), args)
            key.startsWith("CHANNEL_MESSAGE_") -> formatChannelMessage(key.removePrefix("CHANNEL_MESSAGE_"), args)
            key.startsWith("MESSAGE_") -> formatPrivateMessage(key.removePrefix("MESSAGE_"), args)
            key.startsWith("AUTH_") -> formatAuth(key, args)
            key == "PHONE_CALL_REQUEST" || key == "CONF_CALL_REQUEST" -> TelegramPushContent(
                firstNonBlank(args.getOrNull(0), "Nagigram"), "正在呼叫你", null, null,
            )
            key == "PHONE_CALL_MISSED" || key == "CONF_CALL_MISSED" -> TelegramPushContent(
                firstNonBlank(args.getOrNull(0), "Nagigram"), "未接来电", null, null,
            )
            key == "ENCRYPTED_MESSAGE" || key.startsWith("ENCRYPTION_") -> TelegramPushContent(
                "私密会话", "收到一条新消息", null, null,
            )
            else -> {
                // 未知类型尽量利用可读的 loc_args，避免退回通用文案。
                val first = args.getOrNull(0)?.trim().orEmpty()
                val second = args.getOrNull(1)?.trim().orEmpty()
                if (first.isNotEmpty()) {
                    TelegramPushContent(first, second.ifBlank { "收到一条新消息" }, null, null)
                } else {
                    null
                }
            }
        }
    }

    private fun formatAuth(key: String, args: List<String>): TelegramPushContent {
        val device = args.getOrNull(0)?.trim().orEmpty()
        val location = args.getOrNull(1)?.trim().orEmpty()
        val body = when {
            key == "AUTH_REGION" && device.isNotEmpty() && location.isNotEmpty() -> "新登录设备：$device，位置：$location"
            device.isNotEmpty() -> "新登录设备：$device"
            else -> "账号有新的登录"
        }
        return TelegramPushContent("新设备登录", body, null, null)
    }

    private fun formatPrivateMessage(suffix: String, args: List<String>): TelegramPushContent {
        val author = args.getOrNull(0)?.trim().orEmpty()
        val title = author.ifBlank { "Nagigram" }
        val body = when (suffix) {
            "TEXT" -> args.getOrNull(1)?.trim().orEmpty()
            "NOTEXT" -> "发送了一条消息"
            "PHOTO" -> "发送了图片"
            "PHOTOS" -> countText(args, "发送了", "张图片")
            "VIDEO" -> "发送了视频"
            "VIDEOS" -> countText(args, "发送了", "个视频")
            "VIDEO_SECRET" -> "发送了阅后即焚视频"
            "PHOTO_SECRET" -> "发送了阅后即焚照片"
            "ROUND" -> "发送了视频消息"
            "AUDIO" -> "发送了语音消息"
            "DOC" -> "发送了文件"
            "DOCS" -> countText(args, "发送了", "个文件")
            "GIF" -> "发送了 GIF"
            "STICKER" -> "发送了表情贴纸"
            "GEO" -> "发送了位置"
            "GEOLIVE" -> "分享了实时位置"
            "CONTACT" -> "分享了联系人 ${args.getOrNull(1).orEmpty().trim()}".trim()
            "FWDS" -> countText(args, "转发了", "条消息")
            "POLL" -> "发送了投票 ${args.getOrNull(1).orEmpty().trim()}".trim()
            "QUIZ" -> "发送了测验 ${args.getOrNull(1).orEmpty().trim()}".trim()
            "GAME" -> "邀请你玩游戏 ${args.getOrNull(1).orEmpty().trim()}".trim()
            "PLAYLIST" -> countText(args, "发送了", "个音频文件")
            "STORY" -> "分享了故事"
            "STORY_MENTION" -> "在故事中提到了你"
            "TODO" -> "发送了清单 ${args.getOrNull(1).orEmpty().trim()}".trim()
            "SCREENSHOT" -> "截取了一张屏幕截图"
            "SAME_WALLPAPER" -> "更换了聊天壁纸"
            "INVOICE" -> "发送了账单 ${args.getOrNull(1).orEmpty().trim()}".trim()
            "PAID_MEDIA" -> "发送了付费内容"
            "GIVEAWAY" -> "发送了一次抽奖"
            "GIVEAWAY_STARS" -> "发送了一次 Stars 抽奖"
            "STARGIFT" -> "送了你一份礼物"
            "STARGIFT_UPGRADE" -> "升级了你的礼物"
            "STARGIFT_UNPACK_UPGRADE" -> "拆开了你参与升级的礼物"
            "UNIQUE_STARGIFT" -> "转赠了一份礼物"
            "GIFTCODE" -> "发送了礼品码"
            "RECURRING_PAY" -> "自动续费扣款"
            else -> if (suffix.contains("TEXT")) args.getOrNull(1)?.trim().orEmpty() else "收到一条新消息"
        }
        return TelegramPushContent(title, body.ifBlank { "收到一条新消息" }, null, null)
    }

    private fun formatChatMessage(suffix: String, args: List<String>): TelegramPushContent {
        val author = args.getOrNull(0)?.trim().orEmpty()
        val groupName = args.getOrNull(1)?.trim().orEmpty().ifBlank { author }
        val who = author.ifBlank { "有人" }
        val body = when (suffix) {
            "TEXT" -> "$who: ${args.getOrNull(2)?.trim().orEmpty()}".trimEnd(':', ' ')
            "NOTEXT" -> "$who 发送了一条消息"
            "PHOTO" -> "$who 发送了图片"
            "PHOTOS" -> "$who 发送了 ${args.getOrNull(2).orEmpty().trim()} 张图片"
            "VIDEO" -> "$who 发送了视频"
            "VIDEOS" -> "$who 发送了 ${args.getOrNull(2).orEmpty().trim()} 个视频"
            "ROUND" -> "$who 发送了视频消息"
            "AUDIO" -> "$who 发送了语音消息"
            "DOC" -> "$who 发送了文件"
            "DOCS" -> "$who 发送了 ${args.getOrNull(2).orEmpty().trim()} 个文件"
            "GIF" -> "$who 发送了 GIF"
            "STICKER" -> "$who 发送了表情贴纸"
            "GEO" -> "$who 发送了位置"
            "GEOLIVE" -> "$who 分享了实时位置"
            "CONTACT" -> "$who 分享了联系人 ${args.getOrNull(2).orEmpty().trim()}".trim()
            "FWDS" -> "$who 转发了 ${args.getOrNull(2).orEmpty().trim()} 条消息"
            "POLL" -> "$who 发送了投票 ${args.getOrNull(2).orEmpty().trim()}".trim()
            "QUIZ" -> "$who 发送了测验 ${args.getOrNull(2).orEmpty().trim()}".trim()
            "GAME" -> "$who 邀请群组一起玩 ${args.getOrNull(2).orEmpty().trim()}".trim()
            "PLAYLIST" -> "$who 发送了 ${args.getOrNull(2).orEmpty().trim()} 个音频文件"
            "STORY" -> "$who 分享了故事"
            "TODO" -> "$who 发送了清单 ${args.getOrNull(2).orEmpty().trim()}".trim()
            "TODO_APPEND" -> "$who 添加了 ${args.getOrNull(2).orEmpty().trim()} 项任务"
            "TODO_DONE" -> "$who 勾选了 ${args.getOrNull(2).orEmpty().trim()} 项任务"
            "INVOICE" -> "$who 发送了账单 ${args.getOrNull(2).orEmpty().trim()}".trim()
            "PAID_MEDIA" -> "$who 发布了付费内容"
            "GIVEAWAY" -> "$who 发起了抽奖"
            "GIVEAWAY_STARS" -> "$who 发起了 Stars 抽奖"
            else -> if (suffix.contains("TEXT") && args.size >= 3) "$who: ${args[2].trim()}" else "$who 发送了一条新消息"
        }
        return TelegramPushContent(groupName.ifBlank { "群组" }, body, null, null)
    }

    private fun formatChannelMessage(suffix: String, args: List<String>): TelegramPushContent {
        val channelName = args.getOrNull(0)?.trim().orEmpty().ifBlank { "频道" }
        val body = when (suffix) {
            "TEXT" -> args.getOrNull(1)?.trim().orEmpty()
            "NOTEXT" -> "发布了一条消息"
            "PHOTO" -> "发布了图片"
            "PHOTOS" -> "发布了 ${args.getOrNull(1).orEmpty().trim()} 张图片"
            "VIDEO" -> "发布了视频"
            "VIDEOS" -> "发布了 ${args.getOrNull(1).orEmpty().trim()} 个视频"
            "ROUND" -> "发布了视频消息"
            "AUDIO" -> "发布了语音消息"
            "DOC" -> "发布了文件"
            "DOCS" -> "发布了 ${args.getOrNull(1).orEmpty().trim()} 个文件"
            "GIF" -> "发布了 GIF"
            "STICKER" -> "发布了表情贴纸"
            "GEO" -> "发布了位置"
            "GEOLIVE" -> "分享了实时位置"
            "CONTACT" -> "发布了联系人 ${args.getOrNull(1).orEmpty().trim()}".trim()
            "FWDS" -> "转发了 ${args.getOrNull(1).orEmpty().trim()} 条消息"
            "POLL" -> "发布了投票 ${args.getOrNull(1).orEmpty().trim()}".trim()
            "QUIZ" -> "发布了测验 ${args.getOrNull(1).orEmpty().trim()}".trim()
            "GAME" -> "邀请你玩游戏 ${args.getOrNull(1).orEmpty().trim()}".trim()
            "PLAYLIST" -> "发布了 ${args.getOrNull(1).orEmpty().trim()} 个音频文件"
            "MUSIC" -> "发布了音频"
            "STORY" -> "分享了故事"
            "TODO" -> "发布了清单 ${args.getOrNull(1).orEmpty().trim()}".trim()
            "TODO_APPEND" -> "添加了 ${args.getOrNull(1).orEmpty().trim()} 项任务"
            "TODO_DONE" -> "勾选了 ${args.getOrNull(1).orEmpty().trim()} 项任务"
            "PAID_MEDIA" -> "发布了付费内容"
            "GIVEAWAY" -> "发布了抽奖"
            "GIVEAWAY_STARS" -> "发布了 Stars 抽奖"
            else -> if (suffix.contains("TEXT") && args.size >= 2) args[1].trim() else "发布了一条新消息"
        }
        return TelegramPushContent(channelName, body.ifBlank { "收到一条新消息" }, null, null)
    }

    private fun countText(args: List<String>, prefix: String, unit: String): String {
        val n = args.getOrNull(2)?.trim().orEmpty()
        return if (n.isBlank()) prefix.trimEnd() else "$prefix $n $unit"
    }

    private fun parseArgs(raw: String?): List<String> {
        val text = raw?.trim().orEmpty()
        if (text.isEmpty()) return emptyList()
        if (text.startsWith("[")) {
            try {
                val arr = JSONArray(text)
                val out = ArrayList<String>(arr.length())
                for (i in 0 until arr.length()) {
                    out.add(arr.optString(i, ""))
                }
                return out
            } catch (_: Exception) {
            }
        }
        // 少数实现用换行或竖线传参数。
        return text.split('\n', '\u0000').map { it.trim() }.filter { it.isNotEmpty() }
    }

    private fun parseObject(raw: String?): JSONObject? {
        val text = raw?.trim().orEmpty()
        if (!text.startsWith("{")) return null
        return try {
            JSONObject(text)
        } catch (_: Exception) {
            null
        }
    }

    private fun resolveChatId(data: Map<String, String>, custom: JSONObject?): Long? {
        val channelId = longValue(data, custom, "channel_id")
        if (channelId != null && channelId != 0L) {
            // 与客户端会话 id 对齐：频道/超级群使用 -100... 形式。
            return -1_000_000_000_000L - channelId
        }
        val chatId = longValue(data, custom, "chat_id")
        if (chatId != null && chatId != 0L) return if (chatId > 0) -chatId else chatId
        val fromId = longValue(data, custom, "from_id")
        if (fromId != null && fromId != 0L) return fromId
        return null
    }

    private fun resolveMessageId(data: Map<String, String>, custom: JSONObject?): Long? {
        return longValue(data, custom, "msg_id")
            ?: longValue(data, custom, "message_id")
            ?: longValue(data, custom, "messageId")
    }

    private fun longValue(data: Map<String, String>, custom: JSONObject?, key: String): Long? {
        data[key]?.trim()?.toLongOrNull()?.let { return it }
        if (custom != null && custom.has(key)) {
            val raw = custom.opt(key)
            if (raw is Number) return raw.toLong()
            val text = custom.optString(key, "").trim()
            if (text.isNotEmpty()) return text.toLongOrNull()
        }
        return null
    }

    private fun firstNonBlank(vararg values: String?): String {
        for (v in values) {
            val s = v?.trim().orEmpty()
            if (s.isNotEmpty()) return s
        }
        return ""
    }
}