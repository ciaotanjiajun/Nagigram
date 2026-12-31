//! Telegram 推送负载处理：全部业务逻辑位于 Rust，Kotlin 只负责 Android FCM 回调与通知桥接。
//!
//! - 推送密钥生成：256 字节随机数转 hex
//! - 加密推送解密：MTProto 2.0 AES-IGE 负载（单字段 `p`）
//! - 推送文案解析：loc_key / loc_args / custom → 标题、正文、会话与消息 id

use crate::json::{parse_json, Json};
use crate::mtproto::crypto::{aes_ige_decrypt, random_bytes, sha1, sha256_many};
use std::collections::HashMap;

/// 解析后的本地通知内容。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PushContent {
    pub title: String,
    pub body: String,
    pub chat_id: Option<i64>,
    pub message_id: Option<i64>,
}

impl PushContent {
    fn plain(title: impl Into<String>, body: impl Into<String>) -> Self {
        Self {
            title: title.into(),
            body: body.into(),
            chat_id: None,
            message_id: None,
        }
    }
}

/// 生成 Android 加密推送使用的随机 push auth key（256 字节，小写 hex）。
pub fn random_secret_hex() -> String {
    to_hex(&random_bytes(256))
}

fn to_hex(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        use std::fmt::Write as _;
        let _ = write!(&mut out, "{b:02x}");
    }
    out
}

fn hex_to_bytes(hex: &str) -> Vec<u8> {
    let bytes = hex.as_bytes();
    if bytes.len() % 2 != 0 {
        return Vec::new();
    }
    let mut out = Vec::with_capacity(bytes.len() / 2);
    for pair in bytes.chunks_exact(2) {
        let Some(hi) = hex_digit(pair[0]) else {
            return Vec::new();
        };
        let Some(lo) = hex_digit(pair[1]) else {
            return Vec::new();
        };
        out.push((hi << 4) | lo);
    }
    out
}

fn hex_digit(c: u8) -> Option<u8> {
    match c {
        b'0'..=b'9' => Some(c - b'0'),
        b'a'..=b'f' => Some(c - b'a' + 10),
        b'A'..=b'F' => Some(c - b'A' + 10),
        _ => None,
    }
}

fn base64_value(c: u8) -> Option<u8> {
    match c {
        b'A'..=b'Z' => Some(c - b'A'),
        b'a'..=b'z' => Some(c - b'a' + 26),
        b'0'..=b'9' => Some(c - b'0' + 52),
        b'-' | b'+' => Some(62),
        b'_' | b'/' => Some(63),
        _ => None,
    }
}

fn decode_base64_url(text: &str) -> Option<Vec<u8>> {
    let trimmed = text.trim();
    let mut out = Vec::with_capacity(trimmed.len() * 3 / 4);
    let mut buf = 0u32;
    let mut bits = 0u32;
    let mut saw_padding = false;
    for &c in trimmed.as_bytes() {
        if c == b'=' {
            saw_padding = true;
            continue;
        }
        if saw_padding {
            return None;
        }
        let v = base64_value(c)?;
        buf = (buf << 6) | v as u32;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push((buf >> bits) as u8);
            buf &= (1 << bits) - 1;
        }
    }
    if bits >= 6 {
        return None;
    }
    if bits > 0 && buf != 0 {
        return None;
    }
    Some(out)
}

#[cfg(test)]
fn base64_url_encode_nopad(data: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    let mut out = String::with_capacity((data.len() * 4 + 2) / 3);
    for chunk in data.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = chunk.get(1).copied().unwrap_or(0) as u32;
        let b2 = chunk.get(2).copied().unwrap_or(0) as u32;
        let n = (b0 << 16) | (b1 << 8) | b2;
        out.push(TABLE[((n >> 18) & 63) as usize] as char);
        out.push(TABLE[((n >> 12) & 63) as usize] as char);
        if chunk.len() > 1 {
            out.push(TABLE[((n >> 6) & 63) as usize] as char);
        }
        if chunk.len() > 2 {
            out.push(TABLE[(n & 63) as usize] as char);
        }
    }
    out
}

/// MTProto 2.0 加密推送解密：校验 auth_key_id 与 message_key 后返回明文 JSON 文本。
pub fn decrypt_payload(secret_hex: &str, payload: &str) -> Option<String> {
    let auth_key = hex_to_bytes(secret_hex.trim());
    if auth_key.len() != 256 {
        return None;
    }
    let raw = decode_base64_url(payload)?;
    if raw.len() < 40 || (raw.len() - 24) % 16 != 0 {
        return None;
    }

    let auth_key_id = sha1(&auth_key);
    if raw[0..8] != auth_key_id[12..20] {
        return None;
    }
    let message_key = &raw[8..24];
    let mut encrypted = raw[24..].to_vec();

    let a = sha256_many(&[message_key, &auth_key[8..44]]);
    let b = sha256_many(&[&auth_key[48..84], message_key]);
    let mut aes_key = [0u8; 32];
    aes_key[0..8].copy_from_slice(&a[0..8]);
    aes_key[8..24].copy_from_slice(&b[8..24]);
    aes_key[24..32].copy_from_slice(&a[24..32]);
    let mut aes_iv = [0u8; 32];
    aes_iv[0..8].copy_from_slice(&b[0..8]);
    aes_iv[8..24].copy_from_slice(&a[8..24]);
    aes_iv[24..32].copy_from_slice(&b[24..32]);
    aes_ige_decrypt(&mut encrypted, &aes_key, &aes_iv);

    let full_hash = sha256_many(&[&auth_key[96..128], &encrypted]);
    if message_key != &full_hash[8..24] {
        return None;
    }
    if encrypted.len() < 4 {
        return None;
    }
    let len = u32::from_le_bytes([encrypted[0], encrypted[1], encrypted[2], encrypted[3]]) as usize;
    if len == 0 || 4 + len > encrypted.len() {
        return None;
    }
    Some(String::from_utf8_lossy(&encrypted[4..4 + len]).into_owned())
}

fn json_to_string_value(v: &Json) -> Option<String> {
    match v {
        Json::Null => None,
        Json::Bool(b) => Some(if *b { "1".to_string() } else { "0".to_string() }),
        Json::Int(n) => Some(n.to_string()),
        Json::Float(f) => Some(format_float(*f)),
        Json::Str(s) => Some(s.clone()),
        Json::Arr(_) | Json::Obj(_) => Some(v.to_json_string()),
    }
}

fn format_float(f: f64) -> String {
    if !f.is_finite() {
        return "0".to_string();
    }
    if f.fract() == 0.0 && f >= i64::MIN as f64 && f <= i64::MAX as f64 {
        format!("{}", f as i64)
    } else {
        format!("{f}")
    }
}

fn map_from_json_str(s: &str) -> Option<HashMap<String, String>> {
    let v = parse_json(s).ok()?;
    let fields = v.as_obj()?;
    let mut out = HashMap::new();
    for (k, val) in fields {
        if let Some(sv) = json_to_string_value(val) {
            out.insert(k.clone(), sv);
        }
    }
    Some(out)
}

/// 解密或兼容明文 FCM data，返回规范化字符串映射。
pub fn decode_data(raw_json: &str, secret_hex: &str) -> HashMap<String, String> {
    let raw = map_from_json_str(raw_json).unwrap_or_default();
    let encrypted = raw.get("p").map(|s| s.trim()).unwrap_or("");
    let secret = secret_hex.trim();
    if !encrypted.is_empty() && !secret.is_empty() {
        if let Some(text) = decrypt_payload(secret, encrypted) {
            if let Some(map) = map_from_json_str(&text) {
                return map;
            }
        }
    }
    if !raw.contains_key("loc_key") && !raw.contains_key("loc_args") {
        if let Some(wrapped) = raw.get("data") {
            let w = wrapped.trim();
            if w.starts_with('{') {
                if let Some(map) = map_from_json_str(w) {
                    return map;
                }
            }
        }
    }
    raw
}

/// Android FCM 回调入口：解密 + 解析为通知内容；静默消息或应忽略的推送返回 `None`。
pub fn decode_and_parse(raw_json: &str, secret_hex: &str) -> Option<PushContent> {
    let data = decode_data(raw_json, secret_hex);
    if data.get("is_silent").map(|s| s.trim()) == Some("1") {
        return None;
    }
    parse_push(&data)
}

const IGNORED_KEYS: &[&str] = &[
    "READ_HISTORY",
    "READ_REACTION",
    "READ_STORIES",
    "MESSAGE_DELETED",
    "STORY_DELETED",
    "GEO_LIVE_PENDING",
    "MESSAGE_MUTED",
    "SESSION_REVOKE",
    "DC_UPDATE",
];

/// 解析 Telegram 推送负载为通知标题与正文。
pub fn parse_push(data: &HashMap<String, String>) -> Option<PushContent> {
    let loc_key = data
        .get("loc_key")
        .map(|s| s.trim().to_uppercase())
        .unwrap_or_default();
    let args = parse_args(data.get("loc_args").map(|s| s.as_str()));
    let custom = parse_object(data.get("custom").map(|s| s.as_str()));
    let direct_message = data.get("message").map(|s| s.trim()).unwrap_or("");

    if !loc_key.is_empty() {
        if IGNORED_KEYS.contains(&loc_key.as_str()) {
            return None;
        }
        if let Some(mut content) = format_loc_key(&loc_key, &args, direct_message) {
            content.title = if_blank(content.title, "Nagigram");
            content.body = if_blank(content.body, "收到一条新消息");
            content.chat_id = resolve_chat_id(data, custom.as_ref());
            content.message_id = resolve_message_id(data, custom.as_ref());
            return Some(content);
        }
    }

    let title = first_non_blank(&[
        data.get("sender_name").map(|s| s.as_str()),
        data.get("author_name").map(|s| s.as_str()),
        data.get("from_name").map(|s| s.as_str()),
        data.get("chat_title").map(|s| s.as_str()),
        Some(direct_message),
        Some("Nagigram"),
    ]);
    let photo_body = if data.get("has_photo").map(|s| s.as_str()) == Some("1") {
        "收到一张图片"
    } else {
        ""
    };
    let body = first_non_blank(&[
        data.get("text").map(|s| s.as_str()),
        data.get("body").map(|s| s.as_str()),
        data.get("message").map(|s| s.as_str()),
        Some(photo_body),
        Some("收到一条新消息"),
    ]);
    Some(PushContent {
        title,
        body,
        chat_id: resolve_chat_id(data, custom.as_ref()),
        message_id: resolve_message_id(data, custom.as_ref()),
    })
}

fn if_blank(s: String, default: &str) -> String {
    if s.trim().is_empty() {
        default.to_string()
    } else {
        s
    }
}

fn format_loc_key(raw_key: &str, args: &[String], direct_message: &str) -> Option<PushContent> {
    let key = raw_key.replace('-', "_");
    if key == "MESSAGE_ANNOUNCEMENT" {
        let body = if direct_message.trim().is_empty() {
            "收到一条新消息".to_string()
        } else {
            direct_message.to_string()
        };
        return Some(PushContent::plain("Nagigram", body));
    }
    if let Some(suffix) = key.strip_prefix("CHAT_MESSAGE_") {
        return Some(format_chat_message(suffix, args));
    }
    if let Some(suffix) = key.strip_prefix("CHANNEL_MESSAGE_") {
        return Some(format_channel_message(suffix, args));
    }
    if let Some(suffix) = key.strip_prefix("MESSAGE_") {
        return Some(format_private_message(suffix, args));
    }
    if key.starts_with("AUTH_") {
        return Some(format_auth(&key, args));
    }
    match key.as_str() {
        "PHONE_CALL_REQUEST" | "CONF_CALL_REQUEST" => {
            let title = non_empty_or(args.get(0), "Nagigram");
            Some(PushContent::plain(title, "正在呼叫你"))
        }
        "PHONE_CALL_MISSED" | "CONF_CALL_MISSED" => {
            let title = non_empty_or(args.get(0), "Nagigram");
            Some(PushContent::plain(title, "未接来电"))
        }
        "ENCRYPTED_MESSAGE" => Some(PushContent::plain("私密会话", "收到一条新消息")),
        _ if key.starts_with("ENCRYPTION_") => {
            Some(PushContent::plain("私密会话", "收到一条新消息"))
        }
        _ => {
            let first = args.get(0).map(|s| s.trim()).unwrap_or("");
            let second = args.get(1).map(|s| s.trim()).unwrap_or("");
            if !first.is_empty() {
                let body = if second.is_empty() { "收到一条新消息" } else { second };
                Some(PushContent::plain(first, body))
            } else {
                None
            }
        }
    }
}

fn non_empty_or(value: Option<&String>, default: &str) -> String {
    match value {
        Some(v) if !v.trim().is_empty() => v.trim().to_string(),
        _ => default.to_string(),
    }
}

fn format_auth(key: &str, args: &[String]) -> PushContent {
    let device = args.get(0).map(|s| s.trim()).unwrap_or("");
    let location = args.get(1).map(|s| s.trim()).unwrap_or("");
    let body = if key == "AUTH_REGION" && !device.is_empty() && !location.is_empty() {
        format!("新登录设备：{device}，位置：{location}")
    } else if !device.is_empty() {
        format!("新登录设备：{device}")
    } else {
        "账号有新的登录".to_string()
    };
    PushContent::plain("新设备登录", body)
}

fn arg(args: &[String], idx: usize) -> &str {
    args.get(idx).map(|s| s.trim()).unwrap_or("")
}

fn format_private_message(suffix: &str, args: &[String]) -> PushContent {
    let author = arg(args, 0);
    let title = if author.is_empty() { "Nagigram" } else { author };
    let body = match suffix {
        "TEXT" => arg(args, 1).to_string(),
        "NOTEXT" => "发送了一条消息".to_string(),
        "PHOTO" => "发送了图片".to_string(),
        "PHOTOS" => count_text(args, "发送了", "张图片"),
        "VIDEO" => "发送了视频".to_string(),
        "VIDEOS" => count_text(args, "发送了", "个视频"),
        "VIDEO_SECRET" => "发送了阅后即焚视频".to_string(),
        "PHOTO_SECRET" => "发送了阅后即焚照片".to_string(),
        "ROUND" => "发送了视频消息".to_string(),
        "AUDIO" => "发送了语音消息".to_string(),
        "DOC" => "发送了文件".to_string(),
        "DOCS" => count_text(args, "发送了", "个文件"),
        "GIF" => "发送了 GIF".to_string(),
        "STICKER" => "发送了表情贴纸".to_string(),
        "GEO" => "发送了位置".to_string(),
        "GEOLIVE" => "分享了实时位置".to_string(),
        "CONTACT" => format!("分享了联系人 {}", arg(args, 1)).trim().to_string(),
        "FWDS" => count_text(args, "转发了", "条消息"),
        "POLL" => format!("发送了投票 {}", arg(args, 1)).trim().to_string(),
        "QUIZ" => format!("发送了测验 {}", arg(args, 1)).trim().to_string(),
        "GAME" => format!("邀请你玩游戏 {}", arg(args, 1)).trim().to_string(),
        "PLAYLIST" => count_text(args, "发送了", "个音频文件"),
        "STORY" => "分享了故事".to_string(),
        "STORY_MENTION" => "在故事中提到了你".to_string(),
        "TODO" => format!("发送了清单 {}", arg(args, 1)).trim().to_string(),
        "SCREENSHOT" => "截取了一张屏幕截图".to_string(),
        "SAME_WALLPAPER" => "更换了聊天壁纸".to_string(),
        "INVOICE" => format!("发送了账单 {}", arg(args, 1)).trim().to_string(),
        "PAID_MEDIA" => "发送了付费内容".to_string(),
        "GIVEAWAY" => "发送了一次抽奖".to_string(),
        "GIVEAWAY_STARS" => "发送了一次 Stars 抽奖".to_string(),
        "STARGIFT" => "送了你一份礼物".to_string(),
        "STARGIFT_UPGRADE" => "升级了你的礼物".to_string(),
        "STARGIFT_UNPACK_UPGRADE" => "拆开了你参与升级的礼物".to_string(),
        "UNIQUE_STARGIFT" => "转赠了一份礼物".to_string(),
        "GIFTCODE" => "发送了礼品码".to_string(),
        "RECURRING_PAY" => "自动续费扣款".to_string(),
        _ => {
            if suffix.contains("TEXT") {
                arg(args, 1).to_string()
            } else {
                "收到一条新消息".to_string()
            }
        }
    };
    PushContent::plain(title, if_blank(body, "收到一条新消息"))
}

fn format_chat_message(suffix: &str, args: &[String]) -> PushContent {
    let author = arg(args, 0);
    let group_name = arg(args, 1);
    let group_title = if group_name.is_empty() { author } else { group_name };
    let who = if author.is_empty() { "有人" } else { author };
    let body = match suffix {
        "TEXT" => format!("{who}: {}", arg(args, 2))
            .trim_end_matches(|c: char| c == ':' || c.is_whitespace())
            .to_string(),
        "NOTEXT" => format!("{who} 发送了一条消息"),
        "PHOTO" => format!("{who} 发送了图片"),
        "PHOTOS" => format!("{who} 发送了 {} 张图片", arg(args, 2)),
        "VIDEO" => format!("{who} 发送了视频"),
        "VIDEOS" => format!("{who} 发送了 {} 个视频", arg(args, 2)),
        "ROUND" => format!("{who} 发送了视频消息"),
        "AUDIO" => format!("{who} 发送了语音消息"),
        "DOC" => format!("{who} 发送了文件"),
        "DOCS" => format!("{who} 发送了 {} 个文件", arg(args, 2)),
        "GIF" => format!("{who} 发送了 GIF"),
        "STICKER" => format!("{who} 发送了表情贴纸"),
        "GEO" => format!("{who} 发送了位置"),
        "GEOLIVE" => format!("{who} 分享了实时位置"),
        "CONTACT" => format!("{who} 分享了联系人 {}", arg(args, 2))
            .trim()
            .to_string(),
        "FWDS" => format!("{who} 转发了 {} 条消息", arg(args, 2)),
        "POLL" => format!("{who} 发送了投票 {}", arg(args, 2))
            .trim()
            .to_string(),
        "QUIZ" => format!("{who} 发送了测验 {}", arg(args, 2))
            .trim()
            .to_string(),
        "GAME" => format!("{who} 邀请群组一起玩 {}", arg(args, 2))
            .trim()
            .to_string(),
        "PLAYLIST" => format!("{who} 发送了 {} 个音频文件", arg(args, 2)),
        "STORY" => format!("{who} 分享了故事"),
        "TODO" => format!("{who} 发送了清单 {}", arg(args, 2))
            .trim()
            .to_string(),
        "TODO_APPEND" => format!("{who} 添加了 {} 项任务", arg(args, 2)),
        "TODO_DONE" => format!("{who} 勾选了 {} 项任务", arg(args, 2)),
        "INVOICE" => format!("{who} 发送了账单 {}", arg(args, 2))
            .trim()
            .to_string(),
        "PAID_MEDIA" => format!("{who} 发布了付费内容"),
        "GIVEAWAY" => format!("{who} 发起了抽奖"),
        "GIVEAWAY_STARS" => format!("{who} 发起了 Stars 抽奖"),
        _ => {
            if suffix.contains("TEXT") && args.len() >= 3 {
                format!("{who}: {}", args[2].trim())
            } else {
                format!("{who} 发送了一条新消息")
            }
        }
    };
    let title = if group_title.trim().is_empty() { "群组" } else { group_title };
    PushContent::plain(title, body)
}

fn format_channel_message(suffix: &str, args: &[String]) -> PushContent {
    let channel_name = arg(args, 0);
    let title = if channel_name.is_empty() { "频道" } else { channel_name };
    let body = match suffix {
        "TEXT" => arg(args, 1).to_string(),
        "NOTEXT" => "发布了一条消息".to_string(),
        "PHOTO" => "发布了图片".to_string(),
        "PHOTOS" => format!("发布了 {} 张图片", arg(args, 1)),
        "VIDEO" => "发布了视频".to_string(),
        "VIDEOS" => format!("发布了 {} 个视频", arg(args, 1)),
        "ROUND" => "发布了视频消息".to_string(),
        "AUDIO" => "发布了语音消息".to_string(),
        "DOC" => "发布了文件".to_string(),
        "DOCS" => format!("发布了 {} 个文件", arg(args, 1)),
        "GIF" => "发布了 GIF".to_string(),
        "STICKER" => "发布了表情贴纸".to_string(),
        "GEO" => "发布了位置".to_string(),
        "GEOLIVE" => "分享了实时位置".to_string(),
        "CONTACT" => format!("发布了联系人 {}", arg(args, 1))
            .trim()
            .to_string(),
        "FWDS" => format!("转发了 {} 条消息", arg(args, 1)),
        "POLL" => format!("发布了投票 {}", arg(args, 1))
            .trim()
            .to_string(),
        "QUIZ" => format!("发布了测验 {}", arg(args, 1))
            .trim()
            .to_string(),
        "GAME" => format!("邀请你玩游戏 {}", arg(args, 1))
            .trim()
            .to_string(),
        "PLAYLIST" => format!("发布了 {} 个音频文件", arg(args, 1)),
        "MUSIC" => "发布了音频".to_string(),
        "STORY" => "分享了故事".to_string(),
        "TODO" => format!("发布了清单 {}", arg(args, 1))
            .trim()
            .to_string(),
        "TODO_APPEND" => format!("添加了 {} 项任务", arg(args, 1)),
        "TODO_DONE" => format!("勾选了 {} 项任务", arg(args, 1)),
        "PAID_MEDIA" => "发布了付费内容".to_string(),
        "GIVEAWAY" => "发布了抽奖".to_string(),
        "GIVEAWAY_STARS" => "发布了 Stars 抽奖".to_string(),
        _ => {
            if suffix.contains("TEXT") && args.len() >= 2 {
                args[1].trim().to_string()
            } else {
                "发布了一条新消息".to_string()
            }
        }
    };
    PushContent::plain(title, if_blank(body, "收到一条新消息"))
}

fn count_text(args: &[String], prefix: &str, unit: &str) -> String {
    let n = arg(args, 2);
    if n.is_empty() {
        prefix.trim_end().to_string()
    } else {
        format!("{prefix} {n} {unit}")
    }
}

fn parse_args(raw: Option<&str>) -> Vec<String> {
    let text = raw.map(|s| s.trim()).unwrap_or("");
    if text.is_empty() {
        return Vec::new();
    }
    if text.starts_with('[') {
        if let Ok(Json::Arr(arr)) = parse_json(text) {
            let out: Vec<String> = arr
                .iter()
                .map(|v| match v {
                    Json::Null => String::new(),
                    Json::Str(s) => s.clone(),
                    other => other.to_json_string(),
                })
                .collect();
            return out;
        }
    }
    text.split(|c| c == '\n' || c == '\u{0000}')
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .map(|s| s.to_string())
        .collect()
}

fn parse_object(raw: Option<&str>) -> Option<Json> {
    let text = raw.map(|s| s.trim()).unwrap_or("");
    if !text.starts_with('{') {
        return None;
    }
    match parse_json(text) {
        Ok(v @ Json::Obj(_)) => Some(v),
        _ => None,
    }
}

fn long_value(data: &HashMap<String, String>, custom: Option<&Json>, key: &str) -> Option<i64> {
    if let Some(v) = data.get(key) {
        if let Ok(n) = v.trim().parse::<i64>() {
            return Some(n);
        }
    }
    let obj = custom?;
    let raw = obj.get(key)?;
    match raw {
        Json::Int(n) => Some(*n),
        Json::Float(f) => Some(*f as i64),
        Json::Str(s) => s.trim().parse::<i64>().ok(),
        Json::Bool(b) => Some(if *b { 1 } else { 0 }),
        _ => None,
    }
}

fn resolve_chat_id(data: &HashMap<String, String>, custom: Option<&Json>) -> Option<i64> {
    if let Some(channel_id) = long_value(data, custom, "channel_id") {
        if channel_id != 0 {
            return Some(-1_000_000_000_000i64 - channel_id);
        }
    }
    if let Some(chat_id) = long_value(data, custom, "chat_id") {
        if chat_id != 0 {
            return Some(if chat_id > 0 { -chat_id } else { chat_id });
        }
    }
    if let Some(from_id) = long_value(data, custom, "from_id") {
        if from_id != 0 {
            return Some(from_id);
        }
    }
    None
}

fn resolve_message_id(data: &HashMap<String, String>, custom: Option<&Json>) -> Option<i64> {
    long_value(data, custom, "msg_id")
        .or_else(|| long_value(data, custom, "message_id"))
        .or_else(|| long_value(data, custom, "messageId"))
}

fn first_non_blank(values: &[Option<&str>]) -> String {
    for v in values {
        if let Some(s) = v {
            let t = s.trim();
            if !t.is_empty() {
                return t.to_string();
            }
        }
    }
    String::new()
}

/// 序列化通知内容为 JSON，供 Kotlin 桥接读取。
pub fn content_to_json(c: &PushContent) -> String {
    Json::obj(vec![
        ("title", Json::Str(c.title.clone())),
        ("body", Json::Str(c.body.clone())),
        (
            "chatId",
            c.chat_id.map(Json::Int).unwrap_or(Json::Null),
        ),
        (
            "messageId",
            c.message_id.map(Json::Int).unwrap_or(Json::Null),
        ),
    ])
    .to_json_string()
}

#[cfg(target_os = "android")]
mod jni_bridge {
    use super::*;
    use jni::objects::{JObject, JString};
    use jni::EnvUnowned;

    fn return_null<'local>() -> JObject<'local> {
        JObject::default()
    }

    #[no_mangle]
    pub extern "system" fn Java_im_rinagi_telegram_client_NagigramPushNative_randomPushSecretHex<'local>(
        mut unowned: EnvUnowned<'local>,
        _class: JObject<'local>,
    ) -> JObject<'local> {
        unowned
            .with_env(|env| -> jni::errors::Result<JObject<'local>> {
                let js = env.new_string(random_secret_hex())?;
                Ok(js.into())
            })
            .resolve::<jni::errors::LogErrorAndDefault>()
    }

    #[no_mangle]
    pub extern "system" fn Java_im_rinagi_telegram_client_NagigramPushNative_decodeAndParsePush<'local>(
        mut unowned: EnvUnowned<'local>,
        _class: JObject<'local>,
        raw_json: JString<'local>,
        secret_hex: JString<'local>,
    ) -> JObject<'local> {
        unowned
            .with_env(|env| -> jni::errors::Result<JObject<'local>> {
                let raw = raw_json.try_to_string(env)?;
                let secret = secret_hex.try_to_string(env)?;
                match decode_and_parse(&raw, &secret) {
                    Some(content) => {
                        let out = env.new_string(content_to_json(&content))?;
                        Ok(out.into())
                    }
                    None => Ok(return_null()),
                }
            })
            .resolve::<jni::errors::LogErrorAndDefault>()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::mtproto::crypto::{aes_ige_encrypt, sha256_many};

    fn build_encrypted_payload(secret_hex: &str, plaintext: &str) -> String {
        let auth_key = hex_to_bytes(secret_hex);
        let mut plain = Vec::new();
        plain.extend_from_slice(&(plaintext.len() as u32).to_le_bytes());
        plain.extend_from_slice(plaintext.as_bytes());
        while plain.len() % 16 != 0 {
            plain.push(0);
        }
        let message_key = {
            let h = sha256_many(&[&auth_key[96..128], &plain]);
            let mut mk = [0u8; 16];
            mk.copy_from_slice(&h[8..24]);
            mk
        };
        let a = sha256_many(&[&message_key, &auth_key[8..44]]);
        let b = sha256_many(&[&auth_key[48..84], &message_key]);
        let mut key = [0u8; 32];
        key[0..8].copy_from_slice(&a[0..8]);
        key[8..24].copy_from_slice(&b[8..24]);
        key[24..32].copy_from_slice(&a[24..32]);
        let mut iv = [0u8; 32];
        iv[0..8].copy_from_slice(&b[0..8]);
        iv[8..24].copy_from_slice(&a[8..24]);
        iv[24..32].copy_from_slice(&b[24..32]);
        aes_ige_encrypt(&mut plain, &key, &iv);
        let id = sha1(&auth_key);
        let mut raw = Vec::new();
        raw.extend_from_slice(&id[12..20]);
        raw.extend_from_slice(&message_key);
        raw.extend_from_slice(&plain);
        base64_url_encode_nopad(&raw)
    }

    #[test]
    fn decrypts_mtproto_push_payload() {
        let secret = "11".repeat(256);
        let text = r#"{"loc_key":"MESSAGE_TEXT","loc_args":["Alice","hi there"],"custom":"{\"chat_id\":42,\"msg_id\":7}"}"#;
        let payload = build_encrypted_payload(&secret, text);
        let decoded = decrypt_payload(&secret, &payload).expect("payload should decrypt");
        assert_eq!(decoded, text);

        let data = decode_data(
            &format!(r#"{{"p":"{payload}","is_silent":"0"}}"#),
            &secret,
        );
        let content = parse_push(&data).expect("should parse");
        assert_eq!(content.title, "Alice");
        assert_eq!(content.body, "hi there");
        assert_eq!(content.chat_id, Some(-42));
        assert_eq!(content.message_id, Some(7));
    }

    #[test]
    fn rejects_tampered_payload() {
        let secret = "22".repeat(256);
        let mut payload = build_encrypted_payload(&secret, r#"{"loc_key":"MESSAGE_PHOTO"}"#);
        let last = payload.pop().unwrap();
        payload.push(if last == 'A' { 'B' } else { 'A' });
        assert!(decrypt_payload(&secret, &payload).is_none());
        assert!(decrypt_payload("00", &build_encrypted_payload(&secret, "{}")).is_none());
    }

    #[test]
    fn parses_private_group_channel_and_auth() {
        let mut data = HashMap::new();
        data.insert("loc_key".into(), "MESSAGE_PHOTOS".into());
        data.insert("loc_args".into(), r#"["Bob","","3"]"#.into());
        let c = parse_push(&data).unwrap();
        assert_eq!(c.title, "Bob");
        assert_eq!(c.body, "发送了 3 张图片");

        let mut data = HashMap::new();
        data.insert("loc_key".into(), "CHAT_MESSAGE_TEXT".into());
        data.insert("loc_args".into(), r#"["Carol","Dev 群","build passed"]"#.into());
        data.insert("custom".into(), r#"{"channel_id":123,"msg_id":456}"#.into());
        let c = parse_push(&data).unwrap();
        assert_eq!(c.title, "Dev 群");
        assert_eq!(c.body, "Carol: build passed");
        assert_eq!(c.chat_id, Some(-1_000_000_000_123));
        assert_eq!(c.message_id, Some(456));

        let mut data = HashMap::new();
        data.insert("loc_key".into(), "CHANNEL_MESSAGE_PHOTO".into());
        data.insert("loc_args".into(), r#"["News 频道"]"#.into());
        let c = parse_push(&data).unwrap();
        assert_eq!(c.title, "News 频道");
        assert_eq!(c.body, "发布了图片");

        let mut data = HashMap::new();
        data.insert("loc_key".into(), "AUTH_REGION".into());
        data.insert("loc_args".into(), r#"["Pixel 9","Shanghai"]"#.into());
        let c = parse_push(&data).unwrap();
        assert_eq!(c.title, "新设备登录");
        assert_eq!(c.body, "新登录设备：Pixel 9，位置：Shanghai");
    }

    #[test]
    fn falls_back_for_plain_and_ignores_silent_or_read_receipts() {
        let mut data = HashMap::new();
        data.insert("chat_title".into(), "Family".into());
        data.insert("text".into(), "hello".into());
        data.insert("chat_id".into(), "77".into());
        let c = parse_push(&data).unwrap();
        assert_eq!(c.title, "Family");
        assert_eq!(c.body, "hello");
        assert_eq!(c.chat_id, Some(-77));

        let mut ignored = HashMap::new();
        ignored.insert("loc_key".into(), "READ_HISTORY".into());
        assert!(parse_push(&ignored).is_none());

        let plain = r#"{"loc_key":"MESSAGE_NOTEXT","loc_args":"[\"Dana\"]","is_silent":"1"}"#;
        assert!(decode_and_parse(plain, "").is_none());
    }

    #[test]
    fn parses_no_loc_key_plain_payload_and_wrapped_data() {
        let wrapped = r#"{"data":"{\"loc_key\":\"MESSAGE_TEXT\",\"loc_args\":[\"Eve\",\"yo\"],\"custom\":{\"from_id\":99}}"}"#;
        let c = decode_and_parse(wrapped, "").unwrap();
        assert_eq!(c.title, "Eve");
        assert_eq!(c.body, "yo");
        assert_eq!(c.chat_id, Some(99));
    }

    #[test]
    fn base64url_roundtrip_padding_and_secret_shape() {
        for len in 0..40usize {
            let data: Vec<u8> = (0..len).map(|i| (i * 37 + 11) as u8).collect();
            let enc = base64_url_encode_nopad(&data);
            assert_eq!(decode_base64_url(&enc).unwrap(), data);
            assert_eq!(decode_base64_url(&format!("{enc}=")).unwrap(), data);
        }
        let secret = random_secret_hex();
        assert_eq!(secret.len(), 512);
        assert!(secret.bytes().all(|b| b.is_ascii_hexdigit()));
    }
}
