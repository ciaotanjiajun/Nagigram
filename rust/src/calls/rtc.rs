//! 纯 Rust WebRTC 媒体通道。
//!
//! 使用 `webrtc` crate 完成 ICE · DTLS · SRTP · RTP 收发，但信令保持 Telegram
//! tgcalls V2 的 `InitialSetup` · `Candidates` · `NegotiateChannels` JSON 形状：
//! 本地生成带自定义 SSRC 的 SDP offer，收到对端 ICE 用户名 · 密码 · DTLS 指纹与
//! SSRC 后合成对端 SDP answer，驱动同一套标准 WebRTC 状态机。

use std::net::UdpSocket;
use std::sync::Arc;
use std::time::{Duration, Instant};

use bytes::Bytes;
use tokio::sync::mpsc::{self, UnboundedReceiver, UnboundedSender};
use webrtc::media_stream::track_local::TrackLocal;
use webrtc::media_stream::track_local::static_sample::TrackLocalStaticSample;
use webrtc::media_stream::track_remote::{TrackRemote, TrackRemoteEvent};
use webrtc::media_stream::{MediaStreamTrack, Sample, Track};
use webrtc::peer_connection::{
    MIME_TYPE_OPUS, MIME_TYPE_VP8, MediaEngine, PeerConnection, PeerConnectionBuilder,
    PeerConnectionEventHandler, RTCConfigurationBuilder, RTCIceCandidateInit,
    RTCIceCandidateType, RTCIceConnectionState, RTCPeerConnectionIceEvent,
    RTCPeerConnectionState, RTCSessionDescription, Registry, register_default_interceptors,
};
use webrtc::rtp_transceiver::{
    RTCRtpCodec, RTCRtpCodecParameters, RTCRtpCodingParameters, RTCRtpEncodingParameters,
    RtpCodecKind,
};
use webrtc::runtime::default_runtime;

use crate::json::Json;

pub const AUDIO_PAYLOAD_TYPE: u8 = 111;
pub const VIDEO_PAYLOAD_TYPE: u8 = 100;

#[derive(Debug)]
pub enum RtcSignal {
    Candidate(String),
    Connection(i32),
    AudioRtp(webrtc::rtp::Packet),
    VideoRtp(webrtc::rtp::Packet),
}

#[derive(Clone)]
struct Handler {
    tx: UnboundedSender<RtcSignal>,
}

#[async_trait::async_trait]
impl PeerConnectionEventHandler for Handler {
    async fn on_ice_candidate(&self, event: RTCPeerConnectionIceEvent) {
        let line = normalize_candidate(&event.candidate.to_string());
        if !line.is_empty() {
            let _ = self.tx.send(RtcSignal::Candidate(line));
        }
    }

    async fn on_ice_connection_state_change(&self, _state: RTCIceConnectionState) {}

    async fn on_connection_state_change(&self, state: RTCPeerConnectionState) {
        let code = match state {
            RTCPeerConnectionState::New | RTCPeerConnectionState::Connecting => 0,
            RTCPeerConnectionState::Connected => 1,
            RTCPeerConnectionState::Failed => 2,
            RTCPeerConnectionState::Disconnected => 3,
            RTCPeerConnectionState::Closed => 4,
            _ => 0,
        };
        let _ = self.tx.send(RtcSignal::Connection(code));
    }

    async fn on_track(&self, track: Arc<dyn TrackRemote>) {
        let tx = self.tx.clone();
        let kind = track.kind().await;
        tokio::spawn(async move {
            while let Some(ev) = track.poll().await {
                match ev {
                    TrackRemoteEvent::OnRtpPacket(pkt) => {
                        let sig = if kind == RtpCodecKind::Audio {
                            RtcSignal::AudioRtp(pkt)
                        } else {
                            RtcSignal::VideoRtp(pkt)
                        };
                        if tx.send(sig).is_err() {
                            break;
                        }
                    }
                    TrackRemoteEvent::OnEnded => break,
                    _ => {}
                }
            }
        });
    }
}

pub struct RtcSession {
    pc: Arc<dyn PeerConnection>,
    audio_track: Arc<TrackLocalStaticSample>,
    video_track: Option<Arc<TrackLocalStaticSample>>,
    pub audio_ssrc: u32,
    pub video_ssrc: u32,
    pub ufrag: String,
    pub pwd: String,
    pub fingerprint: String,
    pub fingerprint_hash: String,
    local_sdp: String,
    pub is_outgoing: bool,
    pub rx: UnboundedReceiver<RtcSignal>,
}

impl RtcSession {
    pub async fn new(
        is_outgoing: bool,
        video: bool,
        connections: &[Json],
        bind_ip: &str,
    ) -> Result<Self, String> {
        let mut media_engine = MediaEngine::default();
        let audio_codec = RTCRtpCodecParameters::default()
            .with_rtp_codec(
                RTCRtpCodec::default()
                    .with_mime_type(MIME_TYPE_OPUS.to_owned())
                    .with_clock_rate(48000)
                    .with_channels(2),
            )
            .with_payload_type(AUDIO_PAYLOAD_TYPE);
        let video_codec = RTCRtpCodecParameters::default()
            .with_rtp_codec(
                RTCRtpCodec::default()
                    .with_mime_type(MIME_TYPE_VP8.to_owned())
                    .with_clock_rate(90000)
                    .with_channels(0),
            )
            .with_payload_type(VIDEO_PAYLOAD_TYPE);
        media_engine
            .register_codec(audio_codec.clone(), RtpCodecKind::Audio)
            .map_err(|e| format!("注册 Opus 编解码器失败：{e}"))?;
        media_engine
            .register_codec(video_codec.clone(), RtpCodecKind::Video)
            .map_err(|e| format!("注册 VP8 编解码器失败：{e}"))?;
        let registry = register_default_interceptors(Registry::new(), &mut media_engine)
            .map_err(|e| format!("初始化 WebRTC 拦截器失败：{e}"))?;

        let ice_servers = build_ice_servers(connections);
        let config = RTCConfigurationBuilder::new()
            .with_ice_servers(ice_servers)
            .build();
        let (tx, rx) = mpsc::unbounded_channel();
        let pc = PeerConnectionBuilder::new()
            .with_configuration(config)
            .with_media_engine(media_engine)
            .with_interceptor_registry(registry)
            .with_handler(Arc::new(Handler { tx }))
            .with_runtime(default_runtime().ok_or_else(|| "WebRTC 运行时不可用".to_string())?)
            .with_udp_addrs(vec![format!("{bind_ip}:0")])
            .build()
            .await
            .map_err(|e| format!("创建 WebRTC 连接失败：{e}"))?;
        let pc: Arc<dyn PeerConnection> = Arc::new(pc);

        let audio_ssrc = crate::calls::signaling::random_ssrc();
        let mut video_ssrc = audio_ssrc.wrapping_add(1) & 0x7fff_ffff;
        if video_ssrc == 0 || video_ssrc == audio_ssrc {
            video_ssrc = 1;
        }
        let audio_track = Arc::new(
            TrackLocalStaticSample::new(
                Instant::now(),
                MediaStreamTrack::new(
                    "nagigram-call".to_owned(),
                    "nagigram-audio".to_owned(),
                    "audio".to_owned(),
                    RtpCodecKind::Audio,
                    vec![RTCRtpEncodingParameters::default()
                        .with_rtp_coding_parameters(
                            RTCRtpCodingParameters::default().with_ssrc(audio_ssrc),
                        )
                        .with_codec(audio_codec.rtp_codec.clone())],
                ),
            )
            .map_err(|e| format!("创建音频轨道失败：{e}"))?,
        );
        pc.add_track(audio_track.clone() as Arc<dyn TrackLocal>)
            .await
            .map_err(|e| format!("添加音频轨道失败：{e}"))?;

        let video_track = if video {
            let track = Arc::new(
                TrackLocalStaticSample::new(
                    Instant::now(),
                    MediaStreamTrack::new(
                        "nagigram-call".to_owned(),
                        "nagigram-video".to_owned(),
                        "video".to_owned(),
                        RtpCodecKind::Video,
                        vec![RTCRtpEncodingParameters::default()
                            .with_rtp_coding_parameters(
                                RTCRtpCodingParameters::default().with_ssrc(video_ssrc),
                            )
                            .with_codec(video_codec.rtp_codec.clone())],
                    ),
                )
                .map_err(|e| format!("创建视频轨道失败：{e}"))?,
            );
            pc.add_track(track.clone() as Arc<dyn TrackLocal>)
                .await
                .map_err(|e| format!("添加视频轨道失败：{e}"))?;
            Some(track)
        } else {
            None
        };

        let offer = pc
            .create_offer(None)
            .await
            .map_err(|e| format!("创建 WebRTC offer 失败：{e}"))?;
        pc.set_local_description(offer)
            .await
            .map_err(|e| format!("设置本地 WebRTC 描述失败：{e}"))?;
        // 等待 ICE 收集把本地候选写入 SDP，保证后续 answer 与候选交换完整。
        tokio::time::sleep(Duration::from_millis(500)).await;
        let local = pc
            .local_description()
            .await
            .ok_or_else(|| "本地 WebRTC 描述为空".to_string())?;
        let local_sdp = local.sdp.clone();
        let ufrag = sdp_field(&local_sdp, "a=ice-ufrag");
        let pwd = sdp_field(&local_sdp, "a=ice-pwd");
        let fp_line = sdp_field(&local_sdp, "a=fingerprint");
        if ufrag.is_empty() || pwd.is_empty() || fp_line.is_empty() {
            return Err("本地 WebRTC 参数不完整".to_string());
        }
        let (fingerprint_hash, fingerprint) = split_fingerprint(&fp_line);

        Ok(Self {
            pc,
            audio_track,
            video_track: video_track.map(|t| t as Arc<TrackLocalStaticSample>),
            audio_ssrc,
            video_ssrc,
            ufrag,
            pwd,
            fingerprint,
            fingerprint_hash,
            local_sdp,
            is_outgoing,
            rx,
        })
    }

    pub async fn apply_remote(
        &self,
        remote_ufrag: &str,
        remote_pwd: &str,
        remote_fingerprint_hash: &str,
        remote_fingerprint: &str,
        remote_setup: &str,
        peer_audio_ssrc: u32,
        peer_video_ssrc: u32,
        pending_candidates: &[String],
    ) -> Result<bool, String> {
        let answer_setup = if remote_setup.eq_ignore_ascii_case("passive") {
            "passive"
        } else {
            "active"
        };
        let answer_sdp = synthesize_answer(
            &self.local_sdp,
            remote_ufrag,
            remote_pwd,
            remote_fingerprint_hash,
            remote_fingerprint,
            answer_setup,
            peer_audio_ssrc,
            peer_video_ssrc,
        );
        let answer = RTCSessionDescription::answer(answer_sdp)
            .map_err(|e| format!("合成远端 SDP answer 失败：{e}"))?;
        self.pc
            .set_remote_description(answer)
            .await
            .map_err(|e| format!("设置远端 WebRTC 描述失败：{e}"))?;

        let mids = sdp_mids(&self.local_sdp);
        for line in pending_candidates {
            let _ = self.add_remote_candidate(line, &mids).await;
        }
        Ok(true)
    }

    pub async fn add_remote_candidate(&self, line: &str, mids: &[String]) -> Result<(), String> {
        let candidate = normalize_candidate(line);
        if candidate.is_empty() {
            return Ok(());
        }
        let mut last_err = None;
        let mut added = false;
        for (idx, mid) in mids.iter().enumerate() {
            let init = RTCIceCandidateInit::default()
                .with_candidate(candidate.clone())
                .with_sdp_mid(mid.clone())
                .with_sdp_mline_index(idx as u16);
            match self.pc.add_ice_candidate(init).await {
                Ok(_) => added = true,
                Err(e) => last_err = Some(e.to_string()),
            }
        }
        if added {
            Ok(())
        } else {
            Err(last_err.unwrap_or_else(|| "没有可用的媒体段落".to_string()))
        }
    }

    pub fn remote_mids(&self) -> Vec<String> {
        sdp_mids(&self.local_sdp)
    }

    /// 从当前本地 SDP 读取已收集的 host/srflx 候选（WebRTC crate 的本地描述会写入 a=candidate 行）。
    pub async fn local_candidate_lines(&self) -> Vec<String> {
        let Some(desc) = self.pc.local_description().await else {
            return Vec::new();
        };
        let mut out = Vec::new();
        for line in desc.sdp.lines() {
            let l = line.trim_end_matches('\r').trim();
            let Some(c) = l.strip_prefix("a=") else { continue };
            if !c.starts_with("candidate:") {
                continue;
            }
            let norm = normalize_candidate(c);
            if !norm.is_empty() {
                out.push(norm);
            }
        }
        out
    }

    pub async fn write_audio(&self, opus: Bytes) -> Result<(), String> {
        let sample = Sample::new(Instant::now())
            .with_data(opus)
            .with_duration(Duration::from_millis(20));
        self.audio_track
            .write_sample(
                self.audio_ssrc,
                AUDIO_PAYLOAD_TYPE,
                &sample,
                &[],
            )
            .await
            .map_err(|e| format!("发送音频 RTP 失败：{e}"))
    }

    pub async fn write_video(&self, vp8: Bytes, duration_ms: u64) -> Result<(), String> {
        let Some(track) = self.video_track.as_ref() else {
            return Ok(());
        };
        let sample = Sample::new(Instant::now())
            .with_data(vp8)
            .with_duration(Duration::from_millis(duration_ms.max(1)));
        track
            .write_sample(
                self.video_ssrc,
                VIDEO_PAYLOAD_TYPE,
                &sample,
                &[],
            )
            .await
            .map_err(|e| format!("发送视频 RTP 失败：{e}"))
    }

    pub async fn close(&self) {
        let _ = self.pc.close().await;
    }
}

/// 返回本机默认出口 IPv4，用于给 ICE host candidate 提供真实的局域网地址。
pub fn primary_local_ip() -> String {
    if let Ok(ip) = std::env::var("NAGIGRAM_RTC_BIND_IP") {
        if !ip.trim().is_empty() {
            return ip.trim().to_string();
        }
    }
    if let Ok(sock) = UdpSocket::bind("0.0.0.0:0") {
        if sock.connect("8.8.8.8:80").is_ok() {
            if let Ok(addr) = sock.local_addr() {
                if !addr.ip().is_unspecified() && !addr.ip().is_loopback() {
                    return addr.ip().to_string();
                }
            }
        }
    }
    "127.0.0.1".to_string()
}

fn build_ice_servers(connections: &[Json]) -> Vec<webrtc::peer_connection::RTCIceServer> {
    let mut servers = Vec::new();
    for c in connections {
        let get = |k: &str| c.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string();
        let ip = get("ip");
        let ipv6 = get("ipv6");
        let port = c.get("port").and_then(|v| v.as_i64()).unwrap_or(0);
        if port <= 0 {
            continue;
        }
        let mut hosts = Vec::new();
        if !ip.is_empty() {
            hosts.push(ip);
        }
        if !ipv6.is_empty() {
            hosts.push(format!("[{ipv6}]"));
        }
        let turn = c.get("turn").and_then(|v| v.as_bool()).unwrap_or(false);
        let stun = c.get("stun").and_then(|v| v.as_bool()).unwrap_or(false);
        let tcp = c.get("tcp").and_then(|v| v.as_bool()).unwrap_or(false);
        let username = get("username");
        let password = get("password");
        for host in hosts {
            let addr = format!("{host}:{port}");
            if stun {
                servers.push(
                    webrtc::peer_connection::RTCIceServer::default()
                        .with_urls(vec![format!("stun:{addr}")]),
                );
            }
            if turn && !username.is_empty() && !password.is_empty() {
                let mut urls = vec![format!("turn:{addr}?transport=udp")];
                if tcp {
                    urls.push(format!("turn:{addr}?transport=tcp"));
                }
                servers.push(
                    webrtc::peer_connection::RTCIceServer::default()
                        .with_urls(urls)
                        .with_username(username.clone())
                        .with_credential(password.clone()),
                );
            }
        }
    }
    servers
}

fn normalize_candidate(line: &str) -> String {
    let mut s = line.trim();
    if let Some(rest) = s.strip_prefix("a=") {
        s = rest;
    }
    if !s.starts_with("candidate:") {
        return String::new();
    }
    // Telegram 自定义 reflector 候选使用非 IP 主机名，标准 WebRTC 无法拨号。
    let fields: Vec<&str> = s.split_whitespace().collect();
    if fields.len() >= 5 {
        let addr = fields[4];
        if addr.parse::<std::net::IpAddr>().is_err() {
            return String::new();
        }
        if addr == "0.0.0.0" || addr == "::" {
            return String::new();
        }
    }
    s.to_string()
}

fn sdp_field(sdp: &str, key: &str) -> String {
    sdp.lines()
        .find_map(|l| l.trim_end().strip_prefix(key).map(|v| v.trim_start_matches(':').trim().to_string()))
        .unwrap_or_default()
}

fn split_fingerprint(line: &str) -> (String, String) {
    let line = line.trim();
    let mut it = line.splitn(2, char::is_whitespace);
    let hash = it.next().unwrap_or("sha-256").trim().to_string();
    let fp = it.next().unwrap_or("").trim().to_string();
    (hash, fp)
}

fn sdp_mids(sdp: &str) -> Vec<String> {
    let mut mids = Vec::new();
    for line in sdp.lines() {
        if let Some(mid) = line.trim_end().strip_prefix("a=mid:") {
            mids.push(mid.trim().to_string());
        }
    }
    if mids.is_empty() {
        mids.push("0".to_string());
    }
    mids
}

/// 把本地 offer 改写成对端 SDP answer：替换对端 ICE 凭据 · DTLS 指纹 · SSRC。
fn synthesize_answer(
    local_sdp: &str,
    remote_ufrag: &str,
    remote_pwd: &str,
    remote_fp_hash: &str,
    remote_fp: &str,
    setup: &str,
    peer_audio_ssrc: u32,
    peer_video_ssrc: u32,
) -> String {
    let mut out = String::with_capacity(local_sdp.len() + 256);
    let mut in_media = false;
    let mut is_audio = false;
    for raw in local_sdp.lines() {
        let line = raw.trim_end_matches('\r');
        if line.starts_with("m=") {
            in_media = true;
            is_audio = line.starts_with("m=audio");
            out.push_str(line);
            out.push_str("\r\n");
            continue;
        }
        if line.starts_with("o=") {
            out.push_str("o=- 1234567890 2 IN IP4 127.0.0.1\r\n");
            continue;
        }
        if line.starts_with("a=candidate:")
            || line.starts_with("a=end-of-candidates")
            || line.starts_with("a=setup:")
            || line.starts_with("a=ice-ufrag:")
            || line.starts_with("a=ice-pwd:")
            || line.starts_with("a=ssrc:")
            || line.starts_with("a=ssrc-group:")
            || line.starts_with("a=fingerprint:")
        {
            continue;
        }
        if line.is_empty() {
            continue;
        }
        out.push_str(line);
        out.push_str("\r\n");
        if line.starts_with("a=group:BUNDLE") {
            out.push_str(&format!(
                "a=fingerprint:{} {}\r\n",
                if remote_fp_hash.is_empty() { "sha-256" } else { remote_fp_hash },
                remote_fp
            ));
        }
        if in_media && line.starts_with("a=mid:") {
            out.push_str(&format!("a=ice-ufrag:{remote_ufrag}\r\n"));
            out.push_str(&format!("a=ice-pwd:{remote_pwd}\r\n"));
            out.push_str(&format!("a=setup:{setup}\r\n"));
            let ssrc = if is_audio { peer_audio_ssrc } else { peer_video_ssrc };
            if ssrc != 0 {
                out.push_str(&format!("a=ssrc:{ssrc} cname:peer\r\n"));
                out.push_str(&format!("a=ssrc:{ssrc} msid:peer peer-track\r\n"));
            }
        }
    }
    out
}

/// 对端 SDP candidate 过滤辅助，给测试使用。
#[allow(dead_code)]
pub fn is_usable_candidate(line: &str) -> bool {
    !normalize_candidate(line).is_empty()
}

#[allow(dead_code)]
pub fn candidate_type_is_host(candidate: &str) -> bool {
    candidate.contains(" typ host")
}

#[allow(dead_code)]
pub fn _assert_send_sync() {
    fn check<T: Send + Sync>() {}
    check::<RtcSession>();
}

#[allow(dead_code)]
fn _unused(_: RTCIceCandidateType) {}
