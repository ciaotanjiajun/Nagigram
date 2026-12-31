//! tgcalls V2 自定义 JSON 信令（经 `phone.sendSignalingData` 加密通道传输）。
//!
//! 与官方客户端互通时不交换 SDP：双方交换 `InitialSetup`（ICE 用户名、密码、
//! DTLS 指纹）、`Candidates`（逐个 ICE candidate）和 `NegotiateChannels`
//! （SSRC 与编解码参数）。这里负责 JSON 编解码与通道协商状态。

use crate::json::{parse_json, Json};

pub const TYPE_INITIAL_SETUP: &str = "InitialSetup";
pub const TYPE_CANDIDATES: &str = "Candidates";
pub const TYPE_MEDIA_STATE: &str = "MediaState";
pub const TYPE_NEGOTIATE_CHANNELS: &str = "NegotiateChannels";

pub const AUDIO_PAYLOAD_TYPE: i32 = 111;
pub const VIDEO_PAYLOAD_TYPE: i32 = 100;

#[derive(Clone)]
pub struct Fingerprint {
    pub hash: String,
    pub fingerprint: String,
    pub setup: String,
}

fn feedback(typ: &str, subtype: &str) -> Json {
    Json::obj(vec![
        ("type", typ.into()),
        ("subtype", subtype.into()),
    ])
}

fn payload_type(id: i32, name: &str, clockrate: i32, channels: Option<i32>, feedback_types: Vec<Json>, parameters: Vec<(&str, &str)>) -> Json {
    let mut fields: Vec<(&str, Json)> = vec![
        ("id", id.into()),
        ("name", name.into()),
        ("clockrate", clockrate.into()),
    ];
    if let Some(ch) = channels {
        fields.push(("channels", ch.into()));
    }
    if !feedback_types.is_empty() {
        fields.push(("feedbackTypes", Json::Arr(feedback_types)));
    }
    if !parameters.is_empty() {
        let params: Vec<Json> = parameters
            .into_iter()
            .map(|(k, v)| Json::Obj(vec![(k.to_string(), Json::Str(v.to_string()))]))
            .collect();
        fields.push(("parameters", Json::Obj(params.iter().filter_map(|j| match j {
            Json::Obj(m) => m.first().cloned(),
            _ => None,
        }).collect())));
    }
    Json::obj(fields)
}

fn rtp_extensions() -> Json {
    Json::Arr(vec![
        Json::obj(vec![
            ("id", 2.into()),
            ("uri", "http://www.webrtc.org/experiments/rtp-hdrext/abs-send-time".into()),
        ]),
        Json::obj(vec![
            ("id", 3.into()),
            ("uri", "http://www.ietf.org/id/draft-holmer-rmcat-transport-wide-cc-extensions-01".into()),
        ]),
    ])
}

fn audio_content(ssrc: u32) -> Json {
    Json::obj(vec![
        ("type", "audio".into()),
        ("ssrc", ssrc.to_string().into()),
        ("payloadTypes", Json::Arr(vec![payload_type(
            AUDIO_PAYLOAD_TYPE,
            "opus",
            48000,
            Some(2),
            vec![feedback("transport-cc", "")],
            vec![("minptime", "10"), ("useinbandfec", "1")],
        )])),
        ("rtpExtensions", rtp_extensions()),
    ])
}

fn video_content(ssrc: u32) -> Json {
    Json::obj(vec![
        ("type", "video".into()),
        ("ssrc", ssrc.to_string().into()),
        ("ssrcGroups", Json::Arr(vec![Json::obj(vec![
            ("semantics", "FID".into()),
            ("ssrcs", Json::Arr(vec![
                ssrc.to_string().into(),
                (ssrc.wrapping_add(1)).to_string().into(),
            ])),
        ])])),
        ("payloadTypes", Json::Arr(vec![payload_type(
            VIDEO_PAYLOAD_TYPE,
            "VP8",
            90000,
            None,
            vec![
                feedback("goog-remb", ""),
                feedback("transport-cc", ""),
                feedback("ccm", "fir"),
                feedback("nack", ""),
                feedback("nack", "pli"),
            ],
            Vec::new(),
        )])),
        ("rtpExtensions", rtp_extensions()),
    ])
}

pub fn initial_setup(ufrag: &str, pwd: &str, fingerprints: &[Fingerprint], renomination: bool) -> String {
    let fps: Vec<Json> = fingerprints
        .iter()
        .map(|f| Json::obj(vec![
            ("hash", f.hash.clone().into()),
            ("setup", f.setup.clone().into()),
            ("fingerprint", f.fingerprint.clone().into()),
        ]))
        .collect();
    Json::obj(vec![
        ("@type", TYPE_INITIAL_SETUP.into()),
        ("ufrag", ufrag.into()),
        ("pwd", pwd.into()),
        ("renomination", renomination.into()),
        ("fingerprints", Json::Arr(fps)),
    ])
    .to_json_string()
}

pub fn candidates(sdp_lines: &[String]) -> String {
    let items: Vec<Json> = sdp_lines
        .iter()
        .map(|line| Json::obj(vec![("sdpString", line.clone().into())]))
        .collect();
    Json::obj(vec![
        ("@type", TYPE_CANDIDATES.into()),
        ("candidates", Json::Arr(items)),
    ])
    .to_json_string()
}

pub fn media_state(muted: bool, video_state: &str, video_rotation: i32, screencast_state: &str) -> String {
    Json::obj(vec![
        ("@type", TYPE_MEDIA_STATE.into()),
        ("muted", muted.into()),
        ("lowBattery", false.into()),
        ("videoState", video_state.into()),
        ("videoRotation", video_rotation.into()),
        ("screencastState", screencast_state.into()),
    ])
    .to_json_string()
}

pub fn negotiate_channels(exchange_id: &str, audio_ssrc: u32, video_ssrc: u32) -> String {
    Json::obj(vec![
        ("@type", TYPE_NEGOTIATE_CHANNELS.into()),
        ("exchangeId", exchange_id.into()),
        ("contents", Json::Arr(vec![audio_content(audio_ssrc), video_content(video_ssrc)])),
    ])
    .to_json_string()
}

pub fn signaling_type(data: &[u8]) -> Result<String, String> {
    let text = std::str::from_utf8(data).map_err(|_| "通话信令不是 UTF-8".to_string())?;
    let json = parse_json(text).map_err(|e| format!("通话信令 JSON 解析失败：{e}"))?;
    let typ = json.text_of("@type");
    if typ.is_empty() {
        return Err("通话信令缺少 @type".into());
    }
    Ok(typ)
}

pub struct ParsedInitialSetup {
    pub ufrag: String,
    pub pwd: String,
    pub fingerprints: Vec<Fingerprint>,
}

pub fn parse_initial_setup(data: &[u8]) -> Result<ParsedInitialSetup, String> {
    let json = parse_json(std::str::from_utf8(data).map_err(|_| "InitialSetup 不是 UTF-8".to_string())?)
        .map_err(|e| format!("InitialSetup 解析失败：{e}"))?;
    let mut fps = Vec::new();
    if let Some(arr) = json.get("fingerprints").and_then(|v| v.as_arr()) {
        for item in arr {
            fps.push(Fingerprint {
                hash: item.text_of("hash"),
                fingerprint: item.text_of("fingerprint"),
                setup: item.text_of("setup"),
            });
        }
    }
    Ok(ParsedInitialSetup {
        ufrag: json.text_of("ufrag"),
        pwd: json.text_of("pwd"),
        fingerprints: fps,
    })
}

pub fn parse_candidates(data: &[u8]) -> Result<Vec<String>, String> {
    let json = parse_json(std::str::from_utf8(data).map_err(|_| "Candidates 不是 UTF-8".to_string())?)
        .map_err(|e| format!("Candidates 解析失败：{e}"))?;
    let mut out = Vec::new();
    if let Some(arr) = json.get("candidates").and_then(|v| v.as_arr()) {
        for item in arr {
            out.push(item.text_of("sdpString"));
        }
    }
    Ok(out)
}

pub struct ParsedNegotiate {
    pub exchange_id: String,
    pub audio_ssrc: u32,
    pub video_ssrc: u32,
}

pub fn parse_negotiate(data: &[u8]) -> Result<ParsedNegotiate, String> {
    let json = parse_json(std::str::from_utf8(data).map_err(|_| "NegotiateChannels 不是 UTF-8".to_string())?)
        .map_err(|e| format!("NegotiateChannels 解析失败：{e}"))?;
    let mut audio = 0u32;
    let mut video = 0u32;
    if let Some(arr) = json.get("contents").and_then(|v| v.as_arr()) {
        for c in arr {
            let ssrc = c.text_of("ssrc").parse::<u32>().unwrap_or(0);
            if ssrc == 0 { continue; }
            match c.text_of("type").as_str() {
                "audio" if audio == 0 => audio = ssrc,
                "video" if video == 0 => video = ssrc,
                _ => {}
            }
        }
    }
    Ok(ParsedNegotiate {
        exchange_id: json.text_of("exchangeId"),
        audio_ssrc: audio,
        video_ssrc: video,
    })
}

pub struct ContentNegotiation {
    local_exchange_id: String,
    offered: bool,
    pub peer_audio_ssrc: u32,
    pub peer_video_ssrc: u32,
    pub negotiated: bool,
}

impl ContentNegotiation {
    pub fn new() -> Self {
        Self {
            local_exchange_id: String::new(),
            offered: false,
            peer_audio_ssrc: 0,
            peer_video_ssrc: 0,
            negotiated: false,
        }
    }

    pub fn propose(&mut self, audio_ssrc: u32, video_ssrc: u32) -> Option<String> {
        if self.offered { return None; }
        self.offered = true;
        self.local_exchange_id = random_exchange_id();
        Some(negotiate_channels(&self.local_exchange_id, audio_ssrc, video_ssrc))
    }

    /// 处理对端的 NegotiateChannels：返回需要回发的消息以及是否协商完成。
    pub fn apply_remote(&mut self, data: &[u8], audio_ssrc: u32, video_ssrc: u32) -> Result<(Option<String>, bool), String> {
        let msg = parse_negotiate(data)?;
        if self.negotiated {
            return Ok((None, true));
        }
        if self.peer_audio_ssrc == 0 { self.peer_audio_ssrc = msg.audio_ssrc; }
        if self.peer_video_ssrc == 0 { self.peer_video_ssrc = msg.video_ssrc; }
        if self.offered && msg.exchange_id == self.local_exchange_id {
            self.negotiated = true;
            return Ok((None, true));
        }
        self.negotiated = true;
        Ok((Some(negotiate_channels(&msg.exchange_id, audio_ssrc, video_ssrc)), true))
    }
}

impl Default for ContentNegotiation {
    fn default() -> Self { Self::new() }
}

fn random_exchange_id() -> String {
    let b = crate::mtproto::crypto::random_bytes(4);
    let mut id = u32::from_be_bytes([b[0], b[1], b[2], b[3]]) & 0x7fff_ffff;
    if id == 0 { id = 1; }
    id.to_string()
}

pub fn random_ssrc() -> u32 {
    let b = crate::mtproto::crypto::random_bytes(4);
    let v = u32::from_be_bytes([b[0], b[1], b[2], b[3]]) & 0x7fff_ffff;
    if v <= 1 { 0x1234_5678 } else { v }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builds_and_parses_initial_setup() {
        let s = initial_setup("ufrag", "pwd", &[Fingerprint {
            hash: "sha-256".into(),
            fingerprint: "AA:BB".into(),
            setup: "actpass".into(),
        }], false);
        assert_eq!(signaling_type(s.as_bytes()).unwrap(), "InitialSetup");
        let p = parse_initial_setup(s.as_bytes()).unwrap();
        assert_eq!(p.ufrag, "ufrag");
        assert_eq!(p.pwd, "pwd");
        assert_eq!(p.fingerprints[0].setup, "actpass");
    }

    #[test]
    fn builds_and_parses_candidates() {
        let s = candidates(&["candidate:1 1 udp 1 1.2.3.4 1234 typ host".into()]);
        assert_eq!(signaling_type(s.as_bytes()).unwrap(), "Candidates");
        assert_eq!(parse_candidates(s.as_bytes()).unwrap().len(), 1);
    }

    #[test]
    fn negotiation_roundtrip() {
        let mut caller = ContentNegotiation::new();
        let mut callee = ContentNegotiation::new();
        let offer = caller.propose(1000, 1001).unwrap();
        let parsed = parse_negotiate(offer.as_bytes()).unwrap();
        assert_eq!(parsed.audio_ssrc, 1000);
        assert_eq!(parsed.video_ssrc, 1001);
        let (reply, ready) = callee.apply_remote(offer.as_bytes(), 2000, 2001).unwrap();
        assert!(ready);
        let reply = reply.unwrap();
        let (maybe_done, done) = caller.apply_remote(reply.as_bytes(), 1000, 1001).unwrap();
        assert!(maybe_done.is_none());
        assert!(done);
        assert_eq!(caller.peer_audio_ssrc, 2000);
        assert_eq!(callee.peer_video_ssrc, 1001);
    }

    #[test]
    fn media_state_keeps_subtype_fields_valid_json() {
        let s = media_state(false, "active", 0, "inactive");
        assert_eq!(signaling_type(s.as_bytes()).unwrap(), "MediaState");
    }
}
