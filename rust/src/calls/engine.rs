//! 纯 Rust 一对一语音 · 视频通话媒体引擎。
//!
//! 协议与加解密（DH · 密钥指纹 · tgcalls V2 EncryptedConnection · JSON 信令）
//! 全部由 Rust 完成；WebRTC 传输由 `rtc.rs`（ICE · DTLS · SRTP），
//! 音频采集与 Opus 编解码由 `audio.rs`（cpal 桥接系统设备 + rusty-opus），
//! 视频 VP8 编解码由 `video.rs` 完成。仅系统设备访问与权限申请走平台桥接。

use std::collections::{HashMap, VecDeque};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use bytes::Bytes;
use tokio::sync::mpsc::{self, UnboundedSender, UnboundedReceiver};

use crate::calls::signaling::{
    self, ContentNegotiation, Fingerprint, AUDIO_PAYLOAD_TYPE, VIDEO_PAYLOAD_TYPE,
};
use crate::calls::{audio, video, CallDhConfig, CallerDh, CalleeDh, SignalingCipher};
use crate::calls::rtc::{primary_local_ip, RtcSession, RtcSignal};
use crate::json::Json;

enum DhState {
    Caller(CallerDh),
    Callee {
        dh: CalleeDh,
        peer_ga_hash: Vec<u8>,
        own: Vec<u8>,
    },
}

enum LoopEv {
    Cmd(Command),
    Rtc(RtcSignal),
    LocalCandidates(Vec<String>),
}

enum Command {
    InitExchange {
        g: i32,
        p: Vec<u8>,
        random: Vec<u8>,
        ga_hash: Option<Vec<u8>>,
        reply: std::sync::mpsc::SyncSender<Result<Vec<u8>, String>>,
    },
    ExchangeKeys {
        peer: Vec<u8>,
        fingerprint: i64,
        reply: std::sync::mpsc::SyncSender<Result<(i64, Vec<u8>), String>>,
    },
    SetAudio {
        video: bool,
        reply: std::sync::mpsc::SyncSender<Result<(), String>>,
    },
    Connect {
        connections: Vec<Json>,
        p2p_allowed: bool,
        reply: std::sync::mpsc::SyncSender<Result<(), String>>,
    },
    IncomingSignaling(Vec<u8>),
    SetMute(bool),
    Stop,
}

struct CallEntry {
    tx: UnboundedSender<LoopEv>,
    stop: Arc<AtomicBool>,
}

static CALLS: OnceLock<Mutex<HashMap<(i64, i64), Arc<CallEntry>>>> = OnceLock::new();
static RUNTIME: OnceLock<Option<tokio::runtime::Runtime>> = OnceLock::new();

#[derive(Clone)]
struct CameraFrame {
    width: u32,
    height: u32,
    rgba: Vec<u8>,
}

static CAMERA_FRAMES: OnceLock<Mutex<HashMap<(i64, i64), CameraFrame>>> = OnceLock::new();

fn camera_frames() -> &'static Mutex<HashMap<(i64, i64), CameraFrame>> {
    CAMERA_FRAMES.get_or_init(|| Mutex::new(HashMap::new()))
}

/// 系统摄像头桥接与桌面采集线程把最新一帧 RGBA 画面写入这里。
pub fn push_camera_frame(handle: i64, user_id: i64, width: u32, height: u32, rgba: &[u8]) {
    if width == 0 || height == 0 || rgba.len() < (width as usize * height as usize * 4) {
        return;
    }
    if let Ok(mut guard) = camera_frames().lock() {
        guard.insert(
            (handle, user_id),
            CameraFrame {
                width,
                height,
                rgba: rgba[..(width as usize * height as usize * 4)].to_vec(),
            },
        );
    }
}

fn latest_camera_frame(handle: i64, user_id: i64) -> Option<CameraFrame> {
    camera_frames().lock().ok()?.get(&(handle, user_id)).cloned()
}

fn calls() -> &'static Mutex<HashMap<(i64, i64), Arc<CallEntry>>> {
    CALLS.get_or_init(|| Mutex::new(HashMap::new()))
}

fn runtime() -> Result<&'static tokio::runtime::Runtime, String> {
    RUNTIME
        .get_or_init(|| {
            tokio::runtime::Builder::new_multi_thread()
                .worker_threads(2)
                .thread_name("nagigram-calls")
                .enable_all()
                .build()
                .ok()
        })
        .as_ref()
        .ok_or_else(|| "创建通话异步运行时失败".to_string())
}

fn sync_cmd<T>(
    handle: i64,
    user_id: i64,
    make: impl FnOnce(std::sync::mpsc::SyncSender<Result<T, String>>) -> Command,
) -> Result<T, String> {
    let entry = {
        let guard = calls().lock().map_err(|_| "通话表锁失效".to_string())?;
        guard
            .get(&(handle, user_id))
            .cloned()
            .ok_or_else(|| "通话尚未创建".to_string())?
    };
    let (tx, rx) = std::sync::mpsc::sync_channel::<Result<T, String>>(1);
    entry
        .tx
        .send(LoopEv::Cmd(make(tx)))
        .map_err(|_| "通话已结束".to_string())?;
    rx.recv_timeout(Duration::from_secs(45))
        .map_err(|_| "通话引擎操作超时".to_string())?
}

pub fn available() -> Result<(), String> {
    runtime().map(|_| ())
}

pub fn shutdown() {
    let entries = {
        let mut guard = match calls().lock() {
            Ok(g) => g,
            Err(_) => return,
        };
        guard.drain().map(|(_, e)| e).collect::<Vec<_>>()
    };
    for entry in entries {
        entry.stop.store(true, Ordering::Relaxed);
        let _ = entry.tx.send(LoopEv::Cmd(Command::Stop));
    }
}

pub fn protocol_versions() -> Vec<String> {
    vec!["nagigram-rust-webrtc".to_string()]
}

pub fn create_call(handle: i64, user_id: i64) -> Result<(), String> {
    let rt = runtime()?;
    if let Some(old) = calls()
        .lock()
        .map_err(|_| "通话表锁失效".to_string())?
        .remove(&(handle, user_id))
    {
        old.stop.store(true, Ordering::Relaxed);
        let _ = old.tx.send(LoopEv::Cmd(Command::Stop));
    }
    let (tx, rx) = mpsc::unbounded_channel();
    let stop = Arc::new(AtomicBool::new(false));
    let entry = Arc::new(CallEntry {
        tx: tx.clone(),
        stop,
    });
    calls()
        .lock()
        .map_err(|_| "通话表锁失效".to_string())?
        .insert((handle, user_id), entry);
    rt.spawn(run_call(handle, user_id, rx, tx));
    Ok(())
}

pub fn init_exchange(
    handle: i64,
    user_id: i64,
    g: i32,
    p: &[u8],
    random: &[u8],
    ga_hash: Option<&[u8]>,
) -> Result<Vec<u8>, String> {
    let p = p.to_vec();
    let random = random.to_vec();
    let ga_hash = ga_hash.map(|v| v.to_vec());
    sync_cmd(handle, user_id, |reply| Command::InitExchange {
        g,
        p,
        random,
        ga_hash,
        reply,
    })
}

pub fn exchange_keys(
    handle: i64,
    user_id: i64,
    g_a_or_b: &[u8],
    fingerprint: i64,
) -> Result<(i64, Vec<u8>), String> {
    let peer = g_a_or_b.to_vec();
    sync_cmd(handle, user_id, |reply| Command::ExchangeKeys {
        peer,
        fingerprint,
        reply,
    })
}

pub fn set_audio(handle: i64, user_id: i64, video: bool) -> Result<(), String> {
    sync_cmd(handle, user_id, |reply| Command::SetAudio { video, reply })
}

pub fn connect(
    handle: i64,
    user_id: i64,
    connections: &[Json],
    p2p_allowed: bool,
) -> Result<(), String> {
    let connections = connections.to_vec();
    sync_cmd(handle, user_id, |reply| Command::Connect {
        connections,
        p2p_allowed,
        reply,
    })
}

pub fn send_signaling(handle: i64, user_id: i64, data: &[u8]) -> Result<(), String> {
    if data.is_empty() {
        return Ok(());
    }
    let entry = {
        let guard = calls().lock().map_err(|_| "通话表锁失效".to_string())?;
        guard.get(&(handle, user_id)).cloned()
    };
    let Some(entry) = entry else {
        return Ok(());
    };
    entry
        .tx
        .send(LoopEv::Cmd(Command::IncomingSignaling(data.to_vec())))
        .map_err(|_| "通话已结束".to_string())
}

pub fn mute(handle: i64, user_id: i64) -> Result<(), String> {
    let entry = {
        let guard = calls().lock().map_err(|_| "通话表锁失效".to_string())?;
        guard.get(&(handle, user_id)).cloned()
    };
    if let Some(entry) = entry {
        entry.tx.send(LoopEv::Cmd(Command::SetMute(true))).map_err(|_| "通话已结束".to_string())?;
    }
    Ok(())
}

pub fn unmute(handle: i64, user_id: i64) -> Result<(), String> {
    let entry = {
        let guard = calls().lock().map_err(|_| "通话表锁失效".to_string())?;
        guard.get(&(handle, user_id)).cloned()
    };
    if let Some(entry) = entry {
        entry.tx.send(LoopEv::Cmd(Command::SetMute(false))).map_err(|_| "通话已结束".to_string())?;
    }
    Ok(())
}

pub fn stop(handle: i64, user_id: i64) -> Result<(), String> {
    let entry = {
        let mut guard = calls().lock().map_err(|_| "通话表锁失效".to_string())?;
        guard.remove(&(handle, user_id))
    };
    if let Some(entry) = entry {
        entry.stop.store(true, Ordering::Relaxed);
        let _ = entry.tx.send(LoopEv::Cmd(Command::Stop));
    }
    Ok(())
}

struct CallContext {
    handle: i64,
    user_id: i64,
    tx: UnboundedSender<LoopEv>,
    stop: Arc<AtomicBool>,
    stop_audio: Arc<AtomicBool>,
    stop_camera: Arc<AtomicBool>,
    camera_started: bool,
    mute: Arc<AtomicBool>,
    is_outgoing: Option<bool>,
    dh: Option<DhState>,
    cipher: Option<SignalingCipher>,
    pending_raw: Vec<Vec<u8>>,
    pending_out_plain: Vec<Vec<u8>>,
    video_enabled: bool,
    negotiation: ContentNegotiation,
    local_audio_ssrc: u32,
    local_video_ssrc: u32,
    rtc: Option<Arc<RtcSession>>,
    remote_setup: Option<signaling::ParsedInitialSetup>,
    pending_candidates: Vec<String>,
    peer_audio_ssrc: u32,
    peer_video_ssrc: u32,
    remote_applied: bool,
    local_initial_sent: bool,
    local_negotiate_sent: bool,
    media_started: bool,
    playback: Option<Arc<Mutex<VecDeque<f32>>>>,
    audio_decoder: Option<audio::RemoteAudioDecoder>,
    audio_rx: Option<UnboundedReceiver<Bytes>>,
    audio_started: bool,
    video_encoder: Option<video::VideoEncoder>,
    video_decoder: Option<video::VideoDecoder>,
    last_frame_ms: u64,
    last_video_rx_ms: u64,
    video_rx_buf: Vec<u8>,
    video_rx_ts: u32,
}

impl CallContext {
    fn emit(&self, event: Json) {
        crate::enqueue_event(self.handle, event);
    }

    fn emit_raw_signal(&self, packet: Vec<u8>) {
        let mut hex = String::with_capacity(packet.len() * 2);
        for b in &packet {
            hex.push_str(&format!("{b:02x}"));
        }
        self.emit(Json::obj(vec![
            ("@type", "updateCallEngine".into()),
            ("event", "signaling".into()),
            ("user_id", self.user_id.into()),
            ("data_hex", hex.into()),
        ]));
    }

    fn emit_connection(&self, state: i32, kind: i32) {
        self.emit(Json::obj(vec![
            ("@type", "updateCallEngine".into()),
            ("event", "connection".into()),
            ("user_id", self.user_id.into()),
            ("state", state.into()),
            ("kind", kind.into()),
        ]));
    }

    fn emit_encrypted(&mut self, plaintext: &[u8]) {
        let Some(cipher) = self.cipher.as_mut() else {
            self.pending_out_plain.push(plaintext.to_vec());
            return;
        };
        match cipher.encrypt_message(plaintext) {
            Ok(packet) => self.emit_raw_signal(packet),
            Err(e) => eprintln!("通话信令加密失败：{e}"),
        }
    }

    fn flush_pending_out(&mut self) {
        let pending = std::mem::take(&mut self.pending_out_plain);
        for p in pending {
            self.emit_encrypted(&p);
        }
    }

    fn send_initial_setup(&mut self, setup: &str) {
        let Some(rtc) = self.rtc.as_ref() else { return };
        let fp = Fingerprint {
            hash: rtc.fingerprint_hash.clone(),
            fingerprint: rtc.fingerprint.clone(),
            setup: setup.to_string(),
        };
        let msg = signaling::initial_setup(&rtc.ufrag, &rtc.pwd, &[fp], false);
        self.local_initial_sent = true;
        self.emit_encrypted(msg.as_bytes());
    }

    fn maybe_propose(&mut self) {
        if self.remote_setup.is_none() || self.local_negotiate_sent || self.rtc.is_none() {
            return;
        }
        if let Some(msg) = self
            .negotiation
            .propose(self.local_audio_ssrc, self.local_video_ssrc)
        {
            self.local_negotiate_sent = true;
            self.emit_encrypted(msg.as_bytes());
        }
    }

    async fn ensure_rtc_applied(&mut self, peer_audio: u32, peer_video: u32) {
        if self.remote_applied {
            return;
        }
        let Some(rtc) = self.rtc.clone() else { return };
        let Some(setup) = self.remote_setup.as_ref() else { return };
        if setup.ufrag.is_empty() || setup.pwd.is_empty() || setup.fingerprints.is_empty() {
            return;
        }
        let fp = setup
            .fingerprints
            .iter()
            .find(|f| f.hash.eq_ignore_ascii_case("sha-256"))
            .or_else(|| setup.fingerprints.first())
            .cloned();
        let Some(fp) = fp else { return };
        let pending = std::mem::take(&mut self.pending_candidates);
        match rtc
            .apply_remote(
                &setup.ufrag,
                &setup.pwd,
                &fp.hash,
                &fp.fingerprint,
                &fp.setup,
                peer_audio,
                peer_video,
                &pending,
            )
            .await
        {
            Ok(_) => {
                self.remote_applied = true;
                self.peer_audio_ssrc = peer_audio;
                self.peer_video_ssrc = peer_video;
            }
            Err(e) => {
                eprintln!("设置远端 WebRTC 参数失败：{e}");
                self.pending_candidates = pending;
            }
        }
    }

    async fn handle_incoming_raw(&mut self, data: Vec<u8>) {
        if self.cipher.is_none() {
            self.pending_raw.push(data);
            return;
        }
        let (messages, acks) = {
            let cipher = self.cipher.as_mut().unwrap();
            let msgs = match cipher.decrypt_messages(&data) {
                Ok(v) => v,
                Err(e) => {
                    eprintln!("通话信令解密失败：{e}");
                    return;
                }
            };
            (msgs, cipher.drain_acks())
        };
        if !acks.is_empty() {
            if let Some(cipher) = self.cipher.as_mut() {
                if let Ok(Some(packet)) = cipher.encrypt_acks(&acks) {
                    self.emit_raw_signal(packet);
                }
            }
        }
        for payload in messages {
            self.handle_plain_signal(payload).await;
        }
    }

    async fn handle_plain_signal(&mut self, payload: Vec<u8>) {
        let typ = match signaling::signaling_type(&payload) {
            Ok(t) => t,
            Err(_) => return,
        };
        match typ.as_str() {
            signaling::TYPE_INITIAL_SETUP => {
                if self.remote_setup.is_some() {
                    return;
                }
                match signaling::parse_initial_setup(&payload) {
                    Ok(setup) => {
                        self.remote_setup = Some(setup);
                        if self.is_outgoing == Some(false) && !self.local_initial_sent {
                            self.send_initial_setup("passive");
                        }
                        self.maybe_propose();
                    }
                    Err(e) => eprintln!("InitialSetup 解析失败：{e}"),
                }
            }
            signaling::TYPE_CANDIDATES => {
                if let Ok(lines) = signaling::parse_candidates(&payload) {
                    for line in lines {
                        if line.trim().is_empty() {
                            continue;
                        }
                        if self.remote_applied {
                            if let Some(rtc) = self.rtc.as_ref() {
                                let mids = rtc.remote_mids();
                                if let Err(e) = rtc.add_remote_candidate(&line, &mids).await {
                                }
                            }
                        } else {
                            self.pending_candidates.push(line);
                        }
                    }
                }
            }
            signaling::TYPE_NEGOTIATE_CHANNELS => {
                let parsed = match signaling::parse_negotiate(&payload) {
                    Ok(p) => p,
                    Err(_) => return,
                };
                let peer_audio = if parsed.audio_ssrc != 0 { parsed.audio_ssrc } else { self.peer_audio_ssrc };
                let peer_video = if parsed.video_ssrc != 0 { parsed.video_ssrc } else { self.peer_video_ssrc };
                self.ensure_rtc_applied(peer_audio, peer_video).await;
                match self
                    .negotiation
                    .apply_remote(&payload, self.local_audio_ssrc, self.local_video_ssrc)
                {
                    Ok((reply, _ready)) => {
                        if let Some(reply) = reply {
                            self.emit_encrypted(reply.as_bytes());
                        }
                    }
                    Err(e) => eprintln!("NegotiateChannels 处理失败：{e}"),
                }
            }
            signaling::TYPE_MEDIA_STATE => {}
            _ => {}
        }
    }

    async fn handle_rtc_signal(&mut self, sig: RtcSignal) {
        match sig {
            RtcSignal::Candidate(line) => {
                if line.trim().is_empty() {
                    return;
                }
                let msg = signaling::candidates(&[line]);
                self.emit_encrypted(msg.as_bytes());
            }
            RtcSignal::Connection(code) => {
                self.emit_connection(code, 0);
                if code == 1 && !self.media_started {
                    self.start_media();
                }
                if code == 2 || code == 3 || code == 4 {
                    self.stop_audio.store(true, Ordering::Relaxed);
                }
            }
            RtcSignal::AudioRtp(pkt) => self.handle_audio_rtp(pkt),
            RtcSignal::VideoRtp(pkt) => self.handle_video_rtp(pkt),
        }
    }

    fn start_media(&mut self) {
        let Some(rtc) = self.rtc.clone() else { return };
        self.media_started = true;
        if let Some(audio_rx) = self.audio_rx.take() {
            let stop = self.stop.clone();
            let rtc_audio = rtc.clone();
            spawn_task(async move {
                let mut rx = audio_rx;
                while !stop.load(Ordering::Relaxed) {
                    match tokio::time::timeout(Duration::from_millis(200), rx.recv()).await {
                        Ok(Some(opus)) => {
                            if let Err(e) = rtc_audio.write_audio(opus).await {
                                eprintln!("发送音频失败：{e}");
                                break;
                            }
                        }
                        Ok(None) => break,
                        Err(_) => {}
                    }
                }
            });
        }
        if self.video_enabled {
            let Some(mut encoder) = self.video_encoder.take() else { return };
            let rtc = rtc.clone();
            let stop = self.stop.clone();
            let handle = self.handle;
            let user_id = self.user_id;
            spawn_task(async move {
                let width = video::VIDEO_WIDTH;
                let height = video::VIDEO_HEIGHT;
                let mut tick = tokio::time::interval(Duration::from_millis(66));
                let mut seq: u64 = 0;
                loop {
                    tick.tick().await;
                    if stop.load(Ordering::Relaxed) {
                        break;
                    }
                    let rgba = match latest_camera_frame(handle, user_id) {
                        Some(frame) => {
                            if frame.width == width && frame.height == height {
                                frame.rgba
                            } else {
                                video::scale_rgba(
                                    &frame.rgba,
                                    frame.width,
                                    frame.height,
                                    width,
                                    height,
                                )
                            }
                        }
                        None => local_video_frame(width, height, seq),
                    };
                    seq += 1;
                    if let Some(vp8) = encoder.encode_rgba(&rgba) {
                        if let Err(e) = rtc.write_video(vp8, 66).await {
                            eprintln!("发送视频失败：{e}");
                            break;
                        }
                    }
                }
            });
        }
    }

    fn handle_audio_rtp(&mut self, pkt: webrtc::rtp::Packet) {
        let payload = pkt.payload.clone();
        if self.playback.is_none() {
            return;
        }
        if self.audio_decoder.is_none() {
            self.audio_decoder = audio::RemoteAudioDecoder::new().ok();
        }
        if let (Some(decoder), Some(playback)) = (self.audio_decoder.as_mut(), self.playback.as_ref()) {
            decoder.decode_into(&payload, playback);
        }
    }

    fn handle_video_rtp(&mut self, pkt: webrtc::rtp::Packet) {
        use webrtc::rtp::packetizer::Depacketizer;
        let mut depacketizer = webrtc::rtp::codec::vp8::Vp8Packet::default();
        let payload = match depacketizer.depacketize(&pkt.payload) {
            Ok(p) => p,
            Err(_) => return,
        };
        if self.video_decoder.is_none() {
            self.video_decoder = Some(video::VideoDecoder::new());
        }
        let start = depacketizer.s == 1 && depacketizer.pid == 0;
        if start || !self.video_rx_buf.is_empty() {
            if start {
                self.video_rx_buf.clear();
            }
            self.video_rx_buf.extend_from_slice(&payload);
        }
        if !pkt.header.marker {
            return;
        }
        let frame = std::mem::take(&mut self.video_rx_buf);
        if frame.is_empty() {
            return;
        }
        let Some(decoder) = self.video_decoder.as_mut() else { return };
        let Some((sw, sh, rgba)) = decoder.decode_rgba(&frame) else { return };
        let now = now_millis();
        if now.saturating_sub(self.last_frame_ms) < 130 {
            return;
        }
        let (dw, dh) = fit_size(sw, sh, 240, 180);
        let small = video::scale_rgba(&rgba, sw, sh, dw, dh);
        self.last_frame_ms = now;
        self.emit(Json::obj(vec![
            ("@type", "updateCallEngine".into()),
            ("event", "frame".into()),
            ("user_id", self.user_id.into()),
            ("width", (dw as i64).into()),
            ("height", (dh as i64).into()),
            ("pixels_b64", base64_encode(&small).into()),
        ]));
    }
}

impl CallContext {
    fn handle_set_mute(&self, muted: bool) {
        self.mute.store(muted, Ordering::Relaxed);
    }

    fn stop_all(&mut self) {
        self.stop.store(true, Ordering::Relaxed);
        self.stop_audio.store(true, Ordering::Relaxed);
        self.stop_camera.store(true, Ordering::Relaxed);
        if let Ok(mut guard) = camera_frames().lock() {
            guard.remove(&(self.handle, self.user_id));
        }
        if let Some(rtc) = self.rtc.take() {
            spawn_task(async move {
                rtc.close().await;
            });
        }
    }
}

async fn run_call(
    handle: i64,
    user_id: i64,
    mut rx: UnboundedReceiver<LoopEv>,
    tx: UnboundedSender<LoopEv>,
) {
    let mut ctx = CallContext {
        handle,
        user_id,
        tx: tx.clone(),
        stop: Arc::new(AtomicBool::new(false)),
        stop_audio: Arc::new(AtomicBool::new(false)),
        stop_camera: Arc::new(AtomicBool::new(false)),
        camera_started: false,
        mute: Arc::new(AtomicBool::new(false)),
        is_outgoing: None,
        dh: None,
        cipher: None,
        pending_raw: Vec::new(),
        pending_out_plain: Vec::new(),
        video_enabled: false,
        negotiation: ContentNegotiation::new(),
        local_audio_ssrc: signaling::random_ssrc(),
        local_video_ssrc: signaling::random_ssrc().wrapping_add(1) & 0x7fff_ffff,
        rtc: None,
        remote_setup: None,
        pending_candidates: Vec::new(),
        peer_audio_ssrc: 0,
        peer_video_ssrc: 0,
        remote_applied: false,
        local_initial_sent: false,
        local_negotiate_sent: false,
        media_started: false,
        playback: None,
        audio_decoder: None,
        audio_rx: None,
        audio_started: false,
        video_encoder: None,
        video_decoder: None,
        last_frame_ms: 0,
        last_video_rx_ms: 0,
        video_rx_buf: Vec::new(),
        video_rx_ts: 0,
    };
    while let Some(ev) = rx.recv().await {
        if ctx.stop.load(Ordering::Relaxed) && !matches!(ev, LoopEv::Cmd(Command::Stop)) {
            // 允许 Stop 清理，其余事件在停止后忽略。
        }
        match ev {
            LoopEv::LocalCandidates(lines) => {
                if !lines.is_empty() {
                    let msg = signaling::candidates(&lines);
                    ctx.emit_encrypted(msg.as_bytes());
                }
            }
            LoopEv::Rtc(sig) => ctx.handle_rtc_signal(sig).await,
            LoopEv::Cmd(cmd) => match cmd {
                Command::InitExchange {
                    g,
                    p,
                    random,
                    ga_hash,
                    reply,
                } => {
                    let cfg = CallDhConfig {
                        g: g.max(0) as u32,
                        p,
                        random,
                    };
                    let res = if let Some(hash) = ga_hash.filter(|h| !h.is_empty()) {
                        match CalleeDh::new(cfg, &hash) {
                            Ok(dh) => {
                                let own = dh.g_b().to_vec();
                                ctx.is_outgoing = Some(false);
                                ctx.dh = Some(DhState::Callee {
                                    dh,
                                    peer_ga_hash: hash,
                                    own: own.clone(),
                                });
                                Ok(own)
                            }
                            Err(e) => Err(e),
                        }
                    } else {
                        match CallerDh::new(cfg) {
                            Ok(dh) => {
                                let own = dh.g_a().to_vec();
                                ctx.is_outgoing = Some(true);
                                ctx.dh = Some(DhState::Caller(dh));
                                Ok(own)
                            }
                            Err(e) => Err(e),
                        }
                    };
                    let _ = reply.send(res);
                }
                Command::ExchangeKeys {
                    peer,
                    fingerprint,
                    reply,
                } => {
                    let computed = match ctx.dh.as_ref() {
                        Some(DhState::Caller(dh)) => dh.compute_key(&peer).map(|(k, fp)| (k, fp, true)),
                        Some(DhState::Callee { dh, peer_ga_hash, .. }) => dh
                            .compute_key(&peer, peer_ga_hash)
                            .map(|(k, fp)| (k, fp, false)),
                        None => Err("通话密钥交换尚未初始化".to_string()),
                    };
                    let result: Result<(i64, Vec<u8>), String> = match computed {
                        Ok((key, fp, is_caller)) => {
                            if !is_caller && fingerprint != 0 && fingerprint != fp {
                                Err("对方通话密钥指纹不一致".to_string())
                            } else {
                                match SignalingCipher::new(&key, is_caller) {
                                    Ok(cipher) => {
                                        ctx.cipher = Some(cipher);
                                        ctx.flush_pending_out();
                                        let pending = std::mem::take(&mut ctx.pending_raw);
                                        for data in pending {
                                            ctx.handle_incoming_raw(data).await;
                                        }
                                        let own = match ctx.dh.as_ref() {
                                            Some(DhState::Caller(d)) => d.g_a().to_vec(),
                                            Some(DhState::Callee { own, .. }) => own.clone(),
                                            None => Vec::new(),
                                        };
                                        Ok((fp, own))
                                    }
                                    Err(e) => Err(e),
                                }
                            }
                        }
                        Err(e) => Err(e),
                    };
                    let _ = reply.send(result);
                }
                Command::SetAudio { video, reply } => {
                    if ctx.audio_started {
                        ctx.video_enabled = video;
                        if video && ctx.video_encoder.is_none() {
                            ctx.video_encoder = video::VideoEncoder::new(
                                video::VIDEO_WIDTH,
                                video::VIDEO_HEIGHT,
                            )
                            .ok();
                        }
                        let _ = reply.send(Ok(()));
                        continue;
                    }
                    let playback = Arc::new(Mutex::new(VecDeque::<f32>::new()));
                    let (opus_tx, opus_rx) = mpsc::unbounded_channel::<Bytes>();
                    let stop_audio = Arc::new(AtomicBool::new(false));
                    ctx.stop_audio = stop_audio.clone();
                    let res = audio::spawn_audio_io(
                        ctx.mute.clone(),
                        opus_tx,
                        playback.clone(),
                        stop_audio,
                    );
                    match res {
                        Ok(()) => {
                            ctx.playback = Some(playback);
                            ctx.audio_rx = Some(opus_rx);
                            ctx.audio_started = true;
                            ctx.video_enabled = video;
                            if video {
                                match video::VideoEncoder::new(video::VIDEO_WIDTH, video::VIDEO_HEIGHT) {
                                    Ok(enc) => ctx.video_encoder = Some(enc),
                                    Err(e) => {
                                        ctx.stop_audio.store(true, Ordering::Relaxed);
                                        ctx.audio_started = false;
                                        ctx.playback = None;
                                        ctx.audio_rx = None;
                                        let _ = reply.send(Err(e));
                                        continue;
                                    }
                                }
                                let stop_camera = Arc::new(AtomicBool::new(false));
                                match crate::calls::camera::start_capture(handle, user_id, stop_camera.clone()) {
                                    Ok(()) => {
                                        ctx.stop_camera = stop_camera;
                                        ctx.camera_started = true;
                                    }
                                    Err(e) => {
                                        ctx.stop_audio.store(true, Ordering::Relaxed);
                                        ctx.stop_camera.store(true, Ordering::Relaxed);
                                        ctx.audio_started = false;
                                        ctx.playback = None;
                                        ctx.audio_rx = None;
                                        ctx.video_encoder = None;
                                        let _ = reply.send(Err(e));
                                        continue;
                                    }
                                }
                            }
                            let _ = reply.send(Ok(()));
                        }
                        Err(e) => {
                            let _ = reply.send(Err(e));
                        }
                    }
                }
                Command::Connect {
                    connections,
                    p2p_allowed: _p2p_allowed,
                    reply,
                } => {
                    if ctx.cipher.is_none() {
                        let _ = reply.send(Err("通话密钥尚未交换完成".to_string()));
                        continue;
                    }
                    if ctx.rtc.is_some() {
                        let _ = reply.send(Ok(()));
                        continue;
                    }
                    let bind_ip = primary_local_ip();
                    let is_outgoing = ctx.is_outgoing.unwrap_or(true);
                    match RtcSession::new(is_outgoing, ctx.video_enabled, &connections, &bind_ip).await
                    {
                        Ok(mut rtc) => {
                            let rtc_rx = std::mem::replace(
                                &mut rtc.rx,
                                mpsc::unbounded_channel::<RtcSignal>().1,
                            );
                            let rtc = Arc::new(rtc);
                            ctx.rtc = Some(rtc.clone());
                            // 后台轮询本地 ICE 候选并作为 Candidates 信令发给对端。
                            {
                                let rtc_poll = rtc.clone();
                                let ev_tx = ctx.tx.clone();
                                let stop_poll = ctx.stop.clone();
                                spawn_task(async move {
                                    let mut sent: std::collections::HashSet<String> = std::collections::HashSet::new();
                                    for _ in 0..80 {
                                        tokio::time::sleep(Duration::from_millis(100)).await;
                                        if stop_poll.load(Ordering::Relaxed) {
                                            break;
                                        }
                                        let lines = rtc_poll.local_candidate_lines().await;
                                        let mut fresh = Vec::new();
                                        for l in lines {
                                            if sent.insert(l.clone()) {
                                                fresh.push(l);
                                            }
                                        }
                                        if !fresh.is_empty() {
                                            let _ = ev_tx.send(LoopEv::LocalCandidates(fresh));
                                        }
                                    }
                                });
                            }
                            // 转发 WebRTC 事件到通话主循环。
                            let ev_tx = ctx.tx.clone();
                            spawn_task(async move {
                                let mut rtc_rx = rtc_rx;
                                while let Some(sig) = rtc_rx.recv().await {
                                    if ev_tx.send(LoopEv::Rtc(sig)).is_err() {
                                        break;
                                    }
                                }
                            });
                            if is_outgoing {
                                ctx.send_initial_setup("actpass");
                            }
                            let _ = reply.send(Ok(()));
                        }
                        Err(e) => {
                            let _ = reply.send(Err(e));
                        }
                    }
                }
                Command::IncomingSignaling(data) => {
                    ctx.handle_incoming_raw(data).await;
                }
                Command::SetMute(muted) => {
                    ctx.handle_set_mute(muted);
                }
                Command::Stop => {
                    ctx.stop_all();
                    break;
                }
            },
        }
    }
    ctx.stop_all();
}

fn spawn_task<F>(fut: F)
where
    F: std::future::Future<Output = ()> + Send + 'static,
{
    if let Ok(rt) = runtime() {
        rt.spawn(fut);
    }
}

fn fit_size(sw: u32, sh: u32, max_w: u32, max_h: u32) -> (u32, u32) {
    if sw == 0 || sh == 0 {
        return (0, 0);
    }
    if sw * max_h <= sh * max_w {
        let w = (sw as u64 * max_h as u64 / sh as u64).max(1) as u32;
        (w & !1, max_h & !1)
    } else {
        let h = (sh as u64 * max_w as u64 / sw as u64).max(1) as u32;
        (max_w & !1, h & !1)
    }
}

fn local_video_frame(width: u32, height: u32, seq: u64) -> Vec<u8> {
    // 没有可用摄像头时的本地画面：平滑渐变，保证对端能看到视频流并用于自检。
    let mut rgba = vec![0u8; (width * height * 4) as usize];
    let w = width as usize;
    let h = height as usize;
    for y in 0..h {
        for x in 0..w {
            let i = (y * w + x) * 4;
            let phase = seq.wrapping_mul(3) as u32;
            rgba[i] = ((x * 255 / w.max(1)) as u32 + phase).wrapping_sub((y * 40 / h.max(1)) as u32) as u8;
            rgba[i + 1] = (y * 255 / h.max(1)) as u8;
            rgba[i + 2] = (255 - (x * 255 / w.max(1)) as u32 + phase / 2) as u8;
            rgba[i + 3] = 255;
        }
    }
    rgba
}

fn now_millis() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

fn base64_encode(data: &[u8]) -> String {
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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::json::parse_json;

    const TEST_P_HEX: &str = "\
FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E08\
8A67CC74020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B\
302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9\
A637ED6B0BFF5CB6F406B7EDEE386BFB5A899FA5AE9F24117C4B1FE6\
49286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8\
FD24CF5F83655D23DCA3AD961C62F356208552BB9ED529077096966D\
670C354E4ABC9804F1746C08CA18217C32905E462E36CE3BE39E772C\
180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF695581718\
3995497CEA956AE515D2261898FA051015728E5A8AACAA68FFFFFFFF\
FFFFFFFF";

    fn hex(s: &str) -> Vec<u8> {
        let clean: String = s.chars().filter(|c| c.is_ascii_hexdigit()).collect();
        (0..clean.len() / 2)
            .map(|i| u8::from_str_radix(&clean[i * 2..i * 2 + 2], 16).unwrap())
            .collect()
    }

    fn unhex(s: &str) -> Vec<u8> {
        hex(s)
    }

    #[test]
    fn rust_engine_loopback_signaling_and_media_connect() {
        std::env::set_var("NAGIGRAM_RTC_BIND_IP", "127.0.0.1");
        let p = hex(TEST_P_HEX);
        let random: Vec<u8> = (0..256).map(|i| (i as u8).wrapping_mul(29)).collect();
        let h_caller = 91_001i64;
        let h_callee = 91_002i64;
        let user_caller = 7001i64;
        let user_callee = 7002i64;

        create_call(h_caller, user_caller).unwrap();
        create_call(h_callee, user_callee).unwrap();

        let ga = init_exchange(h_caller, user_caller, 2, &p, &random, None).unwrap();
        let ga_hash = crate::calls::g_a_hash(&ga);
        let gb = init_exchange(h_callee, user_callee, 2, &p, &random, Some(&ga_hash)).unwrap();

        let (fp1, own_ga) = exchange_keys(h_caller, user_caller, &gb, 0).unwrap();
        assert_eq!(own_ga, ga);
        let (fp2, _) = exchange_keys(h_callee, user_callee, &ga, fp1).unwrap();
        assert_eq!(fp1, fp2);

        connect(h_caller, user_caller, &[], true).unwrap();
        connect(h_callee, user_callee, &[], true).unwrap();

        let mut caller_connected = false;
        let mut callee_connected = false;
        let deadline = Instant::now() + Duration::from_secs(15);
        while Instant::now() < deadline && !(caller_connected && callee_connected) {
            std::thread::sleep(Duration::from_millis(50));
            let drained: Vec<String> = {
                let mut q = crate::events().lock().unwrap();
                q.drain(..).collect()
            };
            for env in drained {
                let Ok(json) = parse_json(&env) else { continue };
                let h = json.get("h").and_then(|v| v.as_i64()).unwrap_or(0);
                let Some(d) = json.get("d") else { continue };
                let typ = d.text_of("@type");
                if typ != "updateCallEngine" {
                    continue;
                }
                let event = d.text_of("event");
                if event == "connection" && d.get("state").and_then(|v| v.as_i64()) == Some(1) {
                    if h == h_caller {
                        caller_connected = true;
                    }
                    if h == h_callee {
                        callee_connected = true;
                    }
                }
                if event == "signaling" {
                    let data = unhex(&d.text_of("data_hex"));
                    let (target_h, target_user) = if h == h_caller {
                        (h_callee, user_callee)
                    } else {
                        (h_caller, user_caller)
                    };
                    let _ = send_signaling(target_h, target_user, &data);
                }
            }
        }
        let _ = stop(h_caller, user_caller);
        let _ = stop(h_callee, user_callee);
        assert!(caller_connected, "主叫 WebRTC 未连接");
        assert!(callee_connected, "被叫 WebRTC 未连接");
    }
}
