//! Telegram TL 对象 → 现有 Flutter 侧期望的 TDLib JSON 形状。

use crate::json::Json;
use crate::mtproto::schema::{schema, TlObject, TlValue};

pub fn base64_encode(data: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity((data.len() + 2) / 3 * 4);
    for chunk in data.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = *chunk.get(1).unwrap_or(&0) as u32;
        let b2 = *chunk.get(2).unwrap_or(&0) as u32;
        let n = (b0 << 16) | (b1 << 8) | b2;
        out.push(TABLE[((n >> 18) & 63) as usize] as char);
        out.push(TABLE[((n >> 12) & 63) as usize] as char);
        if chunk.len() > 1 {
            out.push(TABLE[((n >> 6) & 63) as usize] as char);
        } else {
            out.push('=');
        }
        if chunk.len() > 2 {
            out.push(TABLE[(n & 63) as usize] as char);
        } else {
            out.push('=');
        }
    }
    out
}

pub fn base64_decode(s: &str) -> Vec<u8> {
    let mut vals = Vec::new();
    for b in s.bytes() {
        let v = match b {
            b'A'..=b'Z' => b - b'A',
            b'a'..=b'z' => b - b'a' + 26,
            b'0'..=b'9' => b - b'0' + 52,
            b'+' | b'-' => 62,
            b'/' | b'_' => 63,
            b'=' => continue,
            _ => continue,
        };
        vals.push(v);
    }
    let mut out = Vec::with_capacity(vals.len() * 3 / 4);
    let mut i = 0;
    while i + 1 < vals.len() {
        let a = vals[i] as u32;
        let b = vals[i + 1] as u32;
        out.push(((a << 2) | (b >> 4)) as u8);
        if i + 2 < vals.len() {
            let c = vals[i + 2] as u32;
            out.push((((b & 15) << 4) | (c >> 2)) as u8);
            if i + 3 < vals.len() {
                let d = vals[i + 3] as u32;
                out.push((((c & 3) << 6) | d) as u8);
            }
        }
        i += 4;
    }
    out
}

fn tl_double(obj: &TlObject, name: &str) -> f64 {
    match obj.get(name) {
        Some(TlValue::Double(v)) => *v,
        Some(TlValue::Long(v)) => f64::from_bits(*v as u64),
        Some(TlValue::Int(v)) => *v as f64,
        _ => 0.0,
    }
}

pub fn ctor_is(obj: &TlObject, name: &str) -> bool {
    schema().ctor_name(obj.ctor) == Some(name)
}

pub fn peer_chat_id(peer: &TlObject) -> i64 {
    match schema().ctor_name(peer.ctor) {
        Some("peerUser") => peer.get_i64("user_id"),
        Some("peerChat") => -peer.get_i64("chat_id"),
        Some("peerChannel") => -1_000_000_000_000i64 - peer.get_i64("channel_id"),
        _ => 0,
    }
}

pub fn chat_id_kind(chat_id: i64) -> (i64, i64) {
    if chat_id > 0 {
        (0, chat_id) // user id in second
    } else if chat_id > -1_000_000_000_000 {
        (1, -chat_id)
    } else {
        (2, -chat_id - 1_000_000_000_000)
    }
}

pub fn peer_to_td_sender(peer: Option<&TlObject>, me_id: i64, default_user: i64) -> Json {
    if let Some(p) = peer {
        match schema().ctor_name(p.ctor) {
            Some("peerUser") => {
                let id = p.get_i64("user_id");
                return Json::obj(vec![
                    ("@type", "messageSenderUser".into()),
                    ("user_id", id.into()),
                ]);
            }
            Some("peerChat") => {
                let id = -p.get_i64("chat_id");
                return Json::obj(vec![
                    ("@type", "messageSenderChat".into()),
                    ("chat_id", id.into()),
                ]);
            }
            Some("peerChannel") => {
                let id = -1_000_000_000_000i64 - p.get_i64("channel_id");
                return Json::obj(vec![
                    ("@type", "messageSenderChat".into()),
                    ("chat_id", id.into()),
                ]);
            }
            _ => {}
        }
    }
    let uid = if default_user != 0 { default_user } else { me_id };
    Json::obj(vec![
        ("@type", "messageSenderUser".into()),
        ("user_id", uid.into()),
    ])
}

pub fn local_file_json(path: &str, downloading: bool, completed: bool) -> Json {
    Json::obj(vec![
        ("@type", "localFile".into()),
        ("path", path.into()),
        ("can_be_downloaded", true.into()),
        ("is_downloading_active", downloading.into()),
        ("is_downloading_completed", completed.into()),
    ])
}

pub fn file_json(id: i64, size: i64, path: &str, completed: bool, mime: &str) -> Json {
    Json::obj(vec![
        ("@type", "file".into()),
        ("id", id.into()),
        ("size", size.into()),
        ("expected_size", size.into()),
        ("local", local_file_json(path, false, completed)),
        (
            "remote",
            Json::obj(vec![
                ("@type", "remoteFile".into()),
                ("id", id.to_string().into()),
                ("unique_id", id.to_string().into()),
                ("is_uploading_active", false.into()),
                ("is_uploading_completed", true.into()),
                ("uploaded_size", size.into()),
            ]),
        ),
        ("is_uploaded", true.into()),
    ])
}

pub fn photo_profile_td(photo: Option<&TlObject>) -> Json {
    let Some(p) = photo else { return Json::Null };
    if ctor_is(p, "userProfilePhotoEmpty") || ctor_is(p, "chatPhotoEmpty") {
        return Json::Null;
    }
    let fid = p.get_i64("photo_id");
    if fid == 0 {
        return Json::Null;
    }
    let f = file_json(fid, 0, "", false, "");
    Json::obj(vec![
        ("@type", "profilePhoto".into()),
        ("id", fid.into()),
        ("small", f.clone()),
        ("big", f),
        ("minithumbnail", Json::Null),
    ])
}

pub fn photo_td(photo: &TlObject) -> Json {
    let pid = photo.get_i64("id");
    let mut sizes = Vec::new();
    if let Some(list) = photo.get_vec("sizes") {
        for s in list {
            if let TlValue::Object(size) = s {
                if ctor_is(size, "photoSizeEmpty") {
                    continue;
                }
                let name = size.get_str("type");
                let w = size.get_i32("w");
                let h = size.get_i32("h");
                let bytes = if ctor_is(size, "photoSizeProgressive") {
                    size.get_vec("sizes")
                        .and_then(|v| v.last())
                        .map(|v| match v {
                            TlValue::Int(x) => *x as i64,
                            _ => 0,
                        })
                        .unwrap_or(0)
                } else {
                    size.get_i32("size") as i64
                };
                let f = file_json(pid, bytes, "", false, "");
                sizes.push(Json::obj(vec![
                    ("@type", "photoSize".into()),
                    ("type", name.into()),
                    ("width", w.into()),
                    ("height", h.into()),
                    ("photo", f),
                    ("progressive_sizes", Json::Arr(vec![])),
                ]));
            }
        }
    }
    Json::obj(vec![
        ("@type", "photo".into()),
        ("has_stickers", false.into()),
        ("minithumbnail", Json::Null),
        ("sizes", Json::Arr(sizes)),
    ])
}

#[derive(Clone, Debug)]
pub struct DocThumb {
    pub typ: String,
    pub width: i32,
    pub height: i32,
    pub size: i64,
    pub inline: Option<Vec<u8>>,
}

/// 从文档的 thumbs 中挑一张最适合做封面/缩略图的尺寸。
/// `photoStrippedSize` 只有极小的内联片段，不能作为 upload.getFile 的缩略图位置；
/// `photoCachedSize` 自带字节，可以直接落盘；普通 `photoSize`/`photoSizeProgressive`
/// 通过 inputDocumentFileLocation + thumb_size 下载。
pub fn best_doc_thumb(doc: &TlObject) -> Option<DocThumb> {
    let mut best: Option<DocThumb> = None;
    let mut best_key: (i64, i32, i32) = (-1, -1, -1);
    for t in doc.get_vec("thumbs").unwrap_or(&[]) {
        let TlValue::Object(so) = t else { continue };
        let typ = so.get_str("type");
        if typ.is_empty() { continue; }
        let (width, height, size, inline) = if ctor_is(so, "photoSizeProgressive") {
            let last = so
                .get_vec("sizes")
                .and_then(|v| v.last())
                .map(|v| match v { TlValue::Int(x) => *x as i64, _ => 0 })
                .unwrap_or(0);
            (so.get_i32("w"), so.get_i32("h"), last.max(0), None)
        } else if ctor_is(so, "photoCachedSize") {
            let bytes = so.get_bytes("bytes").to_vec();
            (so.get_i32("w"), so.get_i32("h"), bytes.len() as i64, Some(bytes))
        } else if ctor_is(so, "photoSize") {
            (so.get_i32("w"), so.get_i32("h"), so.get_i32("size") as i64, None)
        } else {
            continue;
        };
        let area = width.max(0) as i64 * height.max(0) as i64;
        let key = (area.max(size), width, height);
        if area <= 0 && size <= 0 { continue; }
        if best.is_none() || key > best_key {
            best_key = key;
            best = Some(DocThumb { typ, width, height, size, inline });
        }
    }
    best
}

/// 构造 TDLib 形状的 thumbnail 对象，`thumb_fid` 必须与文件位置索引里登记的 id 一致。
pub fn doc_thumbnail_td(doc: &TlObject, fid: i64) -> Json {
    let Some(th) = best_doc_thumb(doc) else { return Json::Null };
    let thumb_fid = if fid > 0 { -fid } else { fid };
    let size = th.size.max(th.inline.as_ref().map(|v| v.len() as i64).unwrap_or(0)).max(1);
    let f = file_json(thumb_fid, size, "", false, "image/jpeg");
    Json::obj(vec![
        ("@type", "thumbnail".into()),
        ("width", th.width.into()),
        ("height", th.height.into()),
        ("file", f),
    ])
}

fn entity_to_td(e: &TlObject) -> Option<Json> {
    let offset = e.get_i32("offset");
    let length = e.get_i32("length");
    let name = schema().ctor_name(e.ctor)?;
    let typ = match name {
        "messageEntityBold" => Json::obj(vec![("@type", "textEntityTypeBold".into())]),
        "messageEntityItalic" => Json::obj(vec![("@type", "textEntityTypeItalic".into())]),
        "messageEntityUnderline" => Json::obj(vec![("@type", "textEntityTypeUnderline".into())]),
        "messageEntityStrike" => Json::obj(vec![("@type", "textEntityTypeStrikethrough".into())]),
        "messageEntitySpoiler" => Json::obj(vec![("@type", "textEntityTypeSpoiler".into())]),
        "messageEntityCode" => Json::obj(vec![("@type", "textEntityTypeCode".into())]),
        "messageEntityPre" => Json::obj(vec![
            ("@type", "textEntityTypePre".into()),
            ("language", e.get_str("language").into()),
        ]),
        "messageEntityUrl" => Json::obj(vec![("@type", "textEntityTypeUrl".into())]),
        "messageEntityEmail" => Json::obj(vec![("@type", "textEntityTypeEmailAddress".into())]),
        "messageEntityMention" => Json::obj(vec![("@type", "textEntityTypeMention".into())]),
        "messageEntityHashtag" => Json::obj(vec![("@type", "textEntityTypeHashtag".into())]),
        "messageEntityCashtag" => Json::obj(vec![("@type", "textEntityTypeCashtag".into())]),
        "messageEntityBotCommand" => Json::obj(vec![("@type", "textEntityTypeBotCommand".into())]),
        "messageEntityPhone" => Json::obj(vec![("@type", "textEntityTypePhoneNumber".into())]),
        "messageEntityTextUrl" => Json::obj(vec![
            ("@type", "textEntityTypeTextUrl".into()),
            ("url", e.get_str("url").into()),
        ]),
        "messageEntityMentionName" => Json::obj(vec![
            ("@type", "textEntityTypeMentionName".into()),
            ("user_id", e.get_i64("user_id").into()),
        ]),
        "messageEntityBlockquote" => Json::obj(vec![("@type", "textEntityTypeBlockQuote".into())]),
        _ => Json::obj(vec![("@type", "textEntityTypeUnknown".into())]),
    };
    Some(Json::obj(vec![
        ("@type", "textEntity".into()),
        ("offset", offset.into()),
        ("length", length.into()),
        ("type", typ),
    ]))
}

pub fn formatted_text(text: &str, entities: Option<&[TlValue]>) -> Json {
    let mut list = Vec::new();
    if let Some(es) = entities {
        for e in es {
            if let TlValue::Object(o) = e {
                if let Some(j) = entity_to_td(o) {
                    list.push(j);
                }
            }
        }
    }
    Json::obj(vec![
        ("@type", "formattedText".into()),
        ("text", text.into()),
        ("entities", Json::Arr(list)),
    ])
}

fn webpage_td(page: &TlObject) -> Json {
    let url = page.get_str("url");
    let display = page.get_str("display_url");
    let mut out = Json::obj(vec![
        ("@type", "linkPreview".into()),
        ("url", url.clone().into()),
        ("display_url", if display.is_empty() { url.clone().into() } else { display.into() }),
        ("site_name", page.get_str("site_name").into()),
        ("title", formatted_text(&page.get_str("title"), None)),
        ("description", formatted_text(&page.get_str("description"), None)),
        ("has_large_media", page.get_bool("has_large_media").into()),
        ("show_large_media", false.into()),
        ("show_media_left", false.into()),
        ("show_media_right", false.into()),
        ("skip_confirmation", false.into()),
        ("skip_entity_confirmation", false.into()),
        ("is_accessible", true.into()),
        ("type", "article".into()),
    ]);
    if let Some(photo) = page.get_obj("photo") {
        out.set("photo", photo_td(photo));
    }
    out
}

fn reply_markup_td(rm: &TlObject) -> Option<Json> {
    if !ctor_is(rm, "replyInlineMarkup") {
        return None;
    }
    let mut rows = Vec::new();
    if let Some(row_list) = rm.get_vec("rows") {
        for row in row_list {
            let TlValue::Object(row_obj) = row else { continue };
            let Some(buttons) = row_obj.get_vec("buttons") else { continue };
            let mut out_row = Vec::new();
            for b in buttons {
                let TlValue::Object(b) = b else { continue };
                let text = b.get_str("text");
                let name = schema().ctor_name(b.ctor).unwrap_or("");
                let typ = match name {
                    "keyboardButtonUrl" => Json::obj(vec![
                        ("@type", "inlineKeyboardButtonTypeUrl".into()),
                        ("url", b.get_str("url").into()),
                    ]),
                    "keyboardButtonWebView" => Json::obj(vec![
                        ("@type", "inlineKeyboardButtonTypeWebApp".into()),
                        ("url", b.get_str("url").into()),
                    ]),
                    "keyboardButtonCallback" => {
                        let data = base64_encode(&b.get_bytes("data"));
                        if b.get_bool("requires_password") {
                            Json::obj(vec![
                                ("@type", "inlineKeyboardButtonTypeCallbackWithPassword".into()),
                                ("data", data.into()),
                            ])
                        } else {
                            Json::obj(vec![
                                ("@type", "inlineKeyboardButtonTypeCallback".into()),
                                ("data", data.into()),
                            ])
                        }
                    }
                    "keyboardButtonSwitchInline" => Json::obj(vec![
                        ("@type", "inlineKeyboardButtonTypeSwitchInline".into()),
                        ("query", b.get_str("query").into()),
                        ("target_chat", Json::Null),
                    ]),
                    "keyboardButtonUserProfile" => Json::obj(vec![
                        ("@type", "inlineKeyboardButtonTypeUser".into()),
                        ("user_id", b.get_i64("user_id").into()),
                    ]),
                    "keyboardButtonCopy" => Json::obj(vec![
                        ("@type", "inlineKeyboardButtonTypeCopyText".into()),
                        ("text", b.get_str("copy_text").into()),
                    ]),
                    "keyboardButtonGame" => Json::obj(vec![
                        ("@type", "inlineKeyboardButtonTypeCallbackGame".into()),
                        ("game_short_name", "".into()),
                    ]),
                    _ => Json::obj(vec![
                        ("@type", "inlineKeyboardButtonTypeSwitchInline".into()),
                        ("query", "".into()),
                        ("target_chat", Json::Null),
                    ]),
                };
                out_row.push(Json::obj(vec![
                    ("@type", "inlineKeyboardButton".into()),
                    ("text", text.into()),
                    ("type", typ),
                ]));
            }
            rows.push(Json::Arr(out_row));
        }
    }
    Some(Json::obj(vec![
        ("@type", "replyMarkupInlineKeyboard".into()),
        ("rows", Json::Arr(rows)),
    ]))
}

pub fn doc_filename(doc: &TlObject) -> String {
    if let Some(attrs) = doc.get_vec("attributes") {
        for a in attrs {
            if let TlValue::Object(o) = a {
                if ctor_is(o, "documentAttributeFilename") {
                    return o.get_str("file_name");
                }
            }
        }
    }
    String::new()
}

fn doc_attr<'a>(doc: &'a TlObject, name: &str) -> Option<&'a TlObject> {
    let attrs = doc.get_vec("attributes")?;
    for a in attrs {
        if let TlValue::Object(o) = a {
            if ctor_is(o, name) {
                return Some(o);
            }
        }
    }
    None
}

fn call_content_from_service(msg: &TlObject) -> Option<Json> {
    if !ctor_is(msg, "messageService") { return None; }
    let action = msg.get_obj("action")?;
    let aname = schema().ctor_name(action.ctor).unwrap_or("");
    if aname != "actionPhoneCall" && aname != "actionPhoneCallAccepted" {
        return None;
    }
    let reason = action.get_obj("reason").map(|r| {
        let rname = schema().ctor_name(r.ctor).unwrap_or("");
        let td = match rname {
            "phoneCallDiscardReasonMissed" => "callDiscardReasonMissed",
            "phoneCallDiscardReasonBusy" => "callDiscardReasonDeclined",
            "phoneCallDiscardReasonDisconnect" => "callDiscardReasonDisconnected",
            "phoneCallDiscardReasonHangup" => "callDiscardReasonHungUp",
            "phoneCallDiscardReasonUpgradeToGroupCall" => "callDiscardReasonUpgradeToGroupCall",
            "phoneCallDiscardReasonAllowGroupCall" => "callDiscardReasonUpgradeToGroupCall",
            _ => "callDiscardReasonEmpty",
        };
        Json::obj(vec![("@type", td.into())])
    }).unwrap_or_else(|| Json::obj(vec![("@type", "callDiscardReasonEmpty".into())]));
    let call = Json::obj(vec![
        ("@type", "call".into()),
        ("unique_id", action.get_i64("call_id").into()),
        ("duration", action.get_i32("duration").into()),
        ("is_video", action.get_bool("video").into()),
        ("discard_reason", reason),
    ]);
    Some(Json::obj(vec![
        ("@type", "messageCall".into()),
        ("call", call),
        ("is_outgoing", msg.get_bool("out").into()),
    ]))
}

/// 把 Telegram 的 Poll + PollResults 转成 Flutter 侧使用的 `messagePoll`。
pub fn poll_content_from_tl(poll: &TlObject, results: Option<&TlObject>) -> Json {
    let question_obj = poll.get_obj("question");
    let question_text = question_obj.map(|q| q.get_str("text")).unwrap_or_default();
    let question_entities = question_obj.and_then(|q| q.get_vec("entities"));
    let question = formatted_text(&question_text, question_entities);
    let answer_list = poll.get_vec("answers").unwrap_or(&[]);
    let result_voters = results.and_then(|r| r.get_vec("results")).unwrap_or(&[]);
    let mut total_voters = results.map(|r| r.get_i32("total_voters")).unwrap_or(0);
    if total_voters <= 0 {
        for rv in result_voters {
            if let TlValue::Object(ro) = rv {
                total_voters += ro.get_i32("voters").max(0);
            }
        }
    }
    let mut options: Vec<Json> = Vec::new();
    let mut correct_option_id: i32 = -1;
    for (idx, answer) in answer_list.iter().enumerate() {
        let TlValue::Object(ao) = answer else { continue; };
        let option_bytes = ao.get_bytes("option");
        let text_obj = ao.get_obj("text");
        let text = text_obj.map(|t| t.get_str("text")).unwrap_or_default();
        let text_entities = text_obj.and_then(|t| t.get_vec("entities"));
        let mut voters = 0i32;
        let mut chosen = false;
        let mut correct = false;
        for rv in result_voters {
            if let TlValue::Object(ro) = rv {
                if ro.get_bytes("option") == option_bytes {
                    voters = ro.get_i32("voters").max(0);
                    chosen = ro.get_bool("chosen");
                    correct = ro.get_bool("correct");
                    break;
                }
            }
        }
        if correct && correct_option_id < 0 {
            correct_option_id = idx as i32;
        }
        let pct = if total_voters > 0 {
            (voters as f64 * 100.0 / total_voters as f64).round() as i32
        } else {
            0
        };
        options.push(Json::obj(vec![
            ("@type", "pollOption".into()),
            ("text", formatted_text(&text, text_entities)),
            ("option", base64_encode(&option_bytes).into()),
            ("voter_count", voters.into()),
            ("vote_percentage", pct.into()),
            ("is_chosen", chosen.into()),
            ("is_correct", correct.into()),
        ]));
    }
    let is_quiz = poll.get_bool("quiz");
    let type_obj = if is_quiz {
        let solution = results.map(|r| r.get_str("solution")).unwrap_or_default();
        let solution_entities = results.and_then(|r| r.get_vec("solution_entities"));
        Json::obj(vec![
            ("@type", "pollTypeQuiz".into()),
            ("correct_option_id", correct_option_id.into()),
            ("explanation", formatted_text(&solution, solution_entities)),
            ("explanation_media", Json::Null),
        ])
    } else {
        Json::obj(vec![
            ("@type", "pollTypeRegular".into()),
            ("allow_multiple_answers", poll.get_bool("multiple_choice").into()),
        ])
    };
    Json::obj(vec![
        ("@type", "messagePoll".into()),
        ("question", question),
        ("options", Json::Arr(options)),
        ("total_voter_count", total_voters.max(0).into()),
        ("is_closed", poll.get_bool("closed").into()),
        ("is_anonymous", (!poll.get_bool("public_voters")).into()),
        ("type", type_obj),
        ("open_period", poll.get_i32("close_period").into()),
        ("close_date", poll.get_i32("close_date").into()),
    ])
}

fn content_from_message(msg: &TlObject) -> Json {
    if let Some(call) = call_content_from_service(msg) { return call; }
    let text = msg.get_str("message");
    let entities = msg.get_vec("entities");
    let formatted = formatted_text(&text, entities);
    let media = msg.get_obj("media");
    if let Some(m) = media {
        let mname = schema().ctor_name(m.ctor).unwrap_or("");
        match mname {
            "messageMediaWebPage" => {
                let mut content = Json::obj(vec![
                    ("@type", "messageText".into()),
                    ("text", formatted),
                ]);
                if let Some(page) = m.get_obj("webpage") {
                    if ctor_is(page, "webPage") {
                        content.set("link_preview", webpage_td(page));
                    }
                }
                return content;
            }
            "messageMediaPoll" => {
                if let Some(poll) = m.get_obj("poll") {
                    return poll_content_from_tl(poll, m.get_obj("results"));
                }
            }
            "messageMediaGeo" => {
                if let Some(geo) = m.get_obj("geo") {
                    return Json::obj(vec![
                        ("@type", "messageLocation".into()),
                        ("location", Json::obj(vec![
                            ("@type", "location".into()),
                            ("latitude", tl_double(geo, "lat").into()),
                            ("longitude", tl_double(geo, "long").into()),
                            ("horizontal_accuracy", 0.0.into()),
                            ("live_period", 0.into()),
                            ("expires_in", 0.into()),
                            ("heading", 0.into()),
                            ("proximity_alert_radius", 0.into()),
                        ])),
                        ("live_period", 0.into()),
                        ("expires_in", 0.into()),
                        ("heading", 0.into()),
                        ("proximity_alert_radius", 0.into()),
                    ]);
                }
            }
            "messageMediaVenue" => {
                if let Some(geo) = m.get_obj("geo") {
                    return Json::obj(vec![
                        ("@type", "messageVenue".into()),
                        ("venue", Json::obj(vec![
                            ("@type", "venue".into()),
                            ("location", Json::obj(vec![
                                ("@type", "location".into()),
                                ("latitude", tl_double(geo, "lat").into()),
                                ("longitude", tl_double(geo, "long").into()),
                                ("horizontal_accuracy", 0.0.into()),
                                ("live_period", 0.into()),
                                ("expires_in", 0.into()),
                                ("heading", 0.0.into()),
                                ("proximity_alert_radius", 0.into()),
                            ])),
                            ("title", m.get_str("title").into()),
                            ("address", m.get_str("address").into()),
                            ("provider", m.get_str("provider").into()),
                            ("id", m.get_str("venue_id").into()),
                            ("type", m.get_str("venue_type").into()),
                        ])),
                    ]);
                }
            }
            "messageMediaPhoto" => {
                let mut content = Json::obj(vec![
                    ("@type", "messagePhoto".into()),
                    ("caption", formatted),
                    ("show_caption_above_media", false.into()),
                    ("has_spoiler", m.get_bool("spoiler").into()),
                    ("is_secret", false.into()),
                ]);
                if let Some(photo) = m.get_obj("photo") {
                    content.set("photo", photo_td(photo));
                } else {
                    content.set("photo", Json::Null);
                }
                return content;
            }
            "messageMediaDocument" => {
                if let Some(doc) = m.get_obj("document") {
                    let fid = doc.get_i64("id");
                    let size = doc.get_i64("size");
                    let mime = doc.get_str("mime_type");
                    let file_name = doc_filename(doc);
                    let f = file_json(fid, size, "", false, &mime);
                    let thumb = doc_thumbnail_td(doc, fid);
                    if let Some(audio) = doc_attr(doc, "documentAttributeAudio") {
                        let is_voice = audio.get_bool("voice");
                        if is_voice {
                            return Json::obj(vec![
                                ("@type", "messageVoiceNote".into()),
                                ("voice_note", Json::obj(vec![
                                    ("@type", "voiceNote".into()),
                                    ("duration", audio.get_i32("duration").into()),
                                    ("waveform", base64_encode(&audio.get_bytes("waveform")).into()),
                                    ("mime_type", mime.into()),
                                    ("speech_recognition_result", Json::Null),
                                    ("voice", f),
                                ])),
                                ("caption", formatted),
                                ("is_listened", false.into()),
                            ]);
                        }
                        return Json::obj(vec![
                            ("@type", "messageAudio".into()),
                            ("audio", Json::obj(vec![
                                ("@type", "audio".into()),
                                ("duration", audio.get_i32("duration").into()),
                                ("title", audio.get_str("title").into()),
                                ("performer", audio.get_str("performer").into()),
                                ("file_name", file_name.into()),
                                ("mime_type", mime.into()),
                                ("album_cover_minithumbnail", Json::Null),
                                ("album_cover_thumbnail", Json::Null),
                                ("audio", f),
                            ])),
                            ("caption", formatted),
                        ]);
                    }
                    if let Some(video) = doc_attr(doc, "documentAttributeVideo") {
                        // TL 定义 duration 为 double（秒），按整数读取会得到 0，导致界面显示 0:00。
                        let duration = tl_double(video, "duration").round() as i32;
                        if video.get_bool("round_message") {
                            return Json::obj(vec![
                                ("@type", "messageVideoNote".into()),
                                ("video_note", Json::obj(vec![
                                    ("@type", "videoNote".into()),
                                    ("duration", duration.into()),
                                    ("length", video.get_i32("w").into()),
                                    ("minithumbnail", Json::Null),
                                    ("thumbnail", thumb.clone()),
                                    ("speech_recognition_result", Json::Null),
                                    ("video", f),
                                ])),
                                ("is_viewed", false.into()),
                                ("is_secret", false.into()),
                            ]);
                        }
                        let mut content = Json::obj(vec![
                            ("@type", "messageVideo".into()),
                            ("video", Json::obj(vec![
                                ("@type", "video".into()),
                                ("duration", duration.into()),
                                ("width", video.get_i32("w").into()),
                                ("height", video.get_i32("h").into()),
                                ("file_name", file_name.into()),
                                ("mime_type", mime.into()),
                                ("has_stickers", false.into()),
                                ("supports_streaming", video.get_bool("supports_streaming").into()),
                                ("minithumbnail", Json::Null),
                                ("thumbnail", thumb.clone()),
                                ("video", f),
                            ])),
                            ("caption", formatted),
                            ("show_caption_above_media", false.into()),
                            ("has_spoiler", m.get_bool("spoiler").into()),
                            ("is_secret", false.into()),
                            ("has_alternative_video", false.into()),
                        ]);
                        let _ = &mut content;
                        return content;
                    }
                    if doc_attr(doc, "documentAttributeSticker").is_some() {
                        return Json::obj(vec![
                            ("@type", "messageSticker".into()),
                            ("sticker", Json::obj(vec![
                                ("@type", "sticker".into()),
                                ("set_id", "0".into()),
                                ("width", 512.into()),
                                ("height", 512.into()),
                                ("emoji", "".into()),
                                ("format", Json::obj(vec![("@type", "stickerFormatWebp".into())])),
                                ("full_type", Json::obj(vec![("@type", "stickerFullTypeRegular".into())])),
                                ("outline", Json::Null),
                                ("thumbnail", Json::Null),
                                ("sticker", f),
                            ])),
                            ("is_premium", false.into()),
                        ]);
                    }
                    if doc_attr(doc, "documentAttributeAnimated").is_some() {
                        return Json::obj(vec![
                            ("@type", "messageAnimation".into()),
                            ("animation", Json::obj(vec![
                                ("@type", "animation".into()),
                                ("duration", 0.into()),
                                ("width", 0.into()),
                                ("height", 0.into()),
                                ("file_name", file_name.into()),
                                ("mime_type", mime.into()),
                                ("minithumbnail", Json::Null),
                                ("thumbnail", thumb.clone()),
                                ("animation", f),
                            ])),
                            ("caption", formatted),
                            ("show_caption_above_media", false.into()),
                            ("has_spoiler", m.get_bool("spoiler").into()),
                            ("is_secret", false.into()),
                        ]);
                    }
                    return Json::obj(vec![
                        ("@type", "messageDocument".into()),
                        ("document", Json::obj(vec![
                            ("@type", "document".into()),
                            ("file_name", file_name.into()),
                            ("mime_type", mime.into()),
                            ("minithumbnail", Json::Null),
                            ("thumbnail", Json::Null),
                            ("document", f),
                        ])),
                        ("caption", formatted),
                    ]);
                }
            }
            _ => {}
        }
    }
    Json::obj(vec![
        ("@type", "messageText".into()),
        ("text", formatted),
    ])
}

pub fn reactions_list(reactions: &TlObject) -> Json {
    let mut out: Vec<Json> = Vec::new();
    if let Some(results) = reactions.get_vec("results") {
        for item in results {
            let TlValue::Object(rc) = item else { continue; };
            let Some(reaction) = rc.get_obj("reaction") else { continue; };
            if !ctor_is(reaction, "reactionEmoji") { continue; }
            let emoji = reaction.get_str("emoticon");
            if emoji.is_empty() { continue; }
            let chosen = rc.get("chosen_order").is_some();
            out.push(Json::obj(vec![
                ("emoji", emoji.into()),
                ("count", rc.get_i32("count").max(1).into()),
                ("chosen", chosen.into()),
            ]));
        }
    }
    Json::Arr(out)
}

pub fn message_to_td(msg: &TlObject, me_id: i64) -> Json {
    let id = msg.get_i32("id");
    let peer_id = msg.get_obj("peer_id");
    let chat_id = peer_id.map(peer_chat_id).unwrap_or(0);
    let date = msg.get_i32("date");
    let out = msg.get_bool("out");
    let from = msg.get_obj("from_id");
    let mut sender = peer_to_td_sender(from, me_id, 0);
    // 私聊消息没有 from_id 时用对方或自己
    if from.is_none() {
        let uid = if out { me_id } else if chat_id > 0 { chat_id } else { 0 };
        if uid != 0 {
            sender = Json::obj(vec![
                ("@type", "messageSenderUser".into()),
                ("user_id", uid.into()),
            ]);
        }
    }
    let content = content_from_message(msg);
    let mut obj = Json::obj(vec![
        ("@type", "message".into()),
        ("id", id.into()),
        ("chat_id", chat_id.into()),
        ("sender_id", sender),
        ("date", date.into()),
        ("is_outgoing", out.into()),
        ("can_be_edited", (out && date > 0).into()),
        ("can_be_forwarded", true.into()),
        ("can_be_deleted_only_for_self", out.into()),
        ("can_be_deleted_for_all_users", out.into()),
        ("can_get_added_reactions", true.into()),
        ("can_get_statistics", false.into()),
        ("can_get_message_thread", false.into()),
        ("can_get_viewers", false.into()),
        ("can_get_media_timestamp_links", true.into()),
        ("has_timestamped_media", false.into()),
        ("is_channel_post", false.into()),
        ("is_topic_message", false.into()),
        ("contains_unread_mention", false.into()),
        ("author_signature", msg.get_str("post_author").into()),
        ("edit_date", msg.get_i32("edit_date").into()),
        ("is_pinned", msg.get_bool("pinned").into()),
        ("is_from_offline", false.into()),
        ("media_album_id", msg.get_i64("grouped_id").into()),
        ("content", content),
    ]);
    if let Some(reactions) = msg.get_obj("reactions") {
        let list = reactions_list(reactions);
        if !list.as_arr().map(|a| a.is_empty()).unwrap_or(true) {
            obj.set("reactions", list);
        }
    }
    if let Some(reply) = msg.get_obj("reply_to") {
        if ctor_is(reply, "messageReplyHeader") {
            if let Some(mid) = reply.get("reply_to_msg_id") {
                let mid_i = match mid {
                    TlValue::Int(v) => *v,
                    TlValue::Long(v) => *v as i32,
                    _ => 0,
                };
                if mid_i > 0 {
                    let mut r = Json::obj(vec![
                        ("@type", "messageReplyToMessage".into()),
                        ("chat_id", chat_id.into()),
                        ("message_id", mid_i.into()),
                        ("quote", Json::Null),
                    ]);
                    if reply.has("quote_text") {
                        r.set(
                            "quote",
                            Json::obj(vec![
                                ("@type", "formattedText".into()),
                                ("text", reply.get_str("quote_text").into()),
                                ("entities", Json::Arr(vec![])),
                            ]),
                        );
                    }
                    obj.set("reply_to", r);
                }
            }
        }
    }
    if let Some(rm) = msg.get_obj("reply_markup") {
        if let Some(j) = reply_markup_td(rm) {
            obj.set("reply_markup", j);
        }
    }
    obj
}

/// Telegram TL `User.status` → TDLib 风格的 `UserStatus`，供联系人页显示最近上线时间。
pub fn user_status_to_td(u: &TlObject) -> Json {
    let Some(st) = u.get_obj("status") else {
        return Json::obj(vec![("@type", "userStatusEmpty".into())]);
    };
    let name = schema().ctor_name(st.ctor).unwrap_or("");
    match name {
        "userStatusOnline" => Json::obj(vec![
            ("@type", "userStatusOnline".into()),
            ("expires", st.get_i32("expires").into()),
        ]),
        "userStatusOffline" => Json::obj(vec![
            ("@type", "userStatusOffline".into()),
            ("was_online", st.get_i32("was_online").into()),
        ]),
        "userStatusRecently" => Json::obj(vec![("@type", "userStatusRecently".into())]),
        "userStatusLastWeek" => Json::obj(vec![("@type", "userStatusLastWeek".into())]),
        "userStatusLastMonth" => Json::obj(vec![("@type", "userStatusLastMonth".into())]),
        _ => Json::obj(vec![("@type", "userStatusEmpty".into())]),
    }
}

pub fn user_to_td(u: &TlObject, me_id: i64) -> Json {
    let id = u.get_i64("id");
    let first = u.get_str("first_name");
    let last = u.get_str("last_name");
    let username = if !u.get_str("username").is_empty() {
        u.get_str("username")
    } else {
        u.get_vec("usernames")
            .and_then(|v| {
                v.iter().find_map(|x| match x {
                    TlValue::Object(o) if ctor_is(o, "username") && o.get_bool("active") => {
                        Some(o.get_str("username"))
                    }
                    _ => None,
                })
            })
            .unwrap_or_default()
    };
    Json::obj(vec![
        ("@type", "user".into()),
        ("id", id.into()),
        ("first_name", first.into()),
        ("last_name", last.into()),
        ("username", username.clone().into()),
        ("phone_number", u.get_str("phone").into()),
        ("is_contact", u.get_bool("contact").into()),
        ("is_mutual_contact", u.get_bool("mutual_contact").into()),
        ("is_deleted", u.get_bool("deleted").into()),
        ("is_bot", u.get_bool("bot").into()),
        ("is_verified", u.get_bool("verified").into()),
        ("is_premium", u.get_bool("premium").into()),
        ("is_support", u.get_bool("support").into()),
        ("is_self", (id == me_id || u.get_bool("self")).into()),
        ("profile_photo", photo_profile_td(u.get_obj("photo"))),
        ("status", user_status_to_td(u)),
        ("usernames", Json::obj(vec![
            ("@type", "usernames".into()),
            ("active_usernames", Json::Arr(if username.is_empty() { vec![] } else { vec![username.into()] })),
            ("disabled_usernames", Json::Arr(vec![])),
            ("editable_username", "".into()),
        ])),
        ("type", Json::obj(vec![("@type", "userTypeRegular".into())])),
        ("language_code", u.get_str("lang_code").into()),
    ])
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::mtproto::schema::{bytes, int, long, obj, string, vec, TlValue};

    #[test]
    fn video_thumbnail_uses_negative_file_id_and_best_size() {
        let doc = obj("document", vec![
            ("id", long(12345)),
            ("thumbs", vec(vec![
                TlValue::Object(obj("photoSize", vec![
                    ("type", string("s")), ("w", int(90)), ("h", int(90)), ("size", int(900)),
                ])),
                TlValue::Object(obj("photoSize", vec![
                    ("type", string("m")), ("w", int(320)), ("h", int(180)), ("size", int(4200)),
                ])),
                TlValue::Object(obj("photoCachedSize", vec![
                    ("type", string("x")), ("w", int(640)), ("h", int(360)), ("bytes", bytes(vec![1, 2, 3])),
                ])),
            ])),
        ]);
        let th = best_doc_thumb(&doc).expect("thumb");
        assert_eq!(th.typ, "x");
        assert_eq!(th.width, 640);
        assert!(th.inline.is_some());
        let j = doc_thumbnail_td(&doc, 12345);
        assert_eq!(j.get("file").and_then(|f| f.get("id")).and_then(|v| v.as_i64()), Some(-12345));
        assert_eq!(j.get("width").and_then(|v| v.as_i64()), Some(640));
    }
}

pub fn empty_ok() -> Json {
    Json::obj(vec![("@type", "ok".into())])
}
