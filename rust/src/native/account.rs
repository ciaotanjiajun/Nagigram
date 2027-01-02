use std::collections::{HashMap, HashSet, VecDeque};
use std::fs;
use std::io::{Seek, SeekFrom, Write};
use std::path::PathBuf;
use std::sync::mpsc::{Receiver, RecvTimeoutError, TryRecvError};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use crate::calls::{engine, CallDhConfig, CallerDh, CalleeDh, SignalingCipher};
use crate::json::{parse_json, Json};
use crate::mtproto::proxy::ProxyConfig;
use crate::mtproto::secret::{self, DhContext, SecretAction};
use crate::mtproto::rpc::{
    input_channel, input_peer_channel, input_peer_chat, input_peer_empty, input_peer_self, input_peer_user, input_user, input_user_self,
    ClientIdentity, MtClient, RpcError, SavedAuth,
};
use crate::mtproto::schema::{bool_val, bytes, deserialize_object, int, long, obj, object, schema, serialize_tl, string, vec, TlObject, TlValue};
use crate::native::convert::*;

const LIST_MAIN: i32 = 0;
const LIST_ARCHIVE: i32 = 1;

#[derive(Clone)]
pub struct UserRec {
    pub id: i64,
    pub access_hash: i64,
    pub raw: TlObject,
}

#[derive(Clone)]
pub struct ChatRec {
    pub id: i64,
    pub kind: i32, // 0 private, 1 basic group, 2 supergroup/channel
    pub inner_id: i64,
    pub access_hash: i64,
    pub title: String,
    pub raw: TlObject,
    pub pinned: bool,
    pub unread: i32,
    pub marked_unread: bool,
    pub archived: bool,
    pub order: i64,
    pub last_message: Option<Json>,
    pub last_date: i32,
    pub last_message_id: i32,
    pub is_channel: bool,
    pub is_member: bool,
    pub muted_until: i32,
    pub notify_show_previews: bool,
}

pub struct QrState {
    pub token: Vec<u8>,
    pub expires: i32,
}

pub struct NativeAccount {
    pub handle: i64,
    pub api_id: i32,
    pub api_hash: String,
    pub account_dir: PathBuf,
    pub identity: ClientIdentity,
    pub client: Option<MtClient>,
    /// 用户/文件所在 DC 与主 DC 不同时使用的媒体连接池。
    pub media_clients: HashMap<i32, MtClient>,
    pub auth_state: String,
    pub phone: String,
    pub phone_code_hash: String,
    pub code_info: Option<Json>,
    pub qr: Option<QrState>,
    pub me_id: i64,
    pub users: HashMap<i64, UserRec>,
    pub chats: HashMap<i64, ChatRec>,
    pub pending_me: Option<TlObject>,
    pub files: HashMap<i64, FileLoc>,
    /// 文件位置索引有变更，等待写回 file_locations.json。
    pub files_dirty: bool,
    /// 通过头像资料接口解析出的文件：失败后丢弃位置缓存，下次重新取最新 file_reference。
    pub profile_files: HashSet<i64>,
    pub password_algo: Option<TlObject>,
    pub password_srp_id: i64,
    pub password_srp_b: Vec<u8>,
    pub password_hint: String,
    pub email_address: String,
    pub email_pattern: String,
    pub email_code_length: i32,
    pub qr_next_poll: i32,
    pub stream_downloads: Vec<StreamTask>,
    pub message_cache: HashMap<(i64, i32), TlObject>,
    pub proxies: Vec<LocalProxyEntry>,
    pub next_proxy_id: i32,
    pub proxy: Option<ProxyConfig>,
    pub secret_chats: HashMap<i32, SecretChatState>,
    pub pending_secrets: HashMap<i32, PendingSecret>,
    pub secret_history: HashMap<i32, Vec<Json>>,
    pub secret_sent: HashMap<i32, VecDeque<(i32, Vec<u8>)>>,
    pub dh_config: Option<(u32, Vec<u8>, i32)>,
    /// 内联 @gif 机器人的 user_id 与 access_hash 缓存。
    pub gif_bot: Option<(i64, i64)>,
    calls: HashMap<i64, CallSession>,
    /// 最近通话本地缓存（由各私聊的 messageCall 搜索结果汇总）。
    call_cache: Vec<Json>,
    call_cache_loaded: bool,
    /// Telegram updates 状态（pts/qts/date/seq）用于断线、后台恢复后的 updates.getDifference 补齐。
    updates_pts: i32,
    updates_qts: i32,
    updates_date: i32,
    updates_seq: i32,
    updates_state_dirty: bool,
    updates_state_saved_at: i64,
    channel_pts: HashMap<i64, i32>,
    pending_channel_syncs: Vec<(i64, i32)>,
    need_updates_sync: bool,
    next_updates_sync_at: i64,
    next_reconnect_at: i64,
    /// 最近一次发送应用层心跳的时间，避免长时间空闲被 Telegram 服务端回收会话。
    last_ping_at: i64,
}

#[derive(Clone)]
pub struct SecretChatState {
    pub id: i32,
    pub access_hash: i64,
    pub user_id: i64,
    pub title: String,
    pub auth_key: [u8; 256],
    pub admin: bool,
    pub in_seq_no: i32,
    pub out_seq_no: i32,
    pub layer: i32,
    pub ttl: i32,
    pub ttr: i32,
    pub updated_at: i64,
    pub next_msg_id: i32,
    /// 密钥轮换状态：0 空闲，1 已发 RequestKey 等 AcceptKey，2 已发 AcceptKey 等 CommitKey
    pub rekey_state: u8,
    pub rekey_exchange_id: i64,
    /// RequestKey 阶段保存私钥；Accepted 阶段保存新 auth_key
    pub rekey_temp: Vec<u8>,
}

impl SecretChatState {
    fn wire_in_seq_no(&self) -> i32 {
        self.in_seq_no * 2 + if self.admin { 0 } else { 1 }
    }
    fn wire_out_seq_no(&self) -> i32 {
        self.out_seq_no * 2 + if self.admin { 1 } else { 0 }
    }
}

#[derive(Clone)]
pub struct PendingSecret {
    pub id: i32,
    pub access_hash: i64,
    pub user_id: i64,
    pub title: String,
    pub ctx: DhContext,
}

enum CallDhState {
    Caller(CallerDh),
    Callee(CalleeDh),
}

struct CallSession {
    id: i64,
    access_hash: i64,
    user_id: i64,
    video: bool,
    outgoing: bool,
    state: String,
    peer_g_a_hash: Vec<u8>,
    peer_g_b: Vec<u8>,
    peer_g_a_or_b: Vec<u8>,
    dh: Option<CallDhState>,
    cipher: Option<SignalingCipher>,
    /// 为 true 时 DH 交换与信令加解密由 Rust 通话媒体引擎负责，
    /// Rust 只透传原始信令与电话 RPC。
    external: bool,
    key_fingerprint: i64,
    started: i32,
    connections: Vec<Json>,
}

#[derive(Clone)]
pub struct LocalProxyEntry {
    pub id: i32,
    pub host: String,
    pub port: u16,
    pub secret_hex: String,
    pub is_enabled: bool,
    pub last_used_date: i32,
}

#[derive(Clone)]
pub struct StreamTask {
    pub fid: i64,
    pub next_offset: i64,
}

#[derive(Clone)]
pub struct SecretFileCrypto {
    pub key: [u8; 32],
    pub iv: [u8; 32],
    pub cipher_size: i64,
}

#[derive(Clone)]
pub struct FileLoc {
    pub location: TlObject,
    pub size: i64,
    pub path: PathBuf,
    pub kind: i32,
    pub decrypt: Option<SecretFileCrypto>,
    /// 文件所在 DC；0 表示与主连接相同/未知，>0 时直接走对应媒体连接，减少一次 FILE_MIGRATE 往返。
    pub dc_id: i32,
}

fn now_secs() -> i32 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs() as i32).unwrap_or(0)
}

fn file_migrate_dc(message: &str) -> Option<i32> {
    let marker = "FILE_MIGRATE_";
    let idx = message.find(marker)?;
    let rest = &message[idx + marker.len()..];
    let digits: String = rest.chars().take_while(|c| c.is_ascii_digit()).collect();
    if digits.is_empty() { return None; }
    digits.parse::<i32>().ok().filter(|dc| (1..=5).contains(dc))
}

fn random_i64() -> i64 {
    let mut n = [0u8; 8];
    let _ = fs::File::open("/dev/urandom").and_then(|mut f| {
        use std::io::Read;
        f.read_exact(&mut n)
    });
    i64::from_le_bytes(n)
}

fn emit(h: i64, v: Json) {
    crate::enqueue_event(h, v);
}

fn image_dimensions(data: &[u8]) -> Option<(i32, i32)> {
    if data.len() >= 24 && &data[..8] == b"\x89PNG\r\n\x1a\n" {
        let w = u32::from_be_bytes([data[16], data[17], data[18], data[19]]) as i32;
        let h = u32::from_be_bytes([data[20], data[21], data[22], data[23]]) as i32;
        if w > 0 && h > 0 { return Some((w, h)); }
    }
    if data.len() >= 10 && (&data[..6] == b"GIF87a" || &data[..6] == b"GIF89a") {
        let w = u16::from_le_bytes([data[6], data[7]]) as i32;
        let h = u16::from_le_bytes([data[8], data[9]]) as i32;
        if w > 0 && h > 0 { return Some((w, h)); }
    }
    if data.len() >= 4 && data[0] == 0xff && data[1] == 0xd8 {
        let mut i = 2usize;
        while i + 9 < data.len() {
            if data[i] != 0xff { i += 1; continue; }
            let mut marker = data[i + 1];
            while marker == 0xff && i + 2 < data.len() { i += 1; marker = data[i + 1]; }
            if marker == 0xd8 || marker == 0x01 || (0xd0..=0xd7).contains(&marker) { i += 2; continue; }
            if marker == 0xd9 || marker == 0xda { break; }
            let seg_len = u16::from_be_bytes([data[i + 2], data[i + 3]]) as usize;
            if seg_len < 2 { break; }
            if (0xc0..=0xcf).contains(&marker) && marker != 0xc4 && marker != 0xc8 && marker != 0xcc {
                if i + 9 < data.len() {
                    let h = u16::from_be_bytes([data[i + 5], data[i + 6]]) as i32;
                    let w = u16::from_be_bytes([data[i + 7], data[i + 8]]) as i32;
                    if w > 0 && h > 0 { return Some((w, h)); }
                }
            }
            i += 2 + seg_len;
        }
    }
    None
}

impl NativeAccount {
    pub fn new(handle: i64, api_id: i32, api_hash: String, data_dir: &str, account_key: &str, identity: ClientIdentity) -> Self {
        let account_dir = PathBuf::from(data_dir).join("accounts").join(account_key);
        let _ = fs::create_dir_all(&account_dir);
        let mut acc = Self {
            handle,
            api_id,
            api_hash,
            account_dir,
            identity,
            client: None,
            media_clients: HashMap::new(),
            auth_state: String::new(),
            phone: String::new(),
            phone_code_hash: String::new(),
            code_info: None,
            qr: None,
            me_id: 0,
            users: HashMap::new(),
            chats: HashMap::new(),
            pending_me: None,
            files: HashMap::new(),
            files_dirty: false,
            profile_files: HashSet::new(),
            password_algo: None,
            password_srp_id: 0,
            password_srp_b: Vec::new(),
            password_hint: String::new(),
            email_address: String::new(),
            email_pattern: String::new(),
            email_code_length: 0,
            qr_next_poll: 0,
            stream_downloads: Vec::new(),
            message_cache: HashMap::new(),
            proxies: Vec::new(),
            next_proxy_id: 1,
            proxy: None,
            secret_chats: HashMap::new(),
            pending_secrets: HashMap::new(),
            secret_history: HashMap::new(),
            secret_sent: HashMap::new(),
            dh_config: None,
            gif_bot: None,
            calls: HashMap::new(),
            call_cache: Vec::new(),
            call_cache_loaded: false,
            updates_pts: 0,
            updates_qts: 0,
            updates_date: 0,
            updates_seq: 0,
            updates_state_dirty: false,
            updates_state_saved_at: 0,
            channel_pts: HashMap::new(),
            pending_channel_syncs: Vec::new(),
            need_updates_sync: false,
            next_updates_sync_at: 0,
            next_reconnect_at: 0,
            last_ping_at: 0,
        };
        acc.load_file_index();
        acc.load_updates_state();
        acc
    }

    fn proxy_path(&self) -> PathBuf {
        self.account_dir.join("mtproxy_proxy.txt")
    }

    fn save_proxy(&self) {
        match self.proxy.as_ref() {
            Some(p) => {
                let text = format!("{}\n{}\n{}\n", p.host, p.port, p.secret_hex);
                let _ = fs::write(self.proxy_path(), text);
            }
            None => {
                let _ = fs::remove_file(self.proxy_path());
            }
        }
    }

    fn auth_path(&self) -> PathBuf {
        self.account_dir.join("mtproto_auth.bin")
    }

    fn debug_log(&self, line: &str) {
        let data_dir = self
            .account_dir
            .parent()
            .and_then(|p| p.parent())
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_default();
        crate::append_log(&data_dir, line);
    }

    fn emit_auth(&mut self, state: &str) {
        self.emit_auth_state(state, Vec::new());
    }

    fn emit_auth_state(&mut self, state: &str, extra: Vec<(&str, Json)>) {
        self.auth_state = state.to_string();
        let mut st = Json::obj(vec![("@type", state.into())]);
        for (k, v) in extra { st.set(k, v); }
        emit(self.handle, Json::obj(vec![
            ("@type", "updateAuthorizationState".into()),
            ("authorization_state", st),
        ]));
    }

    fn emit_conn(&self, state: &str) {
        emit(self.handle, Json::obj(vec![
            ("@type", "updateConnectionState".into()),
            ("state", Json::obj(vec![("@type", state.into())])),
        ]));
    }

    fn current_saved(&self) -> Option<SavedAuth> {
        let c = self.client.as_ref()?;
        Some(SavedAuth {
            dc_id: c.dc_id,
            auth_key: self.client.as_ref()?.session.key_bytes(),
            first_salt: c.session.salt,
            time_offset: c.session.time_offset,
        })
    }

    fn save_session(&self) {
        if let Some(saved) = self.current_saved() {
            let _ = saved.save(&self.auth_path());
        }
    }

    fn updates_state_path(&self) -> PathBuf {
        self.account_dir.join("updates_state.json")
    }

    fn load_updates_state(&mut self) {
        let Ok(text) = fs::read_to_string(self.updates_state_path()) else { return };
        let Ok(j) = parse_json(&text) else { return };
        self.updates_pts = j.get("pts").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        self.updates_qts = j.get("qts").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        self.updates_date = j.get("date").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        self.updates_seq = j.get("seq").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        if let Some(Json::Obj(map)) = j.get("channels") {
            for (k, v) in map {
                if let (Ok(cid), Some(pts)) = (k.parse::<i64>(), v.as_i64()) {
                    if pts > 0 {
                        self.channel_pts.insert(cid, pts as i32);
                    }
                }
            }
        }
        self.updates_state_dirty = false;
    }

    fn save_updates_state_if_dirty(&mut self) {
        if !self.updates_state_dirty { return; }
        let now = now_secs() as i64;
        if self.updates_state_saved_at > 0 && now - self.updates_state_saved_at < 1 {
            return;
        }
        self.updates_state_saved_at = now;
        let channels = Json::Obj(
            self.channel_pts
                .iter()
                .filter(|(_, pts)| **pts > 0)
                .map(|(cid, pts)| (cid.to_string(), Json::from(*pts)))
                .collect(),
        );
        let j = Json::obj(vec![
            ("pts", self.updates_pts.into()),
            ("qts", self.updates_qts.into()),
            ("date", self.updates_date.into()),
            ("seq", self.updates_seq.into()),
            ("channels", channels),
        ]);
        if let Err(e) = fs::write(self.updates_state_path(), j.to_json_string()) {
            self.debug_log(&format!("保存 updates 状态失败：{e}"));
        } else {
            self.updates_state_dirty = false;
        }
    }

    fn request_updates_sync(&mut self) {
        self.need_updates_sync = true;
        self.next_updates_sync_at = 0;
    }

    fn note_global_pts_update(&mut self, pts: i32, pts_count: i32, date: i32) {
        if pts <= 0 { return; }
        let expected = self.updates_pts.saturating_add(pts_count.max(1));
        if self.updates_pts > 0 && pts > expected {
            self.debug_log(&format!("updates pts 跳跃 {}+{} -> {}，请求 getDifference", self.updates_pts, pts_count.max(1), pts));
            self.request_updates_sync();
            return;
        }
        if pts > self.updates_pts {
            self.updates_pts = pts;
            self.updates_state_dirty = true;
        }
        if date > self.updates_date {
            self.updates_date = date;
            self.updates_state_dirty = true;
        }
    }

    fn note_channel_pts(&mut self, channel_id: i64, pts: i32) {
        if channel_id <= 0 || pts <= 0 { return; }
        let old = self.channel_pts.get(&channel_id).copied().unwrap_or(0);
        if pts > old {
            self.channel_pts.insert(channel_id, pts);
            self.updates_state_dirty = true;
        }
    }

    fn note_channel_pts_update(&mut self, channel_id: i64, pts: i32, pts_count: i32) {
        if channel_id <= 0 || pts <= 0 { return; }
        let old = self.channel_pts.get(&channel_id).copied().unwrap_or(0);
        let expected = old.saturating_add(pts_count.max(1));
        if old > 0 && pts > expected {
            self.debug_log(&format!("频道 updates pts 跳跃 channel={channel_id} {}+{} -> {}，请求 getChannelDifference", old, pts_count.max(1), pts));
            if !self.pending_channel_syncs.iter().any(|(cid, _)| *cid == channel_id) {
                self.pending_channel_syncs.push((channel_id, old));
            }
            return;
        }
        self.note_channel_pts(channel_id, pts);
    }

    fn channel_id_from_update(u: &TlObject) -> Option<i64> {
        if u.has("channel_id") {
            let cid = u.get_i64("channel_id");
            if cid > 0 { return Some(cid); }
        }
        if let Some(peer) = u.get_obj("peer_id") {
            if schema().ctor_name(peer.ctor) == Some("peerChannel") {
                let cid = peer.get_i64("channel_id");
                if cid > 0 { return Some(cid); }
            }
        }
        if let Some(m) = u.get_obj("message") {
            if let Some(peer) = m.get_obj("peer_id") {
                if schema().ctor_name(peer.ctor) == Some("peerChannel") {
                    let cid = peer.get_i64("channel_id");
                    if cid > 0 { return Some(cid); }
                }
            }
        }
        None
    }

    fn apply_updates_state(&mut self, st: &TlObject) {
        let pts = st.get_i32("pts");
        let qts = st.get_i32("qts");
        let date = st.get_i32("date");
        let seq = st.get_i32("seq");
        if pts > 0 { self.updates_pts = pts; }
        if qts > 0 { self.updates_qts = qts; }
        if date > 0 { self.updates_date = date; }
        if seq > 0 { self.updates_seq = seq; }
        self.updates_state_dirty = true;
    }

    fn is_auth_invalid_error(e: &RpcError) -> bool {
        let m = e.message.as_str();
        if m.contains("SESSION_PASSWORD_NEEDED") || m.contains("SESSION_PASSWORD") { return false; }
        if e.code == 401 { return true; }
        m.contains("AUTH_KEY_UNREGISTERED")
            || m.contains("AUTH_KEY_INVALID")
            || m.contains("AUTH_KEY_PERM_EMPTY")
            || m.contains("SESSION_REVOKED")
            || m.contains("SESSION_EXPIRED")
    }

    fn handle_session_expired(&mut self, err: &RpcError) {
        self.debug_log(&format!("登录会话已失效：{} {}", err.code, err.message));
        let _ = fs::remove_file(self.auth_path());
        let _ = fs::remove_file(self.updates_state_path());
        self.client = None;
        self.media_clients.clear();
        self.me_id = 0;
        self.pending_me = None;
        self.users.clear();
        self.chats.clear();
        self.updates_pts = 0;
        self.updates_qts = 0;
        self.updates_date = 0;
        self.updates_seq = 0;
        self.channel_pts.clear();
        self.pending_channel_syncs.clear();
        self.need_updates_sync = false;
        self.emit_error_update(401, "登录已失效，请重新登录");
        self.emit_conn("connectionStateConnecting");
        self.emit_auth("authorizationStateWaitPhoneNumber");
    }

    fn emit_error_update(&self, code: i32, msg: &str) {
        emit(self.handle, Json::obj(vec![
            ("@type", "error".into()),
            ("code", code.into()),
            ("message", msg.into()),
        ]));
    }

    pub fn start(&mut self) {
        self.emit_conn("connectionStateConnecting");
        if let Some(saved) = SavedAuth::load(&self.auth_path()) {
            // 直连 Telegram，不再自动读取上次的 MTProxy 线路。
            let connect_timeout = Duration::from_secs(8);
            match MtClient::reconnect(saved.dc_id, self.api_id, self.identity.clone(), &saved, self.proxy.as_ref(), connect_timeout) {
                Ok(client) => {
                    self.client = Some(client);
                    self.load_secret_chats();
                    self.load_secret_files();
                    self.emit_conn("connectionStateReady");
                    self.emit_auth("authorizationStateReady");
                    self.request_updates_sync();
                    return;
                }
                Err(e) => {
                    self.emit_error_update(-1, &format!("连接 Telegram 失败：{e}"));
                    self.emit_conn("connectionStateConnecting");
                    // 首次连接失败后不能停在 client=None；poll_updates 会按间隔重试已保存的会话。
                    self.next_reconnect_at = now_secs() as i64 + 2;
                }
            }
        } else {
            self.emit_auth("authorizationStateWaitPhoneNumber");
        }
    }

    fn ensure_fresh_client(&mut self) -> Result<(), RpcError> {
        if self.client.is_some() {
            return Ok(());
        }
        match MtClient::connect(2, self.api_id, self.identity.clone(), self.proxy.as_ref(), Duration::from_secs(8)) {
            Ok((client, _)) => {
                self.client = Some(client);
                self.emit_conn("connectionStateReady");
                Ok(())
            }
            Err(e) => Err(RpcError::new(-1, format!("连接 Telegram 失败：{e}"))),
        }
    }

    /// 单次短超时 RPC：用于头像等非关键路径，超时立即返回，不重试、不阻塞会话与历史请求。
    fn call_short(&mut self, request: &TlObject, timeout: Duration) -> Result<TlObject, RpcError> {
        let client = self.client.as_mut().ok_or_else(|| RpcError::new(401, "尚未连接 Telegram"))?;
        let bytes = client.call_raw_timeout(request, timeout)?;
        crate::mtproto::schema::deserialize_object(&bytes)
            .map_err(|e| RpcError::new(-1, format!("解析响应失败：{e}")))
    }

    fn connect_login_dc(&mut self, dc: i32) -> Result<(), RpcError> {
        let old = self.client.take();
        drop(old);
        match MtClient::connect(dc, self.api_id, self.identity.clone(), self.proxy.as_ref(), Duration::from_secs(8)) {
            Ok((client, _)) => {
                self.client = Some(client);
                self.emit_conn("connectionStateReady");
                Ok(())
            }
            Err(e) => Err(RpcError::new(-1, format!("切换登录数据中心 DC{dc} 失败：{e}"))),
        }
    }

    fn call_auth_with_migrate(&mut self, request: &TlObject) -> Result<TlObject, RpcError> {
        let mut last_err: Option<RpcError> = None;
        for attempt in 0..3 {
            self.ensure_fresh_client()?;
            let res = self.client.as_mut().unwrap().call(request);
            match res {
                Ok(r) => return Ok(r),
                Err(e) => {
                    if let Some(dc) = migrate_target_dc(&e.message) {
                        last_err = Some(e);
                        if attempt < 2 {
                            self.connect_login_dc(dc)?;
                            continue;
                        }
                    } else {
                        return Err(e);
                    }
                }
            }
        }
        Err(last_err.unwrap_or_else(|| RpcError::new(-1, "登录数据中心迁移失败")))
    }

    pub fn poll_updates(&mut self) {
        self.poll_qr_if_needed();
        self.ensure_connected_if_needed();
        self.keepalive_if_needed();
        if self.client.is_none() {
            self.save_updates_state_if_dirty();
            return;
        }
        let poll_res = self.client.as_mut().unwrap().poll_once(Duration::from_millis(1));
        if let Err(e) = poll_res {
            if Self::is_reconnectable_error(&e) {
                let _ = self.reconnect_client();
                self.save_updates_state_if_dirty();
                return;
            }
            self.emit_error_update(e.code, &e.message);
        }
        let updates = match self.client.as_mut() {
            Some(c) => c.take_pending_updates(),
            None => Vec::new(),
        };
        for raw in updates {
            self.process_update_bytes(&raw);
        }
        if self.need_updates_sync {
            let now = now_secs() as i64;
            if now >= self.next_updates_sync_at {
                self.sync_updates_difference();
            }
        }
        while let Some((channel_id, pts)) = self.pending_channel_syncs.pop() {
            self.sync_channel_difference(channel_id, pts);
        }
        // getState/getDifference 等 RPC 期间到达的更新也尽快处理。
        let more = match self.client.as_mut() {
            Some(c) => c.take_pending_updates(),
            None => Vec::new(),
        };
        for raw in more {
            self.process_update_bytes(&raw);
        }
        self.save_updates_state_if_dirty();
    }

    /// Telegram 服务端约 75 秒收不到客户端消息就会回收会话；没有应用层心跳时，
    /// 移动网络或代理链路下连接会静默失效，表现就是一直收不到新推送，重新进入会话触发 RPC 才刷新。
    /// 每 25 秒发送一次 ping_delay_disconnect，让服务端保持会话并把断线尽快暴露给重连逻辑。
    fn keepalive_if_needed(&mut self) {
        if self.client.is_none() || self.auth_state != "authorizationStateReady" {
            return;
        }
        let now = now_secs() as i64;
        if self.last_ping_at > 0 && now - self.last_ping_at < 25 {
            return;
        }
        self.last_ping_at = now;
        let ping = obj("ping_delay_disconnect", vec![
            ("ping_id", long(random_i64())),
            ("disconnect_delay", int(75)),
        ]);
        if let Err(e) = self.call(ping) {
            self.debug_log(&format!("心跳 ping 失败：{} {}", e.code, e.message));
        }
    }

    fn ensure_connected_if_needed(&mut self) {
        if self.client.is_some() { return; }
        if self.auth_state.starts_with("authorizationStateWait") && self.auth_state != "authorizationStateWaitOtherDeviceConfirmation" {
            return;
        }
        if SavedAuth::load(&self.auth_path()).is_none() { return; }
        let now = now_secs() as i64;
        if now < self.next_reconnect_at { return; }
        self.next_reconnect_at = now + 3;
        match self.reconnect_client() {
            Ok(()) => {
                self.debug_log("后台重连成功");
                self.request_updates_sync();
            }
            Err(e) => {
                self.debug_log(&format!("后台重连失败，稍后重试：{}", e.message));
            }
        }
    }

    fn sync_updates_difference(&mut self) {
        if self.client.is_none() { return; }
        if self.updates_pts <= 0 || self.updates_date <= 0 {
            match self.call(obj("updates.getState", vec![])) {
                Ok(res) if ctor_is(&res, "updates.state") => {
                    self.apply_updates_state(&res);
                }
                Ok(_) => {}
                Err(e) => {
                    if Self::is_auth_invalid_error(&e) {
                        self.handle_session_expired(&e);
                        return;
                    }
                    self.need_updates_sync = true;
                    self.next_updates_sync_at = now_secs() as i64 + 5;
                    self.debug_log(&format!("updates.getState 失败：{} {}", e.code, e.message));
                    return;
                }
            }
        }
        for _ in 0..16 {
            let req = obj("updates.getDifference", vec![
                ("pts", int(self.updates_pts)),
                ("date", int(self.updates_date)),
                ("qts", int(self.updates_qts)),
            ]);
            let res = match self.call(req) {
                Ok(r) => r,
                Err(e) => {
                    if Self::is_auth_invalid_error(&e) {
                        self.handle_session_expired(&e);
                        return;
                    }
                    self.need_updates_sync = true;
                    self.next_updates_sync_at = now_secs() as i64 + 5;
                    self.debug_log(&format!("updates.getDifference 失败：{} {}", e.code, e.message));
                    return;
                }
            };
            let cname = schema().ctor_name(res.ctor).unwrap_or("");
            match cname {
                "updates.differenceEmpty" => {
                    let date = res.get_i32("date");
                    let seq = res.get_i32("seq");
                    if date > self.updates_date { self.updates_date = date; }
                    if seq > self.updates_seq { self.updates_seq = seq; }
                    self.updates_state_dirty = true;
                    self.need_updates_sync = false;
                    self.next_updates_sync_at = 0;
                    return;
                }
                "updates.difference" | "updates.differenceSlice" => {
                    self.handle_common_result(&res);
                    let new_messages: Vec<TlObject> = res
                        .get_vec("new_messages")
                        .map(|v| v.iter().filter_map(|x| match x { TlValue::Object(o) => Some(o.clone()), _ => None }).collect())
                        .unwrap_or_default();
                    for m in &new_messages {
                        self.emit_difference_message(m);
                    }
                    let other_updates: Vec<TlObject> = res
                        .get_vec("other_updates")
                        .map(|v| v.iter().filter_map(|x| match x { TlValue::Object(o) => Some(o.clone()), _ => None }).collect())
                        .unwrap_or_default();
                    for n in &other_updates {
                        self.process_tl_update(n);
                    }
                    let state = if cname == "updates.differenceSlice" {
                        res.get_obj("intermediate_state")
                    } else {
                        res.get_obj("state")
                    };
                    if let Some(st) = state {
                        self.apply_updates_state(st);
                    }
                    if cname == "updates.difference" {
                        self.need_updates_sync = false;
                        self.next_updates_sync_at = 0;
                        return;
                    }
                }
                "updates.differenceTooLong" => {
                    let pts = res.get_i32("pts");
                    self.debug_log(&format!("updates.differenceTooLong pts={pts}，重新获取状态"));
                    if pts > 0 {
                        self.updates_pts = pts;
                        self.updates_state_dirty = true;
                    }
                    match self.call(obj("updates.getState", vec![])) {
                        Ok(state) if ctor_is(&state, "updates.state") => self.apply_updates_state(&state),
                        Ok(_) => {}
                        Err(e) if Self::is_auth_invalid_error(&e) => {
                            self.handle_session_expired(&e);
                            return;
                        }
                        Err(_) => {}
                    }
                    self.need_updates_sync = false;
                    self.next_updates_sync_at = 0;
                    return;
                }
                _ => {
                    self.need_updates_sync = false;
                    self.next_updates_sync_at = 0;
                    return;
                }
            }
        }
        self.need_updates_sync = false;
        self.next_updates_sync_at = 0;
    }

    fn emit_difference_message(&mut self, m: &TlObject) {
        let chat_id = m.get_obj("peer_id").map(peer_chat_id).unwrap_or(0);
        let msg_id = m.get_i32("id");
        let already = chat_id != 0 && msg_id > 0 && self.message_cache.contains_key(&(chat_id, msg_id));
        self.ingest_tl_message(m, true);
        if already { return; }
        let jm = self.message_json_cached(m);
        emit(self.handle, Json::obj(vec![
            ("@type", "updateNewMessage".into()),
            ("message", jm),
        ]));
    }

    fn sync_channel_difference(&mut self, channel_id: i64, mut pts: i32) {
        if self.client.is_none() || channel_id <= 0 { return; }
        let chat_id = -1_000_000_000_000i64 - channel_id;
        let Some(rec) = self.chats.get(&chat_id).cloned() else { return };
        if rec.kind != 2 || rec.access_hash == 0 { return; }
        if pts <= 0 {
            pts = self.channel_pts.get(&channel_id).copied().unwrap_or(1);
        }
        for _ in 0..8 {
            let req = obj("updates.getChannelDifference", vec![
                ("channel", object(input_channel(channel_id, rec.access_hash))),
                ("filter", object(obj("channelMessagesFilterEmpty", vec![]))),
                ("pts", int(pts)),
                ("limit", int(100)),
            ]);
            let res = match self.call(req) {
                Ok(r) => r,
                Err(e) => {
                    if Self::is_auth_invalid_error(&e) {
                        self.handle_session_expired(&e);
                        return;
                    }
                    self.debug_log(&format!("updates.getChannelDifference 失败 channel={channel_id}：{} {}", e.code, e.message));
                    return;
                }
            };
            let cname = schema().ctor_name(res.ctor).unwrap_or("");
            match cname {
                "updates.channelDifferenceEmpty" => {
                    self.note_channel_pts(channel_id, res.get_i32("pts"));
                    return;
                }
                "updates.channelDifference" => {
                    self.handle_common_result(&res);
                    let new_messages: Vec<TlObject> = res
                        .get_vec("new_messages")
                        .map(|v| v.iter().filter_map(|x| match x { TlValue::Object(o) => Some(o.clone()), _ => None }).collect())
                        .unwrap_or_default();
                    for m in &new_messages {
                        self.emit_difference_message(m);
                    }
                    let other_updates: Vec<TlObject> = res
                        .get_vec("other_updates")
                        .map(|v| v.iter().filter_map(|x| match x { TlValue::Object(o) => Some(o.clone()), _ => None }).collect())
                        .unwrap_or_default();
                    for n in &other_updates {
                        self.process_tl_update(n);
                    }
                    let new_pts = res.get_i32("pts");
                    if new_pts > 0 { self.note_channel_pts(channel_id, new_pts); }
                    if res.get_bool("final") { return; }
                    if new_pts <= 0 || new_pts <= pts { return; }
                    pts = new_pts;
                }
                "updates.channelDifferenceTooLong" => {
                    self.handle_common_result(&res);
                    let new_messages: Vec<TlObject> = res
                        .get_vec("messages")
                        .map(|v| v.iter().filter_map(|x| match x { TlValue::Object(o) => Some(o.clone()), _ => None }).collect())
                        .unwrap_or_default();
                    for m in &new_messages {
                        self.emit_difference_message(m);
                    }
                    return;
                }
                _ => return,
            }
        }
    }

    fn process_update_bytes(&mut self, raw: &[u8]) {
        let Ok(u) = crate::mtproto::schema::deserialize_object(raw) else { return };
        self.process_tl_update(&u);
    }

    fn handle_short_message(&mut self, u: &TlObject, is_chat: bool) {
        self.note_global_pts_update(u.get_i32("pts"), u.get_i32("pts_count"), u.get_i32("date"));
        let out = u.get_bool("out");
        let id = u.get_i32("id");
        let date = u.get_i32("date");
        if id <= 0 { return; }
        let sender_uid = if out {
            0
        } else if is_chat {
            u.get_i64("from_id")
        } else {
            u.get_i64("user_id")
        };
        if sender_uid > 0 && sender_uid != self.me_id && !self.users.contains_key(&sender_uid) {
            // 先向服务器补全发送者资料，失败时才落占位用户
            let _ = self.fetch_user(sender_uid, 0);
            if !self.users.contains_key(&sender_uid) {
                let raw = obj("user", vec![("id", long(sender_uid)), ("access_hash", long(0)), ("first_name", string(""))]);
                if let Some(td) = self.ingest_user(&raw) {
                    emit(self.handle, Json::obj(vec![("@type", "updateUser".into()), ("user", td)]));
                }
            }
        }
        let peer = if is_chat {
            obj("peerChat", vec![("chat_id", long(u.get_i64("chat_id")))])
        } else {
            obj("peerUser", vec![("user_id", long(u.get_i64("user_id")))])
        };
        let from_id = if out {
            obj("peerUser", vec![("user_id", long(self.me_id))])
        } else {
            obj("peerUser", vec![("user_id", long(sender_uid))])
        };
        let mut fields: Vec<(&str, TlValue)> = vec![
            ("id", int(id)),
            ("peer_id", object(peer)),
            ("from_id", object(from_id)),
            ("date", int(date)),
            ("message", string(u.get_str("message"))),
            ("out", bool_val(out)),
        ];
        if let Some(ents) = u.get_vec("entities") { fields.push(("entities", vec(ents.to_vec()))); }
        if let Some(reply) = u.get_obj("reply_to") { fields.push(("reply_to", object(reply.clone()))); }
        let m = obj("message", fields);
        let jm = self.ingest_tl_message(&m, true);
        emit(self.handle, Json::obj(vec![("@type", "updateNewMessage".into()), ("message", jm)]));
    }

    pub fn process_tl_update(&mut self, u: &TlObject) {
        let name = schema().ctor_name(u.ctor).unwrap_or("");
        match name {
            "updates" | "updatesCombined" => {
                let d = u.get_i32("date");
                if d > self.updates_date {
                    self.updates_date = d;
                    self.updates_state_dirty = true;
                }
                let seq = u.get_i32("seq");
                if seq > self.updates_seq {
                    self.updates_seq = seq;
                    self.updates_state_dirty = true;
                }
                self.handle_common_result(u);
                let nested: Vec<TlObject> = u.get_vec("updates").map(|v| v.iter().filter_map(|x| match x { TlValue::Object(o) => Some(o.clone()), _ => None }).collect()).unwrap_or_default();
                for n in &nested { self.process_tl_update(n); }
                return;
            }
            "updateShort" => {
                let d = u.get_i32("date");
                if d > self.updates_date {
                    self.updates_date = d;
                    self.updates_state_dirty = true;
                }
                if let Some(inner) = u.get_obj("update") { self.process_tl_update(inner); }
                return;
            }
            "updateShortMessage" => { self.handle_short_message(u, false); return; }
            "updateShortChatMessage" => { self.handle_short_message(u, true); return; }
            "updatesTooLong" => {
                self.debug_log(&format!("收到 updatesTooLong（本地 pts={} date={}），开始 getDifference", self.updates_pts, self.updates_date));
                self.request_updates_sync();
                return;
            }
            _ => {}
        }
        if u.has("pts") {
            let pts = u.get_i32("pts");
            if name.contains("Channel") {
                if name != "updateChannelTooLong" {
                    if let Some(cid) = Self::channel_id_from_update(u) {
                        self.note_channel_pts_update(cid, pts, u.get_i32("pts_count"));
                    }
                }
            } else if name != "updateShortSentMessage" {
                self.note_global_pts_update(pts, u.get_i32("pts_count"), u.get_i32("date"));
            }
        }
        if let Some(m) = u.get_obj("message") {
            let d = m.get_i32("date");
            if d > self.updates_date {
                self.updates_date = d;
                self.updates_state_dirty = true;
            }
        }
        match name {
            "updateNewMessage" | "updateNewChannelMessage" | "updateEditMessage" | "updateEditChannelMessage" => {
                if let Some(m) = u.get_obj("message") {
                    self.ingest_tl_message(m, true);
                    let jm = self.message_json_cached(m);
                    let cid = jm.get("chat_id").and_then(|v| v.as_i64()).unwrap_or(0);
                    let typ = if name.starts_with("updateEdit") { "updateMessageContent" } else { "updateNewMessage" };
                    if typ == "updateMessageContent" {
                        emit(self.handle, Json::obj(vec![
                            ("@type", "updateMessageContent".into()),
                            ("chat_id", cid.into()),
                            ("message_id", jm.get("id").cloned().unwrap_or(Json::Null)),
                            ("new_content", jm.get("content").cloned().unwrap_or(Json::Null)),
                            // 机器人翻页或切换筛选时常用 editMessage 更新正文并换掉内联键盘；
                            // 把编辑后消息的最新 reply_markup 一并下发，否则旧按钮的 callback data 会失效并报 DATA_INVALID。
                            ("reply_markup", jm.get("reply_markup").cloned().unwrap_or(Json::Null)),
                        ]));
                    } else {
                        emit(self.handle, Json::obj(vec![
                            ("@type", "updateNewMessage".into()),
                            ("message", jm),
                        ]));
                    }
                }
            }
            "updateMessageReactions" => {
                if let (Some(peer), Some(reactions)) = (u.get_obj("peer_id"), u.get_obj("reactions")) {
                    let cid = peer_chat_id(peer);
                    let mid = u.get_i32("msg_id");
                    if cid != 0 && mid > 0 {
                        emit(self.handle, Json::obj(vec![
                            ("@type", "updateMessageReactions".into()),
                            ("chat_id", cid.into()),
                            ("message_id", mid.into()),
                            ("reactions", reactions_list(reactions)),
                        ]));
                    }
                }
            }
            "updateMessagePoll" => {
                self.ingest_poll_update(u);
            }
            "updateMessageID" => {
                let id = u.get_i32("id");
                let rid = u.get_i64("random_id");
                emit(self.handle, Json::obj(vec![
                    ("@type", "updateMessageSendSucceeded".into()),
                    ("message", Json::obj(vec![
                        ("@type", "message".into()),
                        ("id", id.into()),
                        ("chat_id", 0.into()),
                        ("content", Json::obj(vec![("@type", "messageText".into()), ("text", Json::obj(vec![("@type", "formattedText".into()), ("text", "".into()), ("entities", Json::Arr(vec![]))]))])),
                        ("date", now_secs().into()),
                    ])),
                    ("old_message_id", (rid as i32).into()),
                ]));
            }
            "updateDeleteMessages" | "updateDeleteChannelMessages" => {
                let ids: Vec<Json> = u.get_vec("messages").map(|v| v.iter().filter_map(|x| match x { TlValue::Int(i) => Some((*i).into()), _ => None }).collect()).unwrap_or_default();
                let cid = if name == "updateDeleteChannelMessages" { -1_000_000_000_000i64 - u.get_i64("channel_id") } else { 0 };
                emit(self.handle, Json::obj(vec![
                    ("@type", "updateDeleteMessages".into()),
                    ("chat_id", cid.into()),
                    ("message_ids", Json::Arr(ids)),
                    ("is_permanent", true.into()),
                    ("from_cache", false.into()),
                ]));
            }
            "updateReadHistoryInbox" | "updateReadHistoryOutbox" | "updateReadChannelInbox" | "updateReadChannelOutbox" => {
                let cid = if name.contains("Channel") { -1_000_000_000_000i64 - u.get_i64("channel_id") } else { u.get_obj("peer").map(peer_chat_id).unwrap_or(0) };
                let max_id = u.get_i32("max_id");
                let inbox = name.contains("Inbox");
                emit(self.handle, Json::obj(vec![
                    ("@type", if inbox { "updateChatReadInbox".into() } else { "updateChatReadOutbox".into() }),
                    ("chat_id", cid.into()),
                    (if inbox { "last_read_inbox_message_id" } else { "last_read_outbox_message_id" }, max_id.into()),
                    ("unread_count", 0.into()),
                ]));
            }
            "updateUser" => {
                if let Some(user) = u.get_obj("user") {
                    if let Some(td) = self.ingest_user(user) {
                        emit(self.handle, Json::obj(vec![("@type", "updateUser".into()), ("user", td)]));
                    }
                }
            }
            "updateUserStatus" => {
                let uid = u.get_i64("user_id");
                if let Some(status) = u.get_obj("status") {
                    let me_id = self.me_id;
                    if let Some(rec) = self.users.get_mut(&uid) {
                        rec.raw.set("status", TlValue::Object(status.clone()));
                        let td = user_to_td(&rec.raw, me_id);
                        emit(self.handle, Json::obj(vec![("@type", "updateUser".into()), ("user", td)]));
                    }
                }
            }
            "updateTranscribedAudio" => {
                let chat_id = u.get_obj("peer").map(peer_chat_id).unwrap_or(0);
                let msg_id = u.get_i32("msg_id");
                let pending = u.get_bool("pending");
                let text = u.get_str("text");
                let result = if pending {
                    Json::obj(vec![("@type", "speechRecognitionResultPending".into()), ("partial_text", text.into())])
                } else {
                    Json::obj(vec![("@type", "speechRecognitionResultText".into()), ("text", text.into())])
                };
                self.emit_speech_result(chat_id, msg_id, result);
            }
            "updateEncryption" => {
                if let Some(chat) = u.get_obj("chat") { self.handle_encryption_update(chat); }
            }
            "updatePhoneCall" => {
                if let Some(pc) = u.get_obj("phone_call").cloned() { self.handle_call_object(&pc); }
            }
            "updatePhoneCallSignalingData" => {
                let id = u.get_i64("phone_call_id");
                let data = u.get_bytes("data");
                self.handle_call_signaling(id, &data);
            }
            "updateNewEncryptedMessage" => {
                if let Some(msg) = u.get_obj("message") { self.handle_new_encrypted_message(msg); }
            }
            "updateChannelTooLong" => {
                let cid = u.get_i64("channel_id");
                if cid > 0 {
                    let old = self.channel_pts.get(&cid).copied().unwrap_or(0);
                    let mut start_pts = if old > 0 { old } else { u.get_i32("pts") };
                    if start_pts <= 0 { start_pts = 1; }
                    self.debug_log(&format!("收到 updateChannelTooLong channel={cid} pts={start_pts}"));
                    self.pending_channel_syncs.push((cid, start_pts));
                }
            }
            "updateNewChannel" => {}
            "updateChannel" => {
                if let Some(ch) = u.get_obj("channel") {
                    self.ingest_channel(ch, None);
                }
            }
            _ => {}
        }
    }

    fn process_updates_result(&mut self, res: &TlObject) {
        let name = schema().ctor_name(res.ctor).unwrap_or("");
        if name == "updates" || name == "updatesCombined" || name.starts_with("update") {
            self.process_tl_update(res);
        }
    }

    fn ingest_poll_update(&mut self, u: &TlObject) {
        let poll_id = u.get_i64("poll_id");
        if poll_id == 0 { return; }
        let explicit_poll = u.get_obj("poll").cloned();
        let new_results = u.get_obj("results").cloned();
        let mut target: Option<(i64, i32)> = None;
        for ((cid, mid), m) in self.message_cache.iter() {
            if let Some(media) = m.get_obj("media") {
                if ctor_is(media, "messageMediaPoll") {
                    if let Some(p) = media.get_obj("poll") {
                        if p.get_i64("id") == poll_id {
                            target = Some((*cid, *mid));
                            break;
                        }
                    }
                }
            }
        }
        let Some((chat_id, message_id)) = target else { return; };
        let cached_media = self.message_cache.get(&(chat_id, message_id))
            .and_then(|m| m.get_obj("media"));
        let cached_poll = cached_media.and_then(|media| media.get_obj("poll")).cloned();
        let cached_results = cached_media.and_then(|media| media.get_obj("results")).cloned();
        let Some(poll) = explicit_poll.clone().or(cached_poll) else { return; };
        let results = new_results.clone().or(cached_results);
        let new_content = poll_content_from_tl(&poll, results.as_ref());
        if let Some(m) = self.message_cache.get_mut(&(chat_id, message_id)) {
            if let Some((_, TlValue::Object(media))) = m.fields.iter_mut().find(|(k, _)| k == "media") {
                if ctor_is(media, "messageMediaPoll") {
                    if let Some(p) = explicit_poll {
                        media.set("poll", TlValue::Object(p));
                    }
                    if let Some(r) = new_results {
                        media.set("results", TlValue::Object(r));
                    }
                }
            }
        }
        emit(self.handle, Json::obj(vec![
            ("@type", "updateMessageContent".into()),
            ("chat_id", chat_id.into()),
            ("message_id", message_id.into()),
            ("new_content", new_content),
        ]));
    }

    fn ingest_user(&mut self, user: &TlObject) -> Option<Json> {
        let id = user.get_i64("id");
        if id == 0 { return None; }
        let is_min = user.get_bool("min");
        let old = self.users.get(&id).cloned();
        let incoming_access = user.get_i64("access_hash");
        let access = if incoming_access != 0 {
            incoming_access
        } else {
            old.as_ref().map(|r| r.access_hash).unwrap_or(0)
        };
        // min 用户缺少完整字段，不能用它覆盖已经拿到的完整用户与 access_hash；
        // 否则后续 inputPeerUser 会因 access_hash 变成 0 而失效，历史与头像都会拿不到。
        let raw = if is_min && old.is_some() { old.as_ref().unwrap().raw.clone() } else { user.clone() };
        let is_self = id == self.me_id || user.get_bool("self");
        if is_self && self.me_id == 0 {
            // 会话列表返回的 User 自带 self 标志：无需额外 users.getUsers 就能确认当前登录账号，
            // 避免「我的」页在账号信息请求超时后一直显示「未获取到账号信息」。
            self.me_id = id;
        }
        let td = user_to_td(&raw, self.me_id);
        if is_self && !is_min {
            self.pending_me = Some(raw.clone());
        }
        self.users.insert(id, UserRec { id, access_hash: access, raw });
        Some(td)
    }

    fn ingest_channel(&mut self, ch: &TlObject, pos: Option<(i32, bool)>) -> Option<ChatRec> {
        let cid = ch.get_i64("id");
        let chat_id = -1_000_000_000_000i64 - cid;
        let is_min = ch.get_bool("min");
        let old = self.chats.get(&chat_id).cloned();
        let is_channel = if is_min && old.is_some() {
            old.as_ref().unwrap().is_channel
        } else {
            ch.get_bool("broadcast")
        };
        let raw_title = ch.get_str("title");
        let title = if raw_title.is_empty() && old.is_some() {
            old.as_ref().unwrap().title.clone()
        } else {
            raw_title
        };
        let incoming_access = ch.get_i64("access_hash");
        let access = if incoming_access != 0 {
            incoming_access
        } else {
            old.as_ref().map(|c| c.access_hash).unwrap_or(0)
        };
        let raw = if is_min && old.is_some() { old.as_ref().unwrap().raw.clone() } else { ch.clone() };
        let is_member = if is_min && old.is_some() {
            old.as_ref().unwrap().is_member
        } else {
            !ch.get_bool("left") && !ch.get_bool("kicked")
        };
        let rec = ChatRec {
            id: chat_id,
            kind: 2,
            inner_id: cid,
            access_hash: access,
            title,
            raw,
            pinned: pos.map(|p| p.1).unwrap_or(old.as_ref().map(|c| c.pinned).unwrap_or(false)),
            unread: old.as_ref().map(|c| c.unread).unwrap_or(0),
            marked_unread: old.as_ref().map(|c| c.marked_unread).unwrap_or(false),
            archived: old.as_ref().map(|c| c.archived).unwrap_or(false),
            order: pos.map(|p| p.0 as i64).unwrap_or(old.as_ref().map(|c| c.order).unwrap_or(0)),
            last_message: old.as_ref().and_then(|c| c.last_message.clone()),
            last_date: old.as_ref().map(|c| c.last_date).unwrap_or(0),
            last_message_id: old.as_ref().map(|c| c.last_message_id).unwrap_or(0),
            is_channel,
            is_member,
            muted_until: old.as_ref().map(|c| c.muted_until).unwrap_or(0),
            notify_show_previews: old
                .as_ref()
                .map(|c| c.notify_show_previews)
                .unwrap_or(true),
        };
        self.chats.insert(chat_id, rec.clone());
        Some(rec)
    }

    fn ingest_basic_chat(&mut self, ch: &TlObject) -> Option<ChatRec> {
        let id = ch.get_i64("id");
        let chat_id = -id;
        let title = ch.get_str("title");
        let old = self.chats.get(&chat_id).cloned();
        let rec = ChatRec {
            id: chat_id,
            kind: 1,
            inner_id: id,
            access_hash: 0,
            title,
            raw: ch.clone(),
            pinned: old.as_ref().map(|c| c.pinned).unwrap_or(false),
            unread: old.as_ref().map(|c| c.unread).unwrap_or(0),
            marked_unread: old.as_ref().map(|c| c.marked_unread).unwrap_or(false),
            archived: old.as_ref().map(|c| c.archived).unwrap_or(false),
            order: old.as_ref().map(|c| c.order).unwrap_or(0),
            last_message: old.as_ref().and_then(|c| c.last_message.clone()),
            last_date: old.as_ref().map(|c| c.last_date).unwrap_or(0),
            last_message_id: old.as_ref().map(|c| c.last_message_id).unwrap_or(0),
            is_channel: false,
            is_member: !ch.get_bool("left") && !ch.get_bool("kicked"),
            muted_until: old.as_ref().map(|c| c.muted_until).unwrap_or(0),
            notify_show_previews: old
                .as_ref()
                .map(|c| c.notify_show_previews)
                .unwrap_or(true),
        };
        self.chats.insert(chat_id, rec.clone());
        Some(rec)
    }

    fn ingest_tl_message(&mut self, m: &TlObject, emit_chat_update: bool) -> Json {
        self.register_message_files(m);
        let jm = self.message_json_cached(m);
        let chat_id = jm.get("chat_id").and_then(|v| v.as_i64()).unwrap_or(0);
        let msg_id = m.get_i32("id");
        if chat_id != 0 && msg_id > 0 {
            if self.message_cache.len() > 8000 { self.message_cache.clear(); }
            self.message_cache.insert((chat_id, msg_id), m.clone());
        }
        let date = m.get_i32("date");
        if let Some(rec) = self.chats.get_mut(&chat_id) {
            if msg_id >= rec.last_message_id {
                rec.last_message_id = msg_id;
                rec.last_date = date;
                rec.last_message = Some(jm.clone());
                if emit_chat_update {
                    emit(self.handle, Json::obj(vec![
                        ("@type", "updateChatLastMessage".into()),
                        ("chat_id", chat_id.into()),
                        ("last_message", jm.clone()),
                        ("positions", Json::Arr(vec![chat_position(LIST_MAIN, rec.order, rec.pinned)])),
                    ]));
                }
            }
        }
        jm
    }

    fn chat_can_post(&self, rec: &ChatRec) -> bool {
        if rec.kind == 0 || rec.kind == 3 {
            return true;
        }
        if !rec.is_member {
            return false;
        }
        if rec.kind == 2 && rec.is_channel {
            if rec.raw.get_bool("creator") {
                return true;
            }
            return rec
                .raw
                .get_obj("admin_rights")
                .map(|r| r.get_bool("post_messages"))
                .unwrap_or(false);
        }
        true
    }

    fn chat_json(&self, rec: &ChatRec) -> Json {
        // 私聊的 ChatRec.raw 是 User，群组/频道是 Chat/Channel，头像都在 photo 字段。
        let photo = photo_profile_td(rec.raw.get_obj("photo"));
        let typ = match rec.kind {
            2 => Json::obj(vec![
                ("@type", "chatTypeSupergroup".into()),
                ("supergroup_id", rec.inner_id.into()),
                ("is_channel", rec.is_channel.into()),
            ]),
            1 => Json::obj(vec![
                ("@type", "chatTypeBasicGroup".into()),
                ("basic_group_id", rec.inner_id.into()),
            ]),
            3 => Json::obj(vec![
                ("@type", "chatTypeSecret".into()),
                ("secret_chat_id", rec.inner_id.into()),
                ("user_id", rec.raw.get_i64("id").into()),
            ]),
            _ => Json::obj(vec![
                ("@type", "chatTypePrivate".into()),
                ("user_id", rec.id.into()),
            ]),
        };
        let mut positions = vec![chat_position(LIST_MAIN, if rec.archived { 0 } else { rec.order }, rec.pinned)];
        if rec.archived {
            positions.push(chat_position(LIST_ARCHIVE, rec.order, rec.pinned));
        }
        let mute_for = if rec.muted_until > 0 { (rec.muted_until - now_secs()).max(0) } else { 0 };
        Json::obj(vec![
            ("@type", "chat".into()),
            ("id", rec.id.into()),
            ("title", rec.title.clone().into()),
            ("type", typ),
            ("photo", photo),
            ("positions", Json::Arr(positions)),
            ("last_message", rec.last_message.clone().unwrap_or(Json::Null)),
            ("unread_count", rec.unread.into()),
            ("unread_mention_count", 0.into()),
            ("unread_reaction_count", 0.into()),
            ("last_read_inbox_message_id", rec.last_message_id.into()),
            ("last_read_outbox_message_id", rec.last_message_id.into()),
            ("unread_emoji_reactions", Json::Arr(vec![])),
            ("notification_settings", Json::obj(vec![
                ("@type", "chatNotificationSettings".into()),
                ("use_default_mute_for", false.into()),
                ("mute_for", mute_for.into()),
                ("use_default_sound", false.into()),
                ("sound_id", 0.into()),
                ("use_default_show_preview", false.into()),
                ("show_preview", rec.notify_show_previews.into()),
                ("use_default_disable_pinned_message_notifications", true.into()),
                ("disable_pinned_message_notifications", false.into()),
                ("use_default_disable_mention_notifications", true.into()),
                ("disable_mention_notifications", false.into()),
            ])),
            ("is_marked_as_unread", rec.marked_unread.into()),
            ("is_pinned", rec.pinned.into()),
            ("is_member", rec.is_member.into()),
            ("can_post", self.chat_can_post(rec).into()),
            ("has_scheduled_messages", false.into()),
            ("can_be_deleted_only_for_self", true.into()),
            ("can_be_deleted_for_all_users", Json::from(rec.kind != 0)),
            ("can_be_reported", true.into()),
            ("default_disable_notification", false.into()),
            ("message_sender_id", Json::Null),
            ("block_list", Json::Null),
            ("has_protected_content", false.into()),
            ("is_translatable", true.into()),
            ("view_as_topics", false.into()),
            ("has_aggressive_anti_spam_enabled", false.into()),
            ("has_hidden_members", false.into()),
            ("available_reactions", Json::Null),
            ("background_custom_emoji_id", "0".into()),
            ("profile_accent_color_id", (-1i64).into()),
            ("profile_background_custom_emoji_id", "0".into()),
            ("accent_color_id", (-1i64).into()),
        ])
    }

    fn send_chat_update(&self, rec: &ChatRec) {
        emit(self.handle, Json::obj(vec![
            ("@type", "updateNewChat".into()),
            ("chat", self.chat_json(rec)),
        ]));
    }

    fn peer_for_chat(&self, chat_id: i64) -> Option<TlObject> {
        if chat_id > 0 {
            // 当前登录账号自身的会话（Saved Messages）使用 inputPeerSelf，不依赖 access_hash。
            if chat_id == self.me_id {
                return Some(input_peer_self());
            }
            let rec = self.users.get(&chat_id)?;
            return Some(input_peer_user(rec.id, rec.access_hash));
        }
        let rec = self.chats.get(&chat_id)?;
        if rec.kind == 3 {
            return None;
        }
        if rec.kind == 2 {
            Some(input_peer_channel(rec.inner_id, rec.access_hash))
        } else {
            Some(input_peer_chat(rec.inner_id))
        }
    }

    fn tl_input_peer(&self, chat_id: i64) -> Option<TlObject> {
        self.peer_for_chat(chat_id)
    }

    fn handle_common_result(&mut self, res: &TlObject) {
        if let Some(users) = res.get_vec("users") {
            for v in users {
                if let TlValue::Object(u) = v {
                    if let Some(td) = self.ingest_user(u) {
                        emit(self.handle, Json::obj(vec![("@type", "updateUser".into()), ("user", td)]));
                    }
                }
            }
        }
        if let Some(chats) = res.get_vec("chats") {
            for v in chats {
                if let TlValue::Object(c) = v {
                    let cname = schema().ctor_name(c.ctor).unwrap_or("");
                    let rec = match cname {
                        "channel" | "channelForbidden" => self.ingest_channel(c, None),
                        "chat" | "chatForbidden" => self.ingest_basic_chat(c),
                        _ => None,
                    };
                    if let Some(r) = rec {
                        self.send_chat_update(&r);
                    }
                }
            }
        }
    }
}

fn chat_position(list: i32, order: i64, pinned: bool) -> Json {
    Json::obj(vec![
        ("@type", "chatPosition".into()),
        ("list", Json::obj(vec![("@type", if list == LIST_ARCHIVE { "chatListArchive" } else { "chatListMain" }.into())])),
        ("order", order.max(0).into()),
        ("is_pinned", pinned.into()),
        ("source", Json::Null),
    ])
}

impl NativeAccount {
    pub fn run_worker_with_stop(mut self, rx: Receiver<String>, stop: std::sync::Arc<std::sync::atomic::AtomicBool>) {
        self.start();
        while !stop.load(std::sync::atomic::Ordering::Relaxed) {
            // 单步异常不让账号工作线程整个退出：panic 由全局钩子写入 logs/panic.log 后继续处理后续请求。
            let keep = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| self.worker_tick(&rx)));
            match keep {
                Ok(true) => {}
                Ok(false) => break,
                Err(_) => {
                    std::thread::sleep(Duration::from_millis(20));
                }
            }
        }
    }

    fn worker_tick(&mut self, rx: &Receiver<String>) -> bool {
        // 先处理排队的调用，避免每次请求都额外等一个轮询间隔。
        match rx.try_recv() {
            Ok(line) => {
                let resp = self.handle_line(&line);
                self.emit_response(resp);
                self.flush_file_index();
                return true;
            }
            Err(TryRecvError::Disconnected) => return false,
            Err(TryRecvError::Empty) => {}
        }
        self.poll_updates();
        self.flush_file_index();
        self.save_updates_state_if_dirty();
        self.step_stream_downloads();
        match rx.recv_timeout(Duration::from_millis(8)) {
            Ok(line) => {
                let resp = self.handle_line(&line);
                self.emit_response(resp);
                self.flush_file_index();
                self.save_updates_state_if_dirty();
            }
            Err(RecvTimeoutError::Timeout) => {}
            Err(RecvTimeoutError::Disconnected) => return false,
        }
        true
    }

    fn emit_response(&self, v: Json) {
        emit(self.handle, v);
    }

    fn handle_line(&mut self, line: &str) -> Json {
        let req = match parse_json(line) {
            Ok(j) => j,
            Err(e) => return err_json(None, 400, &format!("请求格式错误：{e}")),
        };
        let extra = req.get("@extra").cloned();
        let typ = req.text_of("@type");
        let result = self.dispatch(&typ, &req);
        let mut out = match result {
            Ok(v) => v,
            Err(e) => err_json(extra.clone(), e.code, &e.message),
        };
        if let Some(ex) = extra {
            out.set("@extra", ex);
        }
        out
    }

    fn dispatch(&mut self, typ: &str, req: &Json) -> Result<Json, RpcError> {
        match typ {
            "setAuthenticationPhoneNumber" => self.auth_send_code(req),
            "setAuthenticationEmailAddress" => self.set_auth_email(req),
            "checkAuthenticationEmailCode" => self.check_auth_email_code(req),
            "checkAuthenticationCode" => self.auth_check_code(req),
            "checkAuthenticationPassword" => self.auth_check_password(req),
            "resendAuthenticationCode" => self.auth_resend_code(req),
            "getMe" => self.get_me(),
            "loadChats" => self.load_chats(req),
            "getChat" => self.get_chat(req),
            "createPrivateChat" => self.create_private_chat(req),
            "getUser" => self.get_user(req),
            "getUserFullInfo" => self.get_user_full_info(req),
            "getBasicGroup" => self.get_basic_group(req),
            "getSupergroup" => self.get_supergroup(req),
            "getBasicGroupFullInfo" => self.get_basic_group_full_info(req),
            "getSupergroupFullInfo" => self.get_supergroup_full_info(req),
            "getSupergroupMembers" => self.get_supergroup_members_impl(req),
            "importContacts" => self.import_contacts(req),
            "removeContacts" => self.remove_contacts(req),
            "addChatToList" => self.add_chat_to_list(req),
            "createNewSupergroupChat" => self.create_new_supergroup(req),
            "createNewSecretChat" => self.create_new_secret_chat(req),
            "getUserPrivacySettingRules" => self.get_privacy_rules(req),
            "setUserPrivacySettingRules" => self.set_privacy_rules(req),
            "searchMessages" => self.search_messages(req),
            "registerDevice" => self.register_device(req),
            "unregisterDevice" => self.unregister_device(req),
            "setDefaultMessageAutoDeleteTime" => self.set_default_auto_delete(req),
            "setProfilePhoto" => self.set_profile_photo(req),
            "addFileToDownloads" => Ok(empty_ok()),
            "recognizeSpeech" => self.recognize_speech(req),
            "getContacts" => self.get_contacts(),
            "getChatHistory" => self.get_chat_history(req),
            "sendMessage" => self.send_message(req),
            "sendPoll" => self.send_poll(req),
            "sendVote" => self.send_vote(req),
            "sendAlbum" => self.send_album(req),
            "searchStickers" => self.search_stickers(req),
            "sendSticker" => self.send_sticker(req),
            "getScheduledMessages" => self.get_scheduled_messages(req),
            "deleteScheduledMessage" => self.delete_scheduled_message(req),
            "scheduleMessage" => self.schedule_message(req),
            "getPollResults" => self.get_poll_results(req),
            "stopPoll" => self.stop_poll(req),
            "startCall" => self.start_call(req),
            "acceptCall" => self.accept_call(req),
            "confirmCall" => self.confirm_call(req),
            "discardCall" => self.discard_call(req),
            "sendCallSignaling" => self.send_call_signaling(req),
            "sendCallRawSignaling" => self.send_call_raw_signaling(req),
            "getCallState" => self.get_call_state(req),
            "callEngineStatus" => self.call_engine_status(),
            "callEngineGetDhConfig" => self.call_engine_dh_config(),
            "callEngineCreateCall" => self.call_engine_create_call(req),
            "callEngineInitExchange" => self.call_engine_init_exchange(req),
            "callEngineExchangeKeys" => self.call_engine_exchange_keys(req),
            "callEngineConnect" => self.call_engine_connect(req),
            "callEngineSetAudio" => self.call_engine_set_audio(req),
            "callEngineSendSignaling" => self.call_engine_send_signaling(req),
            "callEngineMute" => self.call_engine_mute(req, true),
            "callEngineUnmute" => self.call_engine_mute(req, false),
            "callEngineStop" => self.call_engine_stop(req),
            "searchGifs" => self.search_gifs(req),
            "sendGif" => self.send_gif(req),
            "getBlockedUsers" => self.get_blocked_users(req),
            "blockUser" => self.block_user(req, true),
            "unblockUser" => self.block_user(req, false),
            "getPasswordState" => self.get_password_state(),
            "updatePassword" => self.update_password(req),
            "getChatManagement" => self.get_chat_management(req),
            "setChatMemberRole" => self.set_chat_member_role(req),
            "removeChatMember" => self.remove_chat_member(req),
            "listChatInviteLinks" => self.list_chat_invite_links(req),
            "revokeChatInviteLink" => self.revoke_chat_invite_link(req),
            "setChatSlowMode" => self.set_chat_slow_mode(req),
            "toggleChatSignatures" => self.toggle_chat_signatures(req),
            "setChatHistoryTtl" => self.set_chat_history_ttl(req),
            "setChatPhoto" => self.set_chat_photo(req),
            "saveDraft" => self.save_draft(req),
            "sendReaction" => self.send_reaction(req),
            "downloadFile" => self.download_file(req),
            "viewMessages" => self.view_messages(req),
            "getCallbackQueryAnswer" => self.get_callback_answer(req),
            "getActiveSessions" => self.get_active_sessions(),
            "confirmQrCodeAuthentication" => self.confirm_qr_code(req),
            "registerUser" => self.register_user(req),
            "getProxies" => self.get_proxies(),
            "addProxy" => self.add_proxy(req),
            "enableProxy" => self.enable_proxy(req),
            "disableProxy" => self.disable_proxy(),
            "testProxy" => self.test_proxy(req),
            "setInactiveSessionTtl" => self.set_inactive_session_ttl(req),
            "terminateSession" => self.terminate_session(req),
            "terminateAllOtherSessions" => self.terminate_all_other_sessions(),
            "logOut" => self.log_out(),
            "setName" => self.set_name(req),
            "setBio" => self.set_bio(req),
            "editMessageText" => self.edit_message_text(req),
            "deleteMessages" => self.delete_messages(req),
            "pinChatMessage" => self.pin_message(req, true),
            "unpinChatMessage" => self.pin_message(req, false),
            "getDefaultMessageAutoDeleteTime" => self.get_default_auto_delete(),
            "toggleChatIsMarkedAsUnread" => self.toggle_unread(req),
            "toggleChatIsPinned" => self.toggle_pin_chat(req),
            "leaveChat" => self.leave_chat(req),
            "joinChat" => self.join_chat_impl(req),
            "checkChatInviteLink" => self.check_invite_impl(req),
            "joinChatByInviteLink" => self.join_invite_impl(req),
            "createChatInviteLink" => self.create_invite_impl(req),
            "addChatMember" => self.add_chat_member_impl(req),
            "deleteChatHistory" => self.delete_chat_history(req),
            "forwardMessages" => self.forward_messages_impl(req),
            "searchChatMessages" => self.search_messages(req),
            "searchPublicChat" => self.search_public_chat_impl(req),
            "requestQrCodeAuthentication" => self.request_qr(req),
            "setChatTitle" => self.set_chat_title_impl(req),
            "setChatDescription" => self.set_chat_description_impl(req),
            "setChatNotificationSettings" => self.set_chat_mute_impl(req),
            "getStorageStatistics" => Ok(self.storage_stats()),
            "optimizeStorage" => self.optimize_storage(req),
            "searchCallMessages" => self.search_call_messages(req),
            "searchPublicMessagesByTag" => self.search_public_tag(req),
            "getInactiveSessionTtl" => self.get_active_sessions(),
            "getMyProfile" => self.get_my_profile(),
            "updateBirthday" => self.update_birthday(req),
            "updateProfileColor" => self.update_profile_color(req),
            "updateUsername" => self.update_username(req),
            "sendChangePhoneCode" => self.send_change_phone_code(req),
            "changePhone" => self.change_phone(req),
            "sendLoginEmailCode" => self.send_login_email_code(req),
            "verifyLoginEmailCode" => self.verify_login_email_code(req),
            "getPasskeys" => self.get_passkeys(),
            "addPasskey" => self.add_passkey(),
            "deletePasskey" => self.delete_passkey(req),
            "getAllStories" => self.get_all_stories(),
            "getPeerStories" => self.get_peer_stories(req),
            "getForumTopics" => self.get_forum_topics(req),
            "createForumTopic" => self.create_forum_topic(req),
            "toggleForumTopicPinned" => self.toggle_forum_topic_pinned(req),
            "setForumTopicClosed" => self.set_forum_topic_closed(req),
            "getPinnedStories" => self.get_pinned_stories(req),
            "getStoriesArchive" => self.get_stories_archive(req),
            "sendStory" => self.send_story(req),
            "deleteStory" => self.delete_story(req),
            "toggleStoryPinned" => self.toggle_story_pinned(req),
            "readStories" => self.read_stories(req),
            "getStoryViewsList" => self.get_story_views_list(req),
            "reactStory" => self.react_story(req),
            "hideStoryPeer" => self.hide_story_peer(req),
            "replyStory" => self.reply_story(req),
            "exportStoryLink" => self.export_story_link(req),
            _ => Err(RpcError::new(404, &format!("当前自研协议层尚未实现方法：{typ}"))),
        }
    }

    fn auth_send_code(&mut self, req: &Json) -> Result<Json, RpcError> {
        let phone = req.text_of("phone_number");
        self.phone = phone.clone();
        self.ensure_fresh_client()?;
        let settings = obj("codeSettings", vec![]);
        let call = obj("auth.sendCode", vec![
            ("phone_number", string(phone)),
            ("api_id", int(self.api_id)),
            ("api_hash", string(self.api_hash.clone())),
            ("settings", object(settings)),
        ]);
        let res = self.call_auth_with_migrate(&call)?;
        let name = schema().ctor_name(res.ctor).unwrap_or("");
        match name {
            "auth.sentCode" => {
                let typ = res.get_obj("type");
                let mut info = Json::obj(vec![("@type", "authenticationCodeInfo".into()), ("phone_number", res.get_str("phone_number").into())]);
                if let Some(t) = typ {
                    match schema().ctor_name(t.ctor).unwrap_or("") {
                        "auth.sentCodeTypeApp" => {
                            info.set("type", Json::obj(vec![("@type", "authenticationCodeTypeTelegramMessage".into()), ("length", t.get_i32("length").into())]));
                        }
                        "auth.sentCodeTypeCall" => {
                            let length = t.get_i32("length");
                            info.set("type", Json::obj(vec![("@type", "authenticationCodeTypeCall".into()), ("length", length.into())]));
                        }
                        "auth.sentCodeTypeFlashCall" => {
                            let pat = t.get_str("pattern");
                            info.set("type", Json::obj(vec![("@type", "authenticationCodeTypeFlashCall".into()), ("pattern", pat.into())]));
                        }
                        "auth.sentCodeTypeSms" | "auth.sentCodeTypeFragmentSms" => {
                            let length = t.get_i32("length");
                            info.set("type", Json::obj(vec![("@type", "authenticationCodeTypeSms".into()), ("length", length.into())]));
                        }
                        "auth.sentCodeTypeSetUpEmailRequired" => {
                            self.emit_auth("authorizationStateWaitEmailAddress");
                            return Ok(Json::obj(vec![("@type", "authenticationCodeInfo".into()), ("phone_number", res.get_str("phone_number").into()), ("type", Json::obj(vec![("@type", "authenticationCodeTypeSms".into()), ("length", 5.into())])), ("next_type", Json::Null), ("timeout", 60.into())]));
                        }
                        "auth.sentCodeTypeEmailCode" => {
                            let pat = t.get_str("email_pattern");
                            info.set("type", Json::obj(vec![("@type", "authenticationCodeTypeEmail".into()), ("pattern", Json::obj(vec![("@type", "emailAddressAuthenticationCodeInfo".into()), ("email_address_pattern", pat.into()), ("length", t.get_i32("length").into())]))]));
                        }
                        _ => {}
                    }
                }
                // sentCode 的 phone_code_hash 是 TL 顶层字段
                self.phone_code_hash = res.get_str("phone_code_hash");
                self.code_info = Some(info.clone());
                self.emit_auth_state("authorizationStateWaitCode", vec![("code_info", info.clone())]);
                Ok(info)
            }
            "auth.sentCodeSuccess" => {
                if let Some(auth) = res.get_obj("authorization") {
                    self.finish_auth(auth)?;
                }
                Ok(empty_ok())
            }
            _ => Err(RpcError::new(-1, "未知的 sendCode 响应")),
        }
    }

    fn auth_check_code(&mut self, req: &Json) -> Result<Json, RpcError> {
        let code = req.text_of("code");
        let phone = req.text_of("phone_number");
        let phone = if phone.is_empty() { self.phone.clone() } else { phone };
        self.ensure_fresh_client()?;
        let call = obj("auth.signIn", vec![
            ("phone_number", string(phone)),
            ("phone_code_hash", string(self.phone_code_hash.clone())),
            ("phone_code", string(code)),
        ]);
        let res = match self.call_auth_with_migrate(&call) {
            Ok(r) => r,
            Err(e) => {
                if e.code == 401 && (e.message.contains("SESSION_PASSWORD_NEEDED") || e.message.contains("SESSION_PASSWORD")) {
                    self.enter_password_state()?;
                    return Ok(empty_ok());
                }
                return Err(e);
            }
        };
        match schema().ctor_name(res.ctor).unwrap_or("") {
            "auth.authorization" => {
                if let Some(auth) = res.get_obj("authorization") {
                    self.finish_auth(auth)?;
                }
                Ok(empty_ok())
            }
            "auth.authorizationSignUpRequired" => {
                self.emit_auth("authorizationStateWaitRegistration");
                Ok(empty_ok())
            }
            _ => Err(RpcError::new(-1, "未知的 signIn 响应")),
        }
    }

    fn finish_auth(&mut self, auth: &TlObject) -> Result<(), RpcError> {
        if let Some(user) = auth.get_obj("user") {
            self.me_id = user.get_i64("id");
            self.pending_me = Some(user.clone());
        }
        self.save_session();
        self.load_secret_chats();
        self.load_secret_files();
        self.emit_conn("connectionStateReady");
        self.emit_auth("authorizationStateReady");
        Ok(())
    }

    fn auth_resend_code(&mut self, req: &Json) -> Result<Json, RpcError> {
        let phone = req.text_of("phone_number");
        let phone = if phone.is_empty() { self.phone.clone() } else { phone };
        self.ensure_fresh_client()?;
        let call = obj("auth.resendCode", vec![
            ("phone_number", string(phone)),
            ("phone_code_hash", string(self.phone_code_hash.clone())),
        ]);
        let _ = self.call_auth_with_migrate(&call)?;
        Ok(empty_ok())
    }

    fn register_user(&mut self, req: &Json) -> Result<Json, RpcError> {
        let first = req.text_of("first_name").trim().to_string();
        let last = req.text_of("last_name").trim().to_string();
        if first.is_empty() {
            return Err(RpcError::new(400, "请输入名字"));
        }
        let phone = self.phone.clone();
        if phone.is_empty() || self.phone_code_hash.is_empty() {
            return Err(RpcError::new(400, "缺少手机号或验证码会话，请重新获取验证码"));
        }
        self.ensure_fresh_client()?;
        let call = obj("auth.signUp", vec![
            ("phone_number", string(phone)),
            ("phone_code_hash", string(self.phone_code_hash.clone())),
            ("first_name", string(first)),
            ("last_name", string(last)),
        ]);
        let res = self.call_auth_with_migrate(&call)?;
        match schema().ctor_name(res.ctor).unwrap_or("") {
            "auth.authorization" => {
                self.finish_auth(&res)?;
                Ok(empty_ok())
            }
            "auth.authorizationSignUpRequired" => Err(RpcError::new(400, "该手机号仍需注册确认")),
            other => Err(RpcError::new(400, format!("注册返回异常：{other}"))),
        }
    }

    fn confirm_qr_code(&mut self, req: &Json) -> Result<Json, RpcError> {
        let link = req.text_of("link");
        let token = Self::qr_token_from_link(&link)
            .ok_or_else(|| RpcError::new(400, "无法从链接中解析登录令牌"))?;
        if token.is_empty() {
            return Err(RpcError::new(400, "登录令牌为空"));
        }
        let call = obj("auth.acceptLoginToken", vec![("token", bytes(token))]);
        // 必须使用当前已登录账号的会话（含断线后按保存的 auth key 重连），
        // 不能走 ensure_fresh_client 新建未授权连接，否则会返回 AUTH_KEY_UNREGISTERED。
        let res = self.call(call).map_err(|e| {
            if Self::is_auth_invalid_error(&e) {
                RpcError::new(401, "当前账号登录已失效，请重新登录后再扫码")
            } else {
                e
            }
        })?;
        match schema().ctor_name(res.ctor).unwrap_or("") {
            // auth.acceptLoginToken 的返回类型是 Authorization，服务端实际返回
            // authorization#ad01d61d；电脑端此时已经收到登录态，这里必须按成功处理。
            "authorization" | "auth.authorization" => Ok(empty_ok()),
            "auth.authorizationSignUpRequired" => Err(RpcError::new(400, "该登录令牌尚未注册 Telegram 账号")),
            other => Err(RpcError::new(400, format!("确认登录令牌返回异常：{other}"))),
        }
    }

    fn qr_token_from_link(link: &str) -> Option<Vec<u8>> {
        let (_, query) = link.split_once('?')?;
        let query = query.split('#').next().unwrap_or(query);
        for kv in query.split('&') {
            if let Some(raw) = kv.strip_prefix("token=") {
                let mut out = Vec::with_capacity(raw.len());
                let bytes = raw.as_bytes();
                let mut i = 0;
                while i < bytes.len() {
                    if bytes[i] == b'%' && i + 2 < bytes.len() {
                        let hex = std::str::from_utf8(&bytes[i + 1..i + 3]).ok()?;
                        if let Ok(v) = u8::from_str_radix(hex, 16) {
                            out.push(v);
                            i += 3;
                            continue;
                        }
                    }
                    out.push(bytes[i]);
                    i += 1;
                }
                let decoded = base64_decode(&String::from_utf8_lossy(&out));
                if !decoded.is_empty() { return Some(decoded); }
            }
        }
        None
    }

    fn request_qr(&mut self, _req: &Json) -> Result<Json, RpcError> {
        self.ensure_fresh_client()?;
        let call = obj("auth.exportLoginToken", vec![
            ("api_id", int(self.api_id)),
            ("api_hash", string(self.api_hash.clone())),
            ("except_ids", vec(vec![])),
        ]);
        let res = self.client.as_mut().unwrap().call(&call)?;
        match schema().ctor_name(res.ctor).unwrap_or("") {
            "auth.loginToken" => {
                let token = base64_encode(&res.get_bytes("token"));
                self.qr = Some(QrState { token: res.get_bytes("token"), expires: res.get_i32("expires") });
                let url = format!("tg://login?token={token}");
                self.emit_auth_state("authorizationStateWaitOtherDeviceConfirmation", vec![("link", url.clone().into())]);
                Ok(Json::obj(vec![("@type", "loginUrlInfoOpen".into()), ("url", url.into()), ("is_qr_code", true.into())]))
            }
            _ => Ok(empty_ok()),
        }
    }
}

pub fn err_json(extra: Option<Json>, code: i32, message: &str) -> Json {
    let mut v = Json::obj(vec![
        ("@type", "error".into()),
        ("code", code.into()),
        ("message", message.into()),
    ]);
    if let Some(e) = extra {
        v.set("@extra", e);
    }
    v
}

fn migrate_target_dc(message: &str) -> Option<i32> {
    for prefix in ["PHONE_MIGRATE_", "NETWORK_MIGRATE_", "USER_MIGRATE_"] {
        if let Some(rest) = message.strip_prefix(prefix) {
            if let Ok(dc) = rest.trim().parse::<i32>() {
                if dc > 0 { return Some(dc); }
            }
        }
    }
    None
}

fn j_i64(v: &Json, key: &str) -> i64 {
    v.get(key).and_then(|x| x.as_i64()).unwrap_or(0)
}
fn j_i32(v: &Json, key: &str) -> i32 {
    j_i64(v, key) as i32
}
fn j_arr<'a>(v: &'a Json, key: &str) -> &'a [Json] {
    v.get(key).and_then(|x| x.as_arr()).unwrap_or(&[])
}

impl NativeAccount {
    fn is_reconnectable_error(e: &RpcError) -> bool {
        if e.code != -1 { return false; }
        let m = e.message.as_str();
        m.contains("发送失败")
            || m.contains("读取失败")
            || m.contains("连接已关闭")
            || m.contains("等待响应超时")
            || m.contains("Broken pipe")
            || m.contains("轮询失败")
            || m.contains("解密失败")
            || m.contains("连接重置")
            || m.contains("connection reset")
    }

    /// 移动网络切换或服务端回收空闲连接后，用已保存的 auth key 建立新会话。
    fn reconnect_client(&mut self) -> Result<(), RpcError> {
        let saved = self
            .current_saved()
            .or_else(|| SavedAuth::load(&self.auth_path()))
            .ok_or_else(|| RpcError::new(401, "尚未连接 Telegram，请先登录或稍后重试"))?;
        self.client = None;
        self.media_clients.clear();
        self.emit_conn("connectionStateConnecting");
        let client = MtClient::reconnect(
            saved.dc_id,
            self.api_id,
            self.identity.clone(),
            &saved,
            self.proxy.as_ref(),
            Duration::from_secs(5),
        )
        .map_err(|e| RpcError::new(-1, format!("重新连接 Telegram 失败：{e}")))?;
        self.client = Some(client);
        self.load_secret_chats();
        self.load_secret_files();
        self.emit_conn("connectionStateReady");
        if self.auth_state != "authorizationStateReady" {
            self.emit_auth("authorizationStateReady");
        }
        self.request_updates_sync();
        Ok(())
    }

    fn call(&mut self, request: TlObject) -> Result<TlObject, RpcError> {
        // 冷启动可能先展示本地缓存，随后后台第一次同步时连接尚未建立或上次启动连接失败，
        // 有保存的 auth key 就现场重连一次，让后台同步自动恢复而不用重启客户端。
        if self.client.is_none() {
            self.reconnect_client()?;
        }
        let mut last_err: Option<RpcError> = None;
        // 最多一次重连重试：两次超时 + 重连耗时仍要落在 Dart 侧调用超时之内，
        // 避免 Dart 已放弃等待而 Rust 还在重试、把单线程 worker 堵住后续请求。
        for attempt in 0..2 {
            let res = {
                let c = match self.client.as_mut() {
                    Some(c) => c,
                    None => return Err(RpcError::new(401, "尚未连接 Telegram，请先登录或稍后重试")),
                };
                c.call(&request)
            };
            match res {
                Ok(r) => {
                    self.handle_common_result(&r);
                    return Ok(r);
                }
                Err(e) if attempt == 0 && Self::is_reconnectable_error(&e) => {
                    last_err = Some(e);
                    self.reconnect_client()?;
                }
                Err(e) => {
                    if Self::is_auth_invalid_error(&e) {
                        self.handle_session_expired(&e);
                    }
                    return Err(e);
                }
            }
        }
        Err(last_err.unwrap_or_else(|| RpcError::new(-1, "请求重试次数过多")))
    }

    fn get_me(&mut self) -> Result<Json, RpcError> {
        if let Some(u) = self.pending_me.clone() {
            if self.me_id == 0 { self.me_id = u.get_i64("id"); }
            let td = user_to_td(&u, self.me_id);
            self.users.insert(self.me_id, UserRec { id: self.me_id, access_hash: u.get_i64("access_hash"), raw: u });
            return Ok(td);
        }
        let req = obj("users.getUsers", vec![("id", vec(vec![object(input_user_self())]))]);
        let res = {
            let c = self.client.as_mut().ok_or_else(|| RpcError::new(401, "尚未连接 Telegram"))?;
            c.call_typed_timeout(&req, "Vector<User>", Duration::from_secs(12))?
        };
        if let TlValue::Vector(items) = res {
            if let Some(TlValue::Object(u)) = items.first() {
                self.me_id = u.get_i64("id");
                let td = user_to_td(u, self.me_id);
                self.users.insert(self.me_id, UserRec { id: self.me_id, access_hash: u.get_i64("access_hash"), raw: u.clone() });
                self.pending_me = Some(u.clone());
                return Ok(td);
            }
        }
        Err(RpcError::new(404, "未找到当前用户"))
    }

    pub fn load_chats(&mut self, req: &Json) -> Result<Json, RpcError> {
        let limit = req.get("limit").and_then(|v| v.as_i64()).unwrap_or(100).clamp(1, 200) as i32;
        let call = obj("messages.getDialogs", vec![
            ("offset_date", int(0)),
            ("offset_id", int(0)),
            ("offset_peer", object(input_peer_empty())),
            ("limit", int(limit)),
            ("hash", long(0)),
        ]);
        let res = match self.call(call) {
            Ok(r) => r,
            Err(e) if Self::is_auth_invalid_error(&e) => {
                self.handle_session_expired(&e);
                return Err(e);
            }
            Err(e) => return Err(e),
        };
        if ctor_is(&res, "messages.dialogsNotModified") {
            return Ok(empty_ok());
        }
        // 先收集用户与聊天对象
        let mut user_tl: HashMap<i64, TlObject> = HashMap::new();
        for v in res.get_vec("users").unwrap_or(&[]) {
            if let TlValue::Object(u) = v {
                user_tl.insert(u.get_i64("id"), u.clone());
            }
        }
        let mut chat_tl: HashMap<i64, TlObject> = HashMap::new();
        for v in res.get_vec("chats").unwrap_or(&[]) {
            if let TlValue::Object(c) = v {
                let cname = schema().ctor_name(c.ctor).unwrap_or("");
                let kind = match cname { "channel" | "channelForbidden" => 2, "chat" | "chatForbidden" => 1, _ => continue };
                let cid = c.get_i64("id");
                chat_tl.insert(if kind == 2 { -1_000_000_000_000i64 - cid } else { -cid }, c.clone());
            }
        }
        let mut msg_tl: HashMap<i32, TlObject> = HashMap::new();
        for v in res.get_vec("messages").unwrap_or(&[]) {
            if let TlValue::Object(m) = v {
                msg_tl.insert(m.get_i32("id"), m.clone());
            }
        }
        let mut changed: Vec<ChatRec> = Vec::new();
        for dv in res.get_vec("dialogs").unwrap_or(&[]) {
            let TlValue::Object(d) = dv else { continue };
            let Some(peer) = d.get_obj("peer") else { continue };
            let chat_id = peer_chat_id(peer);
            let notify = d.get_obj("notify_settings");
            let notify_muted_until = notify.map(|n| {
                if n.has("mute_until") { n.get_i32("mute_until") } else { 0 }
            });
            let notify_show_previews = notify.and_then(|n| {
                if n.has("show_previews") { Some(n.get_bool("show_previews")) } else { None }
            });
            let folder = d.get_i32("folder_id");
            let archived = if d.has("folder_id") { folder > 0 } else { false };
            let pinned = d.get_bool("pinned");
            let unread = d.get_i32("unread_count");
            let marked = d.get_bool("unread_mark");
            let top_id = d.get_i32("top_message");
            let m = msg_tl.get(&top_id);
            let last_date = m.map(|x| x.get_i32("date")).unwrap_or(0);
            let last_json = m.map(|x| message_to_td(x, self.me_id));
            if chat_id > 0 {
                if let Some(u) = user_tl.get(&chat_id) {
                    self.ingest_user(u);
                    if let Some(td) = self.users.get(&chat_id).map(|r| user_to_td(&r.raw, self.me_id)) {
                        emit(self.handle, Json::obj(vec![("@type", "updateUser".into()), ("user", td)]));
                    }
                    let old = self.chats.get(&chat_id).cloned();
                    let rec = ChatRec {
                        id: chat_id,
                        kind: 0,
                        inner_id: chat_id,
                        access_hash: self.users.get(&chat_id).map(|u| u.access_hash).unwrap_or(0),
                        title: format!("{} {}", u.get_str("first_name"), u.get_str("last_name")).trim().to_string(),
                        raw: u.clone(),
                        pinned,
                        unread,
                        marked_unread: marked,
                        archived,
                        order: last_date as i64,
                        last_message: last_json,
                        last_date,
                        last_message_id: top_id,
                        is_channel: false,
                        is_member: true,
                        muted_until: notify_muted_until
                            .unwrap_or_else(|| old.as_ref().map(|c| c.muted_until).unwrap_or(0)),
                        notify_show_previews: notify_show_previews
                            .or_else(|| old.as_ref().map(|c| c.notify_show_previews))
                            .unwrap_or(true),
                    };
                    self.chats.insert(chat_id, rec.clone());
                    changed.push(rec);
                }
            } else if let Some(c) = chat_tl.get(&chat_id).cloned() {
                let cname = schema().ctor_name(c.ctor).unwrap_or("");
                let mut rec = if cname == "channel" || cname == "channelForbidden" {
                    self.ingest_channel(&c, Some((last_date, pinned)))
                } else {
                    self.ingest_basic_chat(&c)
                };
                if let Some(r) = rec.as_mut() {
                    r.pinned = pinned;
                    r.unread = unread;
                    r.marked_unread = marked;
                    r.archived = archived;
                    r.order = last_date as i64;
                    r.last_date = last_date;
                    r.last_message_id = top_id;
                    r.last_message = last_json;
                    if let Some(until) = notify_muted_until {
                        r.muted_until = until;
                    }
                    if let Some(show) = notify_show_previews {
                        r.notify_show_previews = show;
                    }
                    self.chats.insert(r.id, r.clone());
                    changed.push(r.clone());
                }
            }
        }
        let secret_recs: Vec<ChatRec> = self.chats.values().filter(|c| c.kind == 3).cloned().collect();
        for rec in secret_recs {
            if !changed.iter().any(|c| c.id == rec.id) {
                changed.push(rec);
            }
        }
        for rec in changed {
            self.send_chat_update(&rec);
        }
        self.handle_common_result(&res);
        Ok(empty_ok())
    }

    fn secret_id_from_chat_id(chat_id: i64) -> Option<i32> {
        if chat_id < -2_000_000_000_000i64 {
            Some((-2_000_000_000_000i64 - chat_id) as i32)
        } else {
            None
        }
    }

    fn secret_chat_id(sid: i32) -> i64 {
        -2_000_000_000_000i64 - sid as i64
    }

    fn secret_state_path(&self) -> PathBuf {
        self.account_dir.join("secret_chats.bin")
    }

    fn save_secret_chats(&self) {
        let path = self.secret_state_path();
        let mut buf = Vec::new();
        buf.extend_from_slice(b"NGSEC2\0\0");
        let mut list: Vec<&SecretChatState> = self.secret_chats.values().collect();
        list.sort_by_key(|s| s.id);
        buf.extend_from_slice(&(list.len() as u32).to_le_bytes());
        for st in list {
            buf.extend_from_slice(&st.id.to_le_bytes());
            buf.extend_from_slice(&st.access_hash.to_le_bytes());
            buf.extend_from_slice(&st.user_id.to_le_bytes());
            buf.extend_from_slice(&st.auth_key);
            buf.push(if st.admin { 1 } else { 0 });
            buf.extend_from_slice(&st.in_seq_no.to_le_bytes());
            buf.extend_from_slice(&st.out_seq_no.to_le_bytes());
            buf.extend_from_slice(&st.layer.to_le_bytes());
            buf.extend_from_slice(&st.ttl.to_le_bytes());
            buf.extend_from_slice(&st.ttr.to_le_bytes());
            buf.extend_from_slice(&st.updated_at.to_le_bytes());
            buf.extend_from_slice(&st.next_msg_id.to_le_bytes());
            let title = st.title.as_bytes();
            buf.extend_from_slice(&(title.len() as u32).to_le_bytes());
            buf.extend_from_slice(title);
            buf.push(st.rekey_state);
            buf.extend_from_slice(&st.rekey_exchange_id.to_le_bytes());
            buf.extend_from_slice(&(st.rekey_temp.len() as u32).to_le_bytes());
            buf.extend_from_slice(&st.rekey_temp);
        }
        let tmp = self.account_dir.join("secret_chats.bin.tmp");
        if fs::write(&tmp, &buf).is_ok() {
            let _ = fs::rename(&tmp, &path);
        }
    }

    fn secret_history_path(&self) -> PathBuf {
        self.account_dir.join("secret_history.json")
    }

    fn save_secret_history(&self) {
        let mut fields: Vec<(String, Json)> = Vec::new();
        for (sid, list) in &self.secret_history {
            fields.push((sid.to_string(), Json::Arr(list.clone())));
        }
        let data = Json::obj_owned(fields).to_json_string();
        let tmp = self.account_dir.join("secret_history.json.tmp");
        if fs::write(&tmp, data).is_ok() {
            let _ = fs::rename(&tmp, self.secret_history_path());
        }
    }

    fn load_secret_history(&mut self) {
        let Ok(text) = fs::read_to_string(self.secret_history_path()) else { return };
        let Ok(val) = parse_json(&text) else { return };
        let Some(entries) = val.as_obj() else { return };
        for (key, value) in entries {
            let Ok(sid) = key.parse::<i32>() else { continue };
            if !self.secret_chats.contains_key(&sid) { continue; }
            let Some(list) = value.as_arr() else { continue };
            self.secret_history.insert(sid, list.to_vec());
            let cid = Self::secret_chat_id(sid);
            if let Some(rec) = self.chats.get_mut(&cid) {
                if let Some(last) = list.last() {
                    rec.last_message = Some(last.clone());
                    rec.last_date = last.get("date").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                    rec.last_message_id = last.get("id").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                    if rec.order == 0 { rec.order = rec.last_date as i64; }
                }
            }
        }
    }

    fn secret_files_path(&self) -> PathBuf {
        self.account_dir.join("secret_files.json")
    }

    fn save_secret_files(&self) {
        let mut fields: Vec<(String, Json)> = Vec::new();
        for (fid, info) in &self.files {
            let Some(c) = &info.decrypt else { continue };
            let access_hash = info.location.get_i64("access_hash");
            fields.push((fid.to_string(), Json::obj(vec![
                ("access_hash", access_hash.into()),
                ("size", info.size.into()),
                ("cipher_size", c.cipher_size.into()),
                ("key", base64_encode(&c.key).into()),
                ("iv", base64_encode(&c.iv).into()),
                ("path", info.path.to_string_lossy().to_string().into()),
            ])));
        }
        let data = Json::obj_owned(fields).to_json_string();
        let tmp = self.account_dir.join("secret_files.json.tmp");
        if fs::write(&tmp, data).is_ok() { let _ = fs::rename(&tmp, self.secret_files_path()); }
    }

    fn load_secret_files(&mut self) {
        let Ok(text) = fs::read_to_string(self.secret_files_path()) else { return };
        let Ok(val) = parse_json(&text) else { return };
        let Some(entries) = val.as_obj() else { return };
        for (key, value) in entries {
            let Ok(fid) = key.parse::<i64>() else { continue };
            let access_hash = value.get("access_hash").and_then(|v| v.as_i64()).unwrap_or(0);
            let size = value.get("size").and_then(|v| v.as_i64()).unwrap_or(0);
            let cipher_size = value.get("cipher_size").and_then(|v| v.as_i64()).unwrap_or(0);
            let key_bytes = base64_decode(&value.text_of("key"));
            let iv_bytes = base64_decode(&value.text_of("iv"));
            let path = value.text_of("path");
            if key_bytes.len() < 32 || iv_bytes.len() < 32 || fid == 0 { continue; }
            let mut k = [0u8; 32];
            let mut v = [0u8; 32];
            k.copy_from_slice(&key_bytes[..32]);
            v.copy_from_slice(&iv_bytes[..32]);
            let location = obj("inputEncryptedFileLocation", vec![
                ("id", long(fid)),
                ("access_hash", long(access_hash)),
            ]);
            self.files.insert(fid, FileLoc {
                location,
                size,
                path: PathBuf::from(path),
                kind: 1,
                decrypt: Some(SecretFileCrypto { key: k, iv: v, cipher_size }),
                dc_id: 0,
            });
        }
    }

    fn load_secret_chats(&mut self) {
        if !self.secret_chats.is_empty() { return; }
        let Ok(data) = fs::read(self.secret_state_path()) else { return };
        if data.len() < 8 { return; }
        let is_v2 = &data[..8] == b"NGSEC2\0\0";
        if !is_v2 && &data[..8] != b"NGSEC1\0\0" { return; }
        let mut pos = 8usize;
        let read_u32 = |data: &[u8], pos: &mut usize| -> Option<u32> {
            let b = data.get(*pos..*pos + 4)?;
            *pos += 4;
            Some(u32::from_le_bytes([b[0], b[1], b[2], b[3]]))
        };
        let read_i32 = |data: &[u8], pos: &mut usize| -> Option<i32> { read_u32(data, pos).map(|v| v as i32) };
        let read_i64 = |data: &[u8], pos: &mut usize| -> Option<i64> {
            let b = data.get(*pos..*pos + 8)?;
            *pos += 8;
            let mut a = [0u8; 8];
            a.copy_from_slice(b);
            Some(i64::from_le_bytes(a))
        };
        let Some(count) = read_u32(&data, &mut pos) else { return };
        if count > 100000 { return; }
        let mut loaded = Vec::new();
        for _ in 0..count {
            let Some(id) = read_i32(&data, &mut pos) else { return };
            let Some(access_hash) = read_i64(&data, &mut pos) else { return };
            let Some(user_id) = read_i64(&data, &mut pos) else { return };
            let Some(key_slice) = data.get(pos..pos + 256) else { return };
            pos += 256;
            let mut auth_key = [0u8; 256];
            auth_key.copy_from_slice(key_slice);
            let Some(&admin_b) = data.get(pos) else { return };
            pos += 1;
            let (Some(in_seq_no), Some(out_seq_no), Some(layer), Some(ttl), Some(ttr), Some(updated_at), Some(next_msg_id)) = (
                read_i32(&data, &mut pos), read_i32(&data, &mut pos), read_i32(&data, &mut pos),
                read_i32(&data, &mut pos), read_i32(&data, &mut pos), read_i64(&data, &mut pos),
                read_i32(&data, &mut pos),
            ) else { return };
            let Some(title_len) = read_u32(&data, &mut pos) else { return };
            let Some(title_slice) = data.get(pos..pos + title_len as usize) else { return };
            pos += title_len as usize;
            let title = String::from_utf8_lossy(title_slice).to_string();
            let (rekey_state, rekey_exchange_id, rekey_temp) = if is_v2 {
                let Some(&rs) = data.get(pos) else { return };
                pos += 1;
                let Some(eid) = read_i64(&data, &mut pos) else { return };
                let Some(tlen) = read_u32(&data, &mut pos) else { return };
                let Some(temp) = data.get(pos..pos + tlen as usize) else { return };
                pos += tlen as usize;
                (rs, eid, temp.to_vec())
            } else {
                (0u8, 0i64, Vec::new())
            };
            loaded.push(SecretChatState {
                id,
                access_hash,
                user_id,
                title,
                auth_key,
                admin: admin_b != 0,
                in_seq_no,
                out_seq_no,
                layer,
                ttl,
                ttr,
                updated_at,
                next_msg_id,
                rekey_state,
                rekey_exchange_id,
                rekey_temp,
            });
        }
        for st in loaded {
            let rec = self.make_secret_chat_rec(st.id, st.access_hash, st.user_id, &st.title, st.updated_at, None);
            self.chats.insert(rec.id, rec);
            self.secret_chats.insert(st.id, st);
        }
        self.load_secret_history();
    }

    fn make_secret_chat_rec(&self, sid: i32, access_hash: i64, user_id: i64, title: &str, order: i64, last_message: Option<Json>) -> ChatRec {
        let title = if title.trim().is_empty() { "私密聊天".to_string() } else { title.trim().to_string() };
        let raw = self.users.get(&user_id).map(|u| u.raw.clone()).unwrap_or_else(|| {
            obj("user", vec![
                ("id", long(user_id)),
                ("access_hash", long(0)),
                ("first_name", string(title.clone())),
            ])
        });
        let last_date = last_message.as_ref().and_then(|m| m.get("date")).and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        let last_id = last_message.as_ref().and_then(|m| m.get("id")).and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        ChatRec {
            id: Self::secret_chat_id(sid),
            kind: 3,
            inner_id: sid as i64,
            access_hash,
            title,
            raw,
            pinned: false,
            unread: 0,
            marked_unread: false,
            archived: false,
            order,
            last_message,
            last_date,
            last_message_id: last_id,
            is_channel: false,
            is_member: true,
            muted_until: 0,
            notify_show_previews: true,
        }
    }

    fn ensure_dh_config(&mut self) -> Result<(u32, Vec<u8>, i32), RpcError> {
        let cached = self.dh_config.clone();
        let version = cached.as_ref().map(|c| c.2).unwrap_or(0);
        let call = obj("messages.getDhConfig", vec![
            ("version", int(version)),
            ("random_length", int(0)),
        ]);
        let res = self.call(call)?;
        match schema().ctor_name(res.ctor).unwrap_or("") {
            "messages.dhConfig" => {
                let g = res.get_i32("g").max(2) as u32;
                let p = res.get_bytes("p");
                let v = res.get_i32("version");
                if p.is_empty() { return Err(RpcError::new(500, "服务器返回的 DH 参数为空")); }
                self.dh_config = Some((g, p.clone(), v));
                Ok((g, p, v))
            }
            "messages.dhConfigNotModified" => cached.ok_or_else(|| RpcError::new(500, "DH 参数未返回")),
            _ => Err(RpcError::new(500, "获取 DH 参数失败")),
        }
    }

    fn user_title_for(&mut self, user_id: i64) -> String {
        if let Some(u) = self.users.get(&user_id) {
            let name = format!("{} {}", u.raw.get_str("first_name"), u.raw.get_str("last_name")).trim().to_string();
            if !name.is_empty() { return name; }
            let username = u.raw.get_str("username");
            if !username.is_empty() { return username; }
        }
        "私密聊天".to_string()
    }

    fn input_encrypted_chat(sid: i32, access_hash: i64) -> TlObject {
        obj("inputEncryptedChat", vec![
            ("chat_id", int(sid)),
            ("access_hash", long(access_hash)),
        ])
    }

    fn create_new_secret_chat(&mut self, req: &Json) -> Result<Json, RpcError> {
        let user_id = j_i64(req, "user_id");
        if user_id <= 0 || user_id == self.me_id {
            return Err(RpcError::new(400, "无法与该用户创建私密聊天"));
        }
        let access = match self.users.get(&user_id) {
            Some(u) => u.access_hash,
            None => {
                let fetched = self.fetch_user(user_id, 0)?;
                fetched.map(|u| u.get_i64("access_hash")).unwrap_or(0)
            }
        };
        let (g, p, _v) = self.ensure_dh_config()?;
        let ctx = DhContext::generate(g, &p).map_err(|e| RpcError::new(500, format!("生成 DH 密钥失败：{e}")))?;
        let random_id = random_i64() as i32;
        let call = obj("messages.requestEncryption", vec![
            ("user_id", object(input_user(user_id, access))),
            ("random_id", int(random_id)),
            ("g_a", bytes(ctx.public_value.clone())),
        ]);
        let res = self.call(call)?;
        let name = schema().ctor_name(res.ctor).unwrap_or("");
        if name != "encryptedChatWaiting" {
            return Err(RpcError::new(500, format!("创建私密聊天返回异常状态：{name}")));
        }
        let sid = res.get_i32("id");
        let s_acc = res.get_i64("access_hash");
        if sid <= 0 {
            return Err(RpcError::new(500, "私密聊天标识无效"));
        }
        let title = self.user_title_for(user_id);
        self.pending_secrets.insert(sid, PendingSecret {
            id: sid,
            access_hash: s_acc,
            user_id,
            title: title.clone(),
            ctx,
        });
        let rec = self.make_secret_chat_rec(sid, s_acc, user_id, &title, now_secs() as i64, None);
        self.chats.insert(rec.id, rec.clone());
        self.send_chat_update(&rec);
        Ok(self.chat_json(&rec))
    }

    fn notify_secret_layer(&mut self, sid: i32, access_hash: i64, auth_key: &[u8; 256], admin: bool) -> Result<(), RpcError> {
        let rid = random_i64();
        let plain = secret::serialize_layer8_service(rid, SecretAction::NotifyLayer(secret::DEFAULT_LAYER));
        let blob = secret::encrypt_message(auth_key, &plain, admin).map_err(|e| RpcError::new(500, format!("加密会话层通知失败：{e}")))?;
        let call = obj("messages.sendEncryptedService", vec![
            ("peer", object(Self::input_encrypted_chat(sid, access_hash))),
            ("random_id", long(rid)),
            ("data", bytes(blob)),
        ]);
        let _ = self.call(call)?;
        Ok(())
    }

    fn handle_encryption_update(&mut self, chat: &TlObject) {
        let name = schema().ctor_name(chat.ctor).unwrap_or("");
        match name {
            "encryptedChatRequested" => {
                let sid = chat.get_i32("id");
                let access_hash = chat.get_i64("access_hash");
                let admin_id = chat.get_i64("admin_id");
                let g_a = chat.get_bytes("g_a");
                let Ok((g, p, _v)) = self.ensure_dh_config() else { return };
                let Ok(ctx) = DhContext::generate(g, &p) else { return };
                let Ok(auth_key) = ctx.shared_with(&g_a) else { return };
                let fp = secret::key_fingerprint(&auth_key);
                let call = obj("messages.acceptEncryption", vec![
                    ("peer", object(Self::input_encrypted_chat(sid, access_hash))),
                    ("g_b", bytes(ctx.public_value.clone())),
                    ("key_fingerprint", long(fp)),
                ]);
                if self.call(call).is_err() { return; }
                let title = self.user_title_for(admin_id);
                let st = SecretChatState {
                    id: sid,
                    access_hash,
                    user_id: admin_id,
                    title: title.clone(),
                    auth_key,
                    admin: false,
                    in_seq_no: 0,
                    out_seq_no: 0,
                    layer: secret::DEFAULT_LAYER,
                    ttl: 0,
                    ttr: 100,
                    updated_at: now_secs() as i64,
                    next_msg_id: 1,
                    rekey_state: 0,
                    rekey_exchange_id: 0,
                    rekey_temp: Vec::new(),
                };
                self.secret_chats.insert(sid, st);
                let rec = self.make_secret_chat_rec(sid, access_hash, admin_id, &title, now_secs() as i64, None);
                self.chats.insert(rec.id, rec.clone());
                self.save_secret_chats();
                self.send_chat_update(&rec);
                let _ = self.notify_secret_layer(sid, access_hash, &auth_key, false);
            }
            "encryptedChat" => {
                let sid = chat.get_i32("id");
                let Some(pending) = self.pending_secrets.remove(&sid) else { return };
                let g_a_or_b = chat.get_bytes("g_a_or_b");
                let Ok(auth_key) = pending.ctx.shared_with(&g_a_or_b) else { return };
                let fp = secret::key_fingerprint(&auth_key);
                if fp != chat.get_i64("key_fingerprint") {
                    let _ = self.call(obj("messages.discardEncryption", vec![
                        ("chat_id", int(sid)),
                        ("delete_history", bool_val(false)),
                    ]));
                    return;
                }
                let access_hash = chat.get_i64("access_hash");
                let st = SecretChatState {
                    id: sid,
                    access_hash,
                    user_id: pending.user_id,
                    title: pending.title.clone(),
                    auth_key,
                    admin: true,
                    in_seq_no: 0,
                    out_seq_no: 0,
                    layer: secret::DEFAULT_LAYER,
                    ttl: 0,
                    ttr: 100,
                    updated_at: now_secs() as i64,
                    next_msg_id: 1,
                    rekey_state: 0,
                    rekey_exchange_id: 0,
                    rekey_temp: Vec::new(),
                };
                self.secret_chats.insert(sid, st);
                let rec = self.make_secret_chat_rec(sid, access_hash, pending.user_id, &pending.title, now_secs() as i64, None);
                self.chats.insert(rec.id, rec.clone());
                self.save_secret_chats();
                self.send_chat_update(&rec);
                let _ = self.notify_secret_layer(sid, access_hash, &auth_key, true);
            }
            "encryptedChatDiscarded" => {
                let sid = chat.get_i32("id");
                self.pending_secrets.remove(&sid);
                if let Some(st) = self.secret_chats.remove(&sid) {
                    self.chats.remove(&Self::secret_chat_id(st.id));
                    self.secret_history.remove(&sid);
                    self.secret_sent.remove(&sid);
                    self.save_secret_chats();
                    self.save_secret_history();
                }
            }
            _ => {}
        }
    }

    fn append_secret_message(&mut self, sid: i32, out: bool, text: &str, date: i32) -> Json {
        self.append_secret_core(sid, out, text, None, None, date)
    }

    fn append_secret_media(&mut self, sid: i32, out: bool, media: &TlObject, caption: &str, local_path: Option<&str>, date: i32) -> Json {
        self.append_secret_core(sid, out, caption, Some(media), local_path, date)
    }

    fn append_secret_core(&mut self, sid: i32, out: bool, text: &str, media: Option<&TlObject>, local_path: Option<&str>, date: i32) -> Json {
        let Some(st) = self.secret_chats.get_mut(&sid) else { return Json::Null };
        let msg_id = st.next_msg_id.max(1);
        st.next_msg_id = msg_id + 1;
        st.updated_at = now_secs() as i64;
        let user_id = st.user_id;
        let cid = Self::secret_chat_id(sid);
        let sender = if out { self.me_id } else { user_id };
        let mut fields: Vec<(&str, TlValue)> = vec![
            ("id", int(msg_id)),
            ("peer_id", object(obj("peerUser", vec![("user_id", long(user_id))]))),
            ("from_id", object(obj("peerUser", vec![("user_id", long(sender))]))),
            ("date", int(date)),
            ("message", string(text.to_string())),
            ("out", bool_val(out)),
        ];
        if let Some(m) = media { fields.push(("media", object(m.clone()))); }
        let m = obj("message", fields);
        let mut jm = message_to_td(&m, self.me_id);
        jm.set("chat_id", cid.into());
        if let Some(path) = local_path { Self::patch_local_media(&mut jm, path); }
        self.secret_history.entry(sid).or_default().push(jm.clone());
        if self.secret_history.get(&sid).map(|h| h.len()).unwrap_or(0) > 5000 {
            if let Some(h) = self.secret_history.get_mut(&sid) {
                let drop = h.len() - 5000;
                h.drain(..drop);
            }
        }
        self.save_secret_history();
        if let Some(rec) = self.chats.get_mut(&cid) {
            rec.last_message = Some(jm.clone());
            rec.last_date = date;
            rec.last_message_id = msg_id;
            rec.order = date as i64;
        }
        emit(self.handle, Json::obj(vec![
            ("@type", "updateNewMessage".into()),
            ("message", jm.clone()),
        ]));
        self.save_secret_chats();
        jm
    }

    fn patch_local_file(mut file: Json, path: &str) -> Json {
        file.set("local", crate::native::convert::local_file_json(path, false, true));
        file
    }

    fn patch_nested_local(content: &mut Json, outer: &str, inner: &str, path: &str) {
        let Some(mut box_obj) = content.remove(outer) else { return };
        if let Some(f) = box_obj.remove(inner) {
            box_obj.set(inner, Self::patch_local_file(f, path));
        }
        content.set(outer, box_obj);
    }

    fn patch_local_media(jm: &mut Json, path: &str) {
        let Some(mut content) = jm.remove("content") else { return };
        let ctype = content.text_of("@type");
        match ctype.as_str() {
            "messagePhoto" => {
                if let Some(mut photo) = content.remove("photo") {
                    if let Some(Json::Arr(list)) = photo.remove("sizes") {
                        let sizes = list.into_iter().map(|mut item| {
                            if let Some(f) = item.remove("photo") {
                                item.set("photo", Self::patch_local_file(f, path));
                            }
                            item
                        }).collect();
                        photo.set("sizes", Json::Arr(sizes));
                    }
                    content.set("photo", photo);
                }
            }
            "messageDocument" => Self::patch_nested_local(&mut content, "document", "document", path),
            "messageVideo" => Self::patch_nested_local(&mut content, "video", "video", path),
            "messageAnimation" => Self::patch_nested_local(&mut content, "animation", "animation", path),
            "messageVoiceNote" => Self::patch_nested_local(&mut content, "voice_note", "voice", path),
            "messageAudio" => Self::patch_nested_local(&mut content, "audio", "audio", path),
            _ => {}
        }
        jm.set("content", content);
    }

    /// 文件已经在本地且长度完整时返回它的路径，供历史消息/冷启动缓存直接展示，
    /// 不必等网络下载接口再跑一遍。
    fn file_done_path(&self, fid: i64) -> Option<String> {
        if fid == 0 { return None; }
        let info = self.files.get(&fid)?;
        let md = fs::metadata(&info.path).ok()?;
        if md.len() == 0 { return None; }
        // 图片与缩略图是整文件原子写入，服务端声明的 size 偶尔与真实字节数有偏差，
        // 非空即可作为本地缓存展示；视频等流式文件仍要求长度完整。
        if info.kind != 0 && fid > 0 && info.size > 0 && md.len() as i64 != info.size {
            return None;
        }
        Some(info.path.to_string_lossy().to_string())
    }

    fn patch_thumbnail_local(jm: &mut Json, path: &str) {
        let Some(mut content) = jm.remove("content") else { return };
        let outer = match content.text_of("@type").as_str() {
            "messageVideo" => "video",
            "messageAnimation" => "animation",
            "messageVideoNote" => "video_note",
            _ => {
                jm.set("content", content);
                return;
            }
        };
        let Some(mut box_obj) = content.remove(outer) else {
            jm.set("content", content);
            return;
        };
        if let Some(mut th) = box_obj.remove("thumbnail") {
            if let Some(f) = th.remove("file") {
                th.set("file", Self::patch_local_file(f, path));
            }
            box_obj.set("thumbnail", th);
        }
        content.set(outer, box_obj);
        jm.set("content", content);
    }

    /// 把已下载到本地的图片、视频和视频封面回填到 TDLib 风格的 local 字段，
    /// 让前端按缓存直接加载；未下载的文件保持空路径交给 downloadFile 处理。
    fn fill_cached_local_paths(&mut self, jm: &mut Json) {
        let ids = {
            let Some(content) = jm.get("content") else { return };
            let ctype = content.text_of("@type");
            let (outer, inner) = match ctype.as_str() {
                "messagePhoto" => ("photo", ""),
                "messageVideo" => ("video", "video"),
                "messageAnimation" => ("animation", "animation"),
                "messageVideoNote" => ("video_note", "video"),
                "messageSticker" => ("sticker", "sticker"),
                "messageVoiceNote" => ("voice_note", "voice"),
                "messageAudio" => ("audio", "audio"),
                "messageDocument" => ("document", "document"),
                _ => return,
            };
            let Some(box_obj) = content.get(outer) else { return };
            let fid = if ctype == "messagePhoto" {
                box_obj
                    .get("sizes")
                    .and_then(|v| v.as_arr())
                    .and_then(|arr| {
                        arr.iter().find_map(|s| {
                            s.get("photo")
                                .and_then(|f| f.get("id"))
                                .and_then(|v| v.as_i64())
                        })
                    })
            } else {
                box_obj
                    .get(inner)
                    .and_then(|f| f.get("id"))
                    .and_then(|v| v.as_i64())
            };
            let thumb_fid = box_obj
                .get("thumbnail")
                .and_then(|t| t.get("file"))
                .and_then(|f| f.get("id"))
                .and_then(|v| v.as_i64())
                .unwrap_or(0);
            (fid.unwrap_or(0), thumb_fid)
        };
        if let Some(path) = self.file_done_path(ids.0) {
            Self::patch_local_media(jm, &path);
        }
        if ids.1 != 0 {
            if let Some(path) = self.file_done_path(ids.1) {
                Self::patch_thumbnail_local(jm, &path);
            }
        }
    }

    fn message_json_cached(&mut self, m: &TlObject) -> Json {
        let mut jm = message_to_td(m, self.me_id);
        self.fill_cached_local_paths(&mut jm);
        jm
    }

    fn secret_media_to_tl(fid: i64, access_hash: i64, media: &secret::SecretMedia) -> Option<TlObject> {
        match media {
            secret::SecretMedia::Photo { w, h, size, .. } => {
                let size_i32 = (*size).clamp(0, i32::MAX as i64) as i32;
                let ps = obj("photoSize", vec![
                    ("type", string("y")),
                    ("w", int((*w).max(1))),
                    ("h", int((*h).max(1))),
                    ("size", int(size_i32)),
                ]);
                let photo = obj("photo", vec![
                    ("id", long(fid)),
                    ("access_hash", long(access_hash)),
                    ("file_reference", bytes(vec![])),
                    ("date", int(now_secs())),
                    ("sizes", vec(vec![object(ps)])),
                    ("dc_id", int(0)),
                ]);
                Some(obj("messageMediaPhoto", vec![("photo", object(photo))]))
            }
            secret::SecretMedia::Document { mime, size, attrs, .. } => {
                let mut tl_attrs = Vec::new();
                let mut has_name = false;
                for attr in attrs {
                    match attr {
                        secret::SecretMediaAttr::FileName(name) => {
                            has_name = true;
                            tl_attrs.push(object(obj("documentAttributeFilename", vec![("file_name", string(name.clone()))])));
                        }
                        secret::SecretMediaAttr::Video { duration, w, h } => {
                            let mut vf: Vec<(&str, TlValue)> = vec![
                                ("duration", int(*duration)),
                                ("w", int(*w)),
                                ("h", int(*h)),
                            ];
                            vf.push(("supports_streaming", bool_val(true)));
                            tl_attrs.push(object(obj("documentAttributeVideo", vf)));
                        }
                        secret::SecretMediaAttr::Audio { voice, duration, title, performer } => {
                            let mut af: Vec<(&str, TlValue)> = vec![("duration", int(*duration))];
                            if *voice { af.push(("voice", bool_val(true))); }
                            if !title.is_empty() { af.push(("title", string(title.clone()))); }
                            if !performer.is_empty() { af.push(("performer", string(performer.clone()))); }
                            tl_attrs.push(object(obj("documentAttributeAudio", af)));
                        }
                        secret::SecretMediaAttr::ImageSize { w, h } => {
                            tl_attrs.push(object(obj("documentAttributeImageSize", vec![("w", int(*w)), ("h", int(*h))])));
                        }
                        secret::SecretMediaAttr::Other => {}
                    }
                }
                if !has_name {
                    tl_attrs.insert(0, object(obj("documentAttributeFilename", vec![("file_name", string("file"))])));
                }
                let doc = obj("document", vec![
                    ("id", long(fid)),
                    ("access_hash", long(access_hash)),
                    ("file_reference", bytes(vec![])),
                    ("date", int(now_secs())),
                    ("mime_type", string(mime.clone())),
                    ("size", long(*size)),
                    ("dc_id", int(0)),
                    ("attributes", vec(tl_attrs)),
                ]);
                Some(obj("messageMediaDocument", vec![("document", object(doc))]))
            }
            secret::SecretMedia::Unsupported => None,
        }
    }

    fn register_secret_media_file(&mut self, fid: i64, access_hash: i64, cipher_size: i64, media: &secret::SecretMedia) -> bool {
        let (size, key, iv, path, kind) = match media {
            secret::SecretMedia::Photo { size, key, iv, .. } => {
                (size.clone(), key, iv, self.file_path_for(fid, ".jpg"), 0)
            }
            secret::SecretMedia::Document { mime, size, key, iv, attrs, .. } => {
                let name = attrs.iter().find_map(|a| match a {
                    secret::SecretMediaAttr::FileName(n) => Some(n.clone()),
                    _ => None,
                }).unwrap_or_default();
                let ext = ext_for_mime(mime, &name);
                (size.clone(), key, iv, self.file_path_for(fid, &ext), 1)
            }
            secret::SecretMedia::Unsupported => return false,
        };
        if key.len() < 32 || iv.len() < 32 { return false; }
        let mut k = [0u8; 32];
        let mut v = [0u8; 32];
        k.copy_from_slice(&key[..32]);
        v.copy_from_slice(&iv[..32]);
        let location = obj("inputEncryptedFileLocation", vec![
            ("id", long(fid)),
            ("access_hash", long(access_hash)),
        ]);
        self.files.insert(fid, FileLoc {
            location,
            size,
            path,
            kind,
            decrypt: Some(SecretFileCrypto { key: k, iv: v, cipher_size }),
            dc_id: 0,
        });
        self.save_secret_files();
        true
    }

    fn upload_encrypted_file(&mut self, ciphertext: &[u8], key_fp: i32) -> Result<TlObject, RpcError> {
        if ciphertext.is_empty() { return Err(RpcError::new(400, "加密文件为空")); }
        if ciphertext.len() > 2 * 1024 * 1024 * 1024 {
            return Err(RpcError::new(400, "文件过大"));
        }
        let part_size = 512 * 1024usize;
        let parts = (ciphertext.len() + part_size - 1) / part_size;
        let mut file_id = random_i64().abs();
        if file_id == 0 { file_id = 1; }
        let big = ciphertext.len() >= 10 * 1024 * 1024;
        for (idx, chunk) in ciphertext.chunks(part_size).enumerate() {
            let call = if big {
                obj("upload.saveBigFilePart", vec![
                    ("file_id", long(file_id)),
                    ("file_part", int(idx as i32)),
                    ("file_total_parts", int(parts as i32)),
                    ("bytes", bytes(chunk.to_vec())),
                ])
            } else {
                obj("upload.saveFilePart", vec![
                    ("file_id", long(file_id)),
                    ("file_part", int(idx as i32)),
                    ("bytes", bytes(chunk.to_vec())),
                ])
            };
            let c = self.client.as_mut().ok_or_else(|| RpcError::new(401, "尚未连接 Telegram"))?;
            c.call_typed(&call, "Bool")?;
        }
        if big {
            Ok(obj("inputEncryptedFileBigUploaded", vec![
                ("id", long(file_id)),
                ("parts", int(parts as i32)),
                ("key_fingerprint", int(key_fp)),
            ]))
        } else {
            let digest = secret::md5(ciphertext);
            let mut md5_hex = String::with_capacity(32);
            for b in digest { md5_hex.push_str(&format!("{b:02x}")); }
            Ok(obj("inputEncryptedFileUploaded", vec![
                ("id", long(file_id)),
                ("parts", int(parts as i32)),
                ("md5_checksum", string(md5_hex)),
                ("key_fingerprint", int(key_fp)),
            ]))
        }
    }

    fn send_secret_media(&mut self, sid: i32, content: &Json) -> Result<Json, RpcError> {
        let ctype = content.text_of("@type");
        let (caption, _) = Self::caption_of(content);
        let Some(st) = self.secret_chats.get(&sid).cloned() else {
            return Err(RpcError::new(400, "私密聊天尚未建立，等待对方确认"));
        };
        let (media, local_path, input_file) = match ctype.as_str() {
            "inputMessagePhoto" => {
                let photo = content.get("photo").ok_or_else(|| RpcError::new(400, "缺少图片"))?;
                let file_obj = photo.get("photo").unwrap_or(photo);
                let path = Self::local_input_path(file_obj);
                if path.is_empty() { return Err(RpcError::new(400, "缺少本地图片路径")); }
                let data = fs::read(&path).map_err(|e| RpcError::new(400, format!("读取本地文件失败：{e}")))?;
                if data.is_empty() { return Err(RpcError::new(400, "文件为空")); }
                let (key, iv, cipher) = secret::file_encrypt(&data);
                let fp = secret::file_key_fingerprint(&key, &iv);
                let input_file = self.upload_encrypted_file(&cipher, fp)?;
                let mut w = photo.get("width").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                let mut h = photo.get("height").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                if w <= 0 || h <= 0 {
                    if let Some((dw, dh)) = image_dimensions(&data) { w = dw; h = dh; }
                }
                let media = secret::SecretMedia::Photo {
                    w, h, size: data.len() as i64,
                    key: key.to_vec(), iv: iv.to_vec(), caption: caption.clone(),
                };
                (media, path, input_file)
            }
            "inputMessageVideo" | "inputMessageVoiceNote" | "inputMessageAudio" | "inputMessageDocument" => {
                let inner_key = match ctype.as_str() {
                    "inputMessageVideo" => "video",
                    "inputMessageVoiceNote" => "voice_note",
                    "inputMessageAudio" => "audio",
                    _ => "document",
                };
                let inner = content.get(inner_key).ok_or_else(|| RpcError::new(400, "缺少媒体对象"))?;
                let file_obj = match ctype.as_str() {
                    "inputMessageVideo" => inner.get("video"),
                    "inputMessageVoiceNote" => inner.get("voice_note"),
                    "inputMessageAudio" => inner.get("audio"),
                    _ => inner.get("document"),
                }.unwrap_or(inner);
                let path = Self::local_input_path(file_obj);
                if path.is_empty() { return Err(RpcError::new(400, "缺少本地文件路径")); }
                let data = fs::read(&path).map_err(|e| RpcError::new(400, format!("读取本地文件失败：{e}")))?;
                if data.is_empty() { return Err(RpcError::new(400, "文件为空")); }
                let pb = PathBuf::from(&path);
                let fname = pb.file_name().map(|s| s.to_string_lossy().to_string()).unwrap_or_else(|| "file.bin".into());
                let mime = match ctype.as_str() {
                    "inputMessageVideo" => "video/mp4".to_string(),
                    "inputMessageVoiceNote" => "audio/ogg".to_string(),
                    "inputMessageAudio" => "audio/mpeg".to_string(),
                    _ => "application/octet-stream".to_string(),
                };
                let mut attrs = vec![secret::SecretMediaAttr::FileName(fname)];
                match ctype.as_str() {
                    "inputMessageVideo" => {
                        let dur = inner.get("duration").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                        let w = inner.get("width").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                        let h = inner.get("height").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                        attrs.push(secret::SecretMediaAttr::Video { duration: dur, w, h });
                    }
                    "inputMessageVoiceNote" => {
                        let dur = inner.get("duration").and_then(|v| v.as_i64()).unwrap_or(1) as i32;
                        attrs.push(secret::SecretMediaAttr::Audio { voice: true, duration: dur, title: String::new(), performer: String::new() });
                    }
                    "inputMessageAudio" => {
                        let dur = inner.get("duration").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                        let title = inner.text_of("title");
                        let performer = inner.text_of("performer");
                        attrs.push(secret::SecretMediaAttr::Audio { voice: false, duration: dur, title, performer });
                    }
                    _ => {}
                }
                let (key, iv, cipher) = secret::file_encrypt(&data);
                let fp = secret::file_key_fingerprint(&key, &iv);
                let input_file = self.upload_encrypted_file(&cipher, fp)?;
                let media = secret::SecretMedia::Document {
                    mime, size: data.len() as i64,
                    key: key.to_vec(), iv: iv.to_vec(), attrs, caption: caption.clone(),
                };
                (media, path, input_file)
            }
            _ => return Err(RpcError::new(400, "私密聊天暂不支持该消息类型")),
        };
        let in_wire = st.wire_in_seq_no();
        let out_wire = st.wire_out_seq_no();
        let rid = random_i64();
        let plain = secret::serialize_layer_media(in_wire, out_wire, rid, st.ttl, &caption, &media);
        let blob = secret::encrypt_message(&st.auth_key, &plain, st.admin)
            .map_err(|e| RpcError::new(500, format!("加密消息失败：{e}")))?;
        let file_id = input_file.get_i64("id");
        let call = obj("messages.sendEncryptedFile", vec![
            ("peer", object(Self::input_encrypted_chat(sid, st.access_hash))),
            ("random_id", long(rid)),
            ("data", bytes(blob.clone())),
            ("file", object(input_file)),
        ]);
        let res = self.call(call)?;
        let date = res.get_i32("date");
        let date = if date > 0 { date } else { now_secs() };
        if let Some(cur) = self.secret_chats.get_mut(&sid) {
            cur.out_seq_no += 1;
            cur.ttr -= 1;
        }
        self.secret_sent.entry(sid).or_default().push_back((out_wire, blob));
        if let Some(q) = self.secret_sent.get_mut(&sid) {
            while q.len() > 128 { q.pop_front(); }
        }
        let media_tl = Self::secret_media_to_tl(file_id, 0, &media)
            .ok_or_else(|| RpcError::new(500, "无法构造私密媒体消息"))?;
        let jm = self.append_secret_media(sid, true, &media_tl, &caption, Some(&local_path), date);
        self.maybe_secret_rekey(sid);
        Ok(jm)
    }

    fn send_secret_text(&mut self, sid: i32, content: &Json) -> Result<Json, RpcError> {
        let ctype = content.text_of("@type");
        if ctype != "inputMessageText" {
            return self.send_secret_media(sid, content);
        }
        let text = content.get("text").map(|x| x.text_of("text")).unwrap_or_default();
        if text.as_bytes().len() > 512 * 1024 {
            return Err(RpcError::new(400, "消息内容过长"));
        }
        let Some(st) = self.secret_chats.get(&sid).cloned() else {
            return Err(RpcError::new(400, "私密聊天尚未建立，等待对方确认"));
        };
        let in_wire = st.wire_in_seq_no();
        let out_wire = st.wire_out_seq_no();
        let rid = random_i64();
        let plain = secret::serialize_layer_text(in_wire, out_wire, rid, st.ttl, &text);
        let blob = secret::encrypt_message(&st.auth_key, &plain, st.admin)
            .map_err(|e| RpcError::new(500, format!("加密消息失败：{e}")))?;
        let call = obj("messages.sendEncrypted", vec![
            ("peer", object(Self::input_encrypted_chat(sid, st.access_hash))),
            ("random_id", long(rid)),
            ("data", bytes(blob.clone())),
        ]);
        let res = self.call(call)?;
        let date = res.get_i32("date");
        let date = if date > 0 { date } else { now_secs() };
        if let Some(cur) = self.secret_chats.get_mut(&sid) {
            cur.out_seq_no += 1;
            cur.ttr -= 1;
        }
        self.secret_sent.entry(sid).or_default().push_back((out_wire, blob));
        if let Some(q) = self.secret_sent.get_mut(&sid) {
            while q.len() > 128 { q.pop_front(); }
        }
        let jm = self.append_secret_message(sid, true, &text, date);
        self.maybe_secret_rekey(sid);
        Ok(jm)
    }

    fn send_secret_service(&mut self, sid: i32, action: SecretAction) -> Result<(), RpcError> {
        let Some(st) = self.secret_chats.get(&sid).cloned() else { return Ok(()) };
        let in_wire = st.wire_in_seq_no();
        let out_wire = st.wire_out_seq_no();
        let rid = random_i64();
        let plain = secret::serialize_layer_service(in_wire, out_wire, rid, action);
        let blob = secret::encrypt_message(&st.auth_key, &plain, st.admin)
            .map_err(|e| RpcError::new(500, format!("加密服务消息失败：{e}")))?;
        let call = obj("messages.sendEncryptedService", vec![
            ("peer", object(Self::input_encrypted_chat(sid, st.access_hash))),
            ("random_id", long(rid)),
            ("data", bytes(blob.clone())),
        ]);
        let _ = self.call(call)?;
        if let Some(cur) = self.secret_chats.get_mut(&sid) {
            cur.out_seq_no += 1;
            cur.ttr -= 1;
        }
        self.secret_sent.entry(sid).or_default().push_back((out_wire, blob));
        if let Some(q) = self.secret_sent.get_mut(&sid) {
            while q.len() > 128 { q.pop_front(); }
        }
        self.save_secret_chats();
        Ok(())
    }

    fn clear_secret_rekey(&mut self, sid: i32) {
        if let Some(cur) = self.secret_chats.get_mut(&sid) {
            cur.rekey_state = 0;
            cur.rekey_exchange_id = 0;
            cur.rekey_temp.clear();
        }
        self.save_secret_chats();
    }

    fn initiate_secret_rekey(&mut self, sid: i32) -> Result<(), RpcError> {
        let Some(st) = self.secret_chats.get(&sid).cloned() else { return Ok(()) };
        if st.rekey_state != 0 { return Ok(()); }
        let (g, p, _v) = self.ensure_dh_config()?;
        let ctx = DhContext::generate(g, &p).map_err(|e| RpcError::new(500, format!("生成轮换密钥失败：{e}")))?;
        let exchange_id = random_i64();
        if let Some(cur) = self.secret_chats.get_mut(&sid) {
            cur.rekey_state = 1;
            cur.rekey_exchange_id = exchange_id;
            cur.rekey_temp = ctx.private.to_vec();
        }
        self.save_secret_chats();
        self.send_secret_service(sid, SecretAction::RequestKey {
            exchange_id,
            g_a: ctx.public_value,
        })
    }

    fn maybe_secret_rekey(&mut self, sid: i32) {
        let should = match self.secret_chats.get(&sid) {
            Some(st) => st.rekey_state == 0 && (st.ttr <= 0 || now_secs() as i64 - st.updated_at > 7 * 24 * 3600),
            None => false,
        };
        if should {
            let _ = self.initiate_secret_rekey(sid);
        }
    }

    fn handle_secret_request_key(&mut self, sid: i32, exchange_id: i64, g_a: Vec<u8>) {
        let Some(st) = self.secret_chats.get(&sid).cloned() else { return };
        if st.rekey_state == 1 && st.rekey_exchange_id > exchange_id {
            return;
        }
        let Ok((g, p, _v)) = self.ensure_dh_config() else { return };
        let Ok(ctx) = DhContext::generate(g, &p) else { return };
        let Ok(auth_key) = ctx.shared_with(&g_a) else { return };
        let fp = secret::key_fingerprint(&auth_key);
        if let Some(cur) = self.secret_chats.get_mut(&sid) {
            cur.rekey_state = 2;
            cur.rekey_exchange_id = exchange_id;
            cur.rekey_temp = auth_key.to_vec();
        }
        self.save_secret_chats();
        let _ = self.send_secret_service(sid, SecretAction::AcceptKey {
            exchange_id,
            g_b: ctx.public_value,
            key_fingerprint: fp,
        });
    }

    fn handle_secret_accept_key(&mut self, sid: i32, exchange_id: i64, g_b: Vec<u8>, received_fp: i64) {
        let Some(st) = self.secret_chats.get(&sid).cloned() else { return };
        if st.rekey_state != 1 || st.rekey_exchange_id != exchange_id {
            return;
        }
        if st.rekey_temp.len() != 256 {
            self.clear_secret_rekey(sid);
            let _ = self.send_secret_service(sid, SecretAction::AbortKey { exchange_id });
            return;
        }
        let Ok((g, p, _v)) = self.ensure_dh_config() else { return };
        let mut private = [0u8; 256];
        private.copy_from_slice(&st.rekey_temp[..256]);
        let ctx = DhContext { private, p: p.clone(), g, public_value: Vec::new() };
        let Ok(new_key) = ctx.shared_with(&g_b) else {
            self.clear_secret_rekey(sid);
            let _ = self.send_secret_service(sid, SecretAction::AbortKey { exchange_id });
            return;
        };
        let fp = secret::key_fingerprint(&new_key);
        if fp != received_fp {
            self.clear_secret_rekey(sid);
            let _ = self.send_secret_service(sid, SecretAction::AbortKey { exchange_id });
            return;
        }
        // CommitKey 必须使用旧密钥发送，发送完成后双方再切换到新密钥
        if self.send_secret_service(sid, SecretAction::CommitKey { exchange_id, key_fingerprint: fp }).is_err() {
            self.clear_secret_rekey(sid);
            return;
        }
        if let Some(cur) = self.secret_chats.get_mut(&sid) {
            cur.auth_key = new_key;
            cur.ttr = 100;
            cur.updated_at = now_secs() as i64;
            cur.rekey_state = 0;
            cur.rekey_exchange_id = 0;
            cur.rekey_temp.clear();
        }
        self.secret_sent.remove(&sid);
        self.save_secret_chats();
    }

    fn handle_secret_commit_key(&mut self, sid: i32, exchange_id: i64, received_fp: i64) {
        let Some(st) = self.secret_chats.get(&sid).cloned() else { return };
        if st.rekey_state != 2 || st.rekey_exchange_id != exchange_id {
            return;
        }
        if st.rekey_temp.len() != 256 {
            self.clear_secret_rekey(sid);
            let _ = self.send_secret_service(sid, SecretAction::AbortKey { exchange_id });
            return;
        }
        let mut new_key = [0u8; 256];
        new_key.copy_from_slice(&st.rekey_temp[..256]);
        if secret::key_fingerprint(&new_key) != received_fp {
            self.clear_secret_rekey(sid);
            let _ = self.send_secret_service(sid, SecretAction::AbortKey { exchange_id });
            return;
        }
        if let Some(cur) = self.secret_chats.get_mut(&sid) {
            cur.auth_key = new_key;
            cur.ttr = 100;
            cur.updated_at = now_secs() as i64;
            cur.rekey_state = 0;
            cur.rekey_exchange_id = 0;
            cur.rekey_temp.clear();
        }
        self.secret_sent.remove(&sid);
        self.save_secret_chats();
        let _ = self.send_secret_service(sid, SecretAction::Noop);
    }

    fn handle_secret_abort_key(&mut self, sid: i32, exchange_id: i64) {
        let matches = self.secret_chats.get(&sid).map(|st| st.rekey_exchange_id == exchange_id).unwrap_or(false);
        if matches { self.clear_secret_rekey(sid); }
    }

    fn handle_new_encrypted_message(&mut self, em: &TlObject) {
        let sid = em.get_i32("chat_id");
        let date = em.get_i32("date");
        let data = em.get_bytes("bytes");
        let enc_file = em.get_obj("file").cloned();
        let Some(st) = self.secret_chats.get(&sid).cloned() else { return };
        let Ok(plain) = secret::decrypt_message(&st.auth_key, &data, st.admin) else { return };
        let Ok(parsed) = secret::parse_secret_plaintext(&plain) else { return };
        let expected = st.wire_in_seq_no();
        let mut resend: Option<(i32, i32)> = None;
        if parsed.layer > 0 && parsed.out_seq_no > expected {
            resend = Some((expected, parsed.out_seq_no - 2));
        }
        let mut updated = st.clone();
        if parsed.layer > 0 {
            updated.in_seq_no += 1;
            if parsed.layer > updated.layer {
                updated.layer = parsed.layer;
            }
        }
        updated.ttr -= 1;
        updated.updated_at = now_secs() as i64;
        if let Some(SecretAction::SetTtl(ttl)) = &parsed.action {
            updated.ttl = *ttl;
        }
        if let Some(SecretAction::NotifyLayer(layer)) = &parsed.action {
            if *layer > 0 { updated.layer = *layer; }
        }
        self.secret_chats.insert(sid, updated);

        if let Some((start, end)) = resend {
            let blobs: Vec<Vec<u8>> = self.secret_sent.get(&sid).map(|q| {
                q.iter().filter(|(seq, _)| *seq >= start && *seq <= end).map(|(_, b)| b.clone()).collect()
            }).unwrap_or_default();
            if !blobs.is_empty() {
                for blob in blobs {
                    let call = obj("messages.sendEncryptedService", vec![
                        ("peer", object(Self::input_encrypted_chat(sid, st.access_hash))),
                        ("random_id", long(random_i64())),
                        ("data", bytes(blob)),
                    ]);
                    let _ = self.call(call);
                }
            }
            let _ = self.send_secret_service(sid, SecretAction::Resend(start, end));
        }
        if let Some(action) = parsed.action.clone() {
            match action {
                SecretAction::Resend(start, end) => {
                    let blobs: Vec<Vec<u8>> = self.secret_sent.get(&sid).map(|q| {
                        q.iter().filter(|(seq, _)| *seq >= start && *seq <= end).map(|(_, b)| b.clone()).collect()
                    }).unwrap_or_default();
                    for blob in blobs {
                        let call = obj("messages.sendEncrypted", vec![
                            ("peer", object(Self::input_encrypted_chat(sid, st.access_hash))),
                            ("random_id", long(random_i64())),
                            ("data", bytes(blob)),
                        ]);
                        let _ = self.call(call);
                    }
                }
                SecretAction::SetTtl(ttl) => {
                    if let Some(cur) = self.secret_chats.get_mut(&sid) { cur.ttl = ttl; }
                    self.save_secret_chats();
                }
                SecretAction::NotifyLayer(layer) => {
                    if let Some(cur) = self.secret_chats.get_mut(&sid) {
                        if layer > 0 { cur.layer = layer; }
                    }
                    self.save_secret_chats();
                }
                SecretAction::RequestKey { exchange_id, g_a } => {
                    self.handle_secret_request_key(sid, exchange_id, g_a);
                }
                SecretAction::AcceptKey { exchange_id, g_b, key_fingerprint } => {
                    self.handle_secret_accept_key(sid, exchange_id, g_b, key_fingerprint);
                }
                SecretAction::CommitKey { exchange_id, key_fingerprint } => {
                    self.handle_secret_commit_key(sid, exchange_id, key_fingerprint);
                }
                SecretAction::AbortKey { exchange_id } => {
                    self.handle_secret_abort_key(sid, exchange_id);
                }
                SecretAction::Noop => {}
            }
        }
        let msg_date = if date > 0 { date } else { now_secs() };
        let mut caption = parsed.text.clone().unwrap_or_default();
        if caption.is_empty() {
            if let Some(media) = &parsed.media {
                match media {
                    secret::SecretMedia::Photo { caption: c, .. } | secret::SecretMedia::Document { caption: c, .. } => {
                        caption = c.clone();
                    }
                    _ => {}
                }
            }
        }
        let mut handled_media = false;
        if let Some(media) = &parsed.media {
            if !matches!(media, secret::SecretMedia::Unsupported) {
                if let Some(ef) = enc_file.as_ref().filter(|f| ctor_is(f, "encryptedFile")) {
                    let fid = ef.get_i64("id");
                    let access_hash = ef.get_i64("access_hash");
                    let cipher_size = ef.get_i64("size");
                    if fid > 0 && self.register_secret_media_file(fid, access_hash, cipher_size, media) {
                        if let Some(media_tl) = Self::secret_media_to_tl(fid, access_hash, media) {
                            let _ = self.append_secret_media(sid, false, &media_tl, &caption, None, msg_date);
                            handled_media = true;
                        }
                    }
                }
            }
        }
        if !handled_media {
            if let Some(text) = parsed.text {
                let text = if text.is_empty() && parsed.media.is_some() { "【加密媒体消息】".to_string() } else { text };
                let _ = self.append_secret_message(sid, false, &text, msg_date);
            } else {
                self.save_secret_chats();
            }
        }
        self.maybe_secret_rekey(sid);
    }

    fn get_chat(&mut self, req: &Json) -> Result<Json, RpcError> {
        let id = j_i64(req, "chat_id");
        if let Some(rec) = self.chats.get(&id).cloned() {
            return Ok(self.chat_json(&rec));
        }
        if id > 0 {
            if let Some(u) = self.fetch_user(id, 0)? {
                return Ok(self.chat_json(&self.chat_from_user(&u, false, 0, false)));
            }
            return Err(RpcError::new(404, "会话不存在，请先加载会话列表"));
        }
        // t.me/c/<频道>/<帖子> 这类私有链接只带数字 id：频道可能排在首批 100 个会话之后，
        // 先按 inner_id 扫描已缓存会话，再继续翻页拉取会话列表，避免已加入频道打不开。
        let (want_channel, inner) = if id < -1_000_000_000_000i64 {
            (true, -id - 1_000_000_000_000i64)
        } else {
            (false, -id)
        };
        if let Some(rec) = self
            .chats
            .values()
            .find(|c| c.inner_id == inner && (c.kind == 2) == want_channel)
            .cloned()
        {
            return Ok(self.chat_json(&rec));
        }
        if self.fetch_chat_from_dialogs(want_channel, inner)? {
            if let Some(rec) = self
                .chats
                .values()
                .find(|c| c.inner_id == inner && (c.kind == 2) == want_channel)
                .cloned()
            {
                return Ok(self.chat_json(&rec));
            }
        }
        Err(RpcError::new(
            404,
            if want_channel { "频道不存在或尚未加入" } else { "群组不存在或尚未加入" },
        ))
    }

    /// 分页拉取最近最多 500 个会话，用于按数字 id 定位未出现在首屏缓存里的频道/群。
    fn fetch_chat_from_dialogs(
        &mut self,
        want_channel: bool,
        inner_id: i64,
    ) -> Result<bool, RpcError> {
        let mut offset_date = 0i32;
        let mut offset_id = 0i32;
        let mut offset_peer = input_peer_empty();
        for _ in 0..5 {
            let call = obj("messages.getDialogs", vec![
                ("offset_date", int(offset_date)),
                ("offset_id", int(offset_id)),
                ("offset_peer", object(offset_peer.clone())),
                ("limit", int(100)),
                ("hash", long(0)),
            ]);
            let res = self.call(call)?;
            if ctor_is(&res, "messages.dialogsNotModified") {
                break;
            }
            if self
                .chats
                .values()
                .any(|c| c.inner_id == inner_id && (c.kind == 2) == want_channel)
            {
                return Ok(true);
            }
            let Some(dialogs) = res.get_vec("dialogs") else {
                break;
            };
            let Some(TlValue::Object(last)) = dialogs.last() else {
                break;
            };
            let Some(last_peer) = last.get_obj("peer") else {
                break;
            };
            offset_id = last.get_i32("top_message");
            let top_id = offset_id;
            offset_date = res
                .get_vec("messages")
                .and_then(|msgs| {
                    msgs.iter().find_map(|v| match v {
                        TlValue::Object(m) if m.get_i32("id") == top_id => Some(m.get_i32("date")),
                        _ => None,
                    })
                })
                .unwrap_or(0);
            let next = if ctor_is(last_peer, "peerChannel") {
                let cid = last_peer.get_i64("channel_id");
                let hash = res
                    .get_vec("chats")
                    .and_then(|cs| {
                        cs.iter().find_map(|v| match v {
                            TlValue::Object(c)
                                if ctor_is(c, "channel") && c.get_i64("id") == cid =>
                            {
                                Some(c.get_i64("access_hash"))
                            }
                            _ => None,
                        })
                    })
                    .unwrap_or(0);
                if hash == 0 {
                    break;
                }
                input_peer_channel(cid, hash)
            } else if ctor_is(last_peer, "peerChat") {
                input_peer_chat(last_peer.get_i64("chat_id"))
            } else if ctor_is(last_peer, "peerUser") {
                let uid = last_peer.get_i64("user_id");
                let hash = res
                    .get_vec("users")
                    .and_then(|us| {
                        us.iter().find_map(|v| match v {
                            TlValue::Object(u) if u.get_i64("id") == uid => {
                                Some(u.get_i64("access_hash"))
                            }
                            _ => None,
                        })
                    })
                    .unwrap_or(0);
                if hash == 0 {
                    break;
                }
                input_peer_user(uid, hash)
            } else {
                break;
            };
            offset_peer = next;
        }
        Ok(false)
    }

    fn chat_from_user(&self, u: &TlObject, pinned: bool, unread: i32, marked: bool) -> ChatRec {
        let id = u.get_i64("id");
        ChatRec {
            id,
            kind: 0,
            inner_id: id,
            access_hash: u.get_i64("access_hash"),
            title: format!("{} {}", u.get_str("first_name"), u.get_str("last_name")).trim().to_string(),
            raw: u.clone(),
            pinned,
            unread,
            marked_unread: marked,
            archived: false,
            order: 0,
            last_message: None,
            last_date: 0,
            last_message_id: 0,
            is_channel: false,
            is_member: true,
            muted_until: 0,
            notify_show_previews: true,
        }
    }

    fn fetch_user(&mut self, user_id: i64, hint_hash: i64) -> Result<Option<TlObject>, RpcError> {
        let hash = self.users.get(&user_id).map(|u| u.access_hash).unwrap_or(hint_hash);
        let req = obj("users.getUsers", vec![
            ("id", vec(vec![object(input_user(user_id, hash))])),
        ]);
        let res = {
            let c = self.client.as_mut().ok_or_else(|| RpcError::new(401, "尚未连接 Telegram"))?;
            // 单次短超时：用户资料补全失败不应重试并阻塞会话列表等其他请求。
            c.call_typed_timeout(&req, "Vector<User>", Duration::from_secs(5))?
        };
        if let TlValue::Vector(items) = res {
            if let Some(TlValue::Object(u)) = items.first() {
                let td = self.ingest_user(u).unwrap_or(Json::Null);
                emit(self.handle, Json::obj(vec![("@type", "updateUser".into()), ("user", td)]));
                return Ok(Some(u.clone()));
            }
        }
        Ok(None)
    }

    fn create_private_chat(&mut self, req: &Json) -> Result<Json, RpcError> {
        let user_id = j_i64(req, "user_id");
        if let Some(u) = self.users.get(&user_id).cloned() {
            let rec = self.chats.get(&user_id).cloned().unwrap_or_else(|| self.chat_from_user(&u.raw, false, 0, false));
            self.chats.insert(user_id, rec.clone());
            self.send_chat_update(&rec);
            return Ok(self.chat_json(&rec));
        }
        let Some(u) = self.fetch_user(user_id, 0)? else { return Err(RpcError::new(404, "用户不存在")) };
        let rec = self.chat_from_user(&u, false, 0, false);
        self.chats.insert(user_id, rec.clone());
        self.send_chat_update(&rec);
        Ok(self.chat_json(&rec))
    }

    fn get_user(&mut self, req: &Json) -> Result<Json, RpcError> {
        let user_id = j_i64(req, "user_id");
        if let Some(u) = self.users.get(&user_id).cloned() {
            return Ok(user_to_td(&u.raw, self.me_id));
        }
        if let Some(u) = self.fetch_user(user_id, 0)? {
            return Ok(user_to_td(&u, self.me_id));
        }
        Err(RpcError::new(404, "用户不存在"))
    }

    fn get_contacts(&mut self) -> Result<Json, RpcError> {
        let req = obj("contacts.getContacts", vec![("hash", long(0))]);
        let res = self.call(req)?;
        // contacts.Contacts.users 可能夹带非联系人用户（例如来自其他缓存），
        // 必须按 contacts 向量里的 user_id 过滤，否则联系人页会多出并不在通讯录里的会话。
        let contact_ids: HashSet<i64> = res
            .get_vec("contacts")
            .unwrap_or(&[])
            .iter()
            .filter_map(|v| match v {
                TlValue::Object(c) if ctor_is(c, "contact") => {
                    let id = c.get_i64("user_id");
                    (id > 0).then_some(id)
                }
                _ => None,
            })
            .collect();
        // 先缓存本次返回的全部用户，再合并 contacts 向量与用户自身的 contact 标记。
        // 部分账号的 contacts 向量会少列联系人，只按向量过滤会把真实联系人漏掉；
        // 同时不能把 users 里夹带的非联系人会话放进来。
        for v in res.get_vec("users").unwrap_or(&[]) {
            if let TlValue::Object(u) = v {
                if u.get_i64("id") > 0 {
                    self.ingest_user(u);
                }
            }
        }
        let missing: Vec<i64> = contact_ids
            .iter()
            .copied()
            .filter(|id| *id != self.me_id && !self.users.contains_key(id))
            .collect();
        for uid in missing {
            let _ = self.fetch_user(uid, 0);
        }
        let mut out_ids: Vec<i64> = Vec::new();
        let mut out_seen: HashSet<i64> = HashSet::new();
        for uid in contact_ids.iter().copied() {
            if uid != self.me_id && self.users.contains_key(&uid) && out_seen.insert(uid) {
                out_ids.push(uid);
            }
        }
        let mut flagged: Vec<i64> = self
            .users
            .values()
            .filter(|u| u.id > 0 && u.id != self.me_id && u.raw.get_bool("contact"))
            .map(|u| u.id)
            .collect();
        flagged.sort_unstable();
        for uid in flagged {
            if out_seen.insert(uid) {
                out_ids.push(uid);
            }
        }
        let mut users = Vec::new();
        let mut user_ids = Vec::new();
        for uid in out_ids {
            if let Some(rec) = self.users.get(&uid) {
                user_ids.push(Json::from(uid));
                users.push(user_to_td(&rec.raw, self.me_id));
            }
        }
        Ok(Json::obj(vec![
            ("@type", "users".into()),
            ("total_count", users.len().into()),
            ("user_ids", Json::Arr(user_ids)),
            ("users", Json::Arr(users)),
        ]))
    }

    fn get_chat_history(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let limit = req.get("limit").and_then(|v| v.as_i64()).unwrap_or(30).clamp(1, 100) as i32;
        let from_msg = j_i64(req, "from_message_id") as i32;
        let offset = req.get("offset").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        if let Some(sid) = Self::secret_id_from_chat_id(chat_id) {
            let hist = self.secret_history.get(&sid).cloned().unwrap_or_default();
            let total = hist.len() as i32;
            let mut filtered: Vec<Json> = hist.into_iter().filter(|m| {
                let id = m.get("id").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                from_msg <= 0 || id < from_msg
            }).collect();
            let end = if offset < 0 { filtered.len().saturating_sub((-offset) as usize) } else { filtered.len() };
            let start = end.saturating_sub(limit as usize);
            let mut page: Vec<Json> = filtered.drain(start..end).collect();
            page.reverse();
            return Ok(Json::obj(vec![
                ("@type", "messages".into()),
                ("total_count", total.into()),
                ("messages", Json::Arr(page)),
            ]));
        }
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在，请先加载会话列表"))?;
        let thread_id = req.get("thread_id").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        let req_tl = if thread_id > 0 {
            obj("messages.getReplies", vec![
                ("peer", object(peer)),
                ("msg_id", int(thread_id)),
                ("offset_id", int(if from_msg > 0 { from_msg } else { 0 })),
                ("offset_date", int(0)),
                ("add_offset", int(offset)),
                ("limit", int(limit)),
                ("max_id", int(0)),
                ("min_id", int(0)),
                ("hash", long(0)),
            ])
        } else {
            obj("messages.getHistory", vec![
                ("peer", object(peer)),
                // 首屏（from_msg <= 0）必须传 offset_id=0 才会返回最新消息；
                // 之前传 i32::MAX 会被服务端当成超出全部消息 ID 的游标，结果永远为空，
                // 只有之后新推送的消息才会出现在界面里。
                ("offset_id", int(if from_msg > 0 { from_msg } else { 0 })),
                ("offset_date", int(0)),
                ("add_offset", int(offset)),
                ("limit", int(limit)),
                ("max_id", int(0)),
                ("min_id", int(0)),
                ("hash", long(0)),
            ])
        };
        let res = self.call(req_tl)?;
        self.handle_common_result(&res);
        let mut out = Vec::new();
        for v in res.get_vec("messages").unwrap_or(&[]) {
            if let TlValue::Object(m) = v {
                let name = schema().ctor_name(m.ctor).unwrap_or("");
                if name == "message" || name == "messageService" {
                    out.push(self.ingest_tl_message(m, false));
                }
            }
        }
        let total = res.get_i32("count");
        Ok(Json::obj(vec![
            ("@type", "messages".into()),
            ("total_count", (if total > 0 { total } else { out.len() as i32 }).into()),
            ("messages", Json::Arr(out)),
        ]))
    }
}

fn tl_entities_from_td(list: Option<&[Json]>) -> Vec<TlValue> {
    let mut out = Vec::new();
    let Some(list) = list else { return out };
    for e in list {
        let offset = j_i32(e, "offset");
        let length = j_i32(e, "length");
        let typ = e.get("type");
        let Some(typ) = typ else { continue };
        let tname = typ.text_of("@type");
        let mut fields: Vec<(&str, TlValue)> = vec![("offset", int(offset)), ("length", int(length))];
        let ctor_name = match tname.as_str() {
            "textEntityTypeBold" => "messageEntityBold",
            "textEntityTypeItalic" => "messageEntityItalic",
            "textEntityTypeUnderline" => "messageEntityUnderline",
            "textEntityTypeStrikethrough" => "messageEntityStrike",
            "textEntityTypeSpoiler" => "messageEntitySpoiler",
            "textEntityTypeCode" => "messageEntityCode",
            "textEntityTypePre" => { fields.push(("language", string(typ.text_of("language")))); "messageEntityPre" }
            "textEntityTypePreCode" => { fields.push(("language", string(typ.text_of("language")))); "messageEntityPre" }
            "textEntityTypeUrl" => "messageEntityUrl",
            "textEntityTypeEmailAddress" => "messageEntityEmail",
            "textEntityTypeMention" => "messageEntityMention",
            "textEntityTypeHashtag" => "messageEntityHashtag",
            "textEntityTypeCashtag" => "messageEntityCashtag",
            "textEntityTypeBotCommand" => "messageEntityBotCommand",
            "textEntityTypePhoneNumber" => "messageEntityPhone",
            "textEntityTypeTextUrl" | "textEntityTypeUrlAuth" => { fields.push(("url", string(typ.text_of("url")))); "messageEntityTextUrl" }
            "textEntityTypeMentionName" => { fields.push(("user_id", long(typ.get("user_id").and_then(|v| v.as_i64()).unwrap_or(0)))); "messageEntityMentionName" }
            "textEntityTypeBlockQuote" => "messageEntityBlockquote",
            _ => continue,
        };
        out.push(object(obj(ctor_name, fields)));
    }
    out
}

impl NativeAccount {
    /// 频道 access_hash 过期、或此前只缓存到 min 频道时，messages.sendMessage 会返回
    /// CHANNEL_INVALID。重新拉取完整会话列表，用 getDialogs 返回的真实 channel 对象刷新
    /// 本地记录（保留置顶、未读、最近消息等界面字段）后再重试。
    fn refresh_channel_access_from_dialogs(&mut self) -> bool {
        let call = obj("messages.getDialogs", vec![
            ("offset_date", int(0)),
            ("offset_id", int(0)),
            ("offset_peer", object(input_peer_empty())),
            ("limit", int(200)),
            ("hash", long(0)),
        ]);
        match self.call(call) {
            Ok(res) => !ctor_is(&res, "messages.dialogsNotModified"),
            Err(e) => {
                self.debug_log(&format!("刷新频道 access_hash 失败：{} {}", e.code, e.message));
                false
            }
        }
    }

    fn send_message(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let is_channel = chat_id < -1_000_000_000_000;
        if is_channel {
            let missing_hash = self
                .chats
                .get(&chat_id)
                .map(|r| r.kind == 2 && r.access_hash == 0)
                .unwrap_or(false);
            if missing_hash {
                self.refresh_channel_access_from_dialogs();
            }
        }
        match self.send_message_once(req) {
            Ok(v) => Ok(v),
            Err(e) if is_channel && e.message.contains("CHANNEL_INVALID") => {
                self.debug_log(&format!(
                    "发送消息返回 CHANNEL_INVALID chat={chat_id}，刷新频道 access_hash 后重试"
                ));
                if self.refresh_channel_access_from_dialogs() {
                    self.send_message_once(req)
                } else {
                    Err(e)
                }
            }
            Err(e) => Err(e),
        }
    }

    fn send_message_once(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let content = req.get("input_message_content").or_else(|| req.get("content")).ok_or_else(|| RpcError::new(400, "缺少消息内容"))?;
        if let Some(sid) = Self::secret_id_from_chat_id(chat_id) {
            return self.send_secret_text(sid, content);
        }
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在，请先加载会话列表"))?;
        let ctype = content.text_of("@type");
        let thread_id = req.get("thread_id").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        if ctype != "inputMessageText" {
            return self.send_media_from_content(chat_id, peer, content, req.get("reply_to"), thread_id);
        }
        let text = content.get("text").map(|x| x.text_of("text")).unwrap_or_default();
        let entities = content.get("text").and_then(|x| x.get("entities")).and_then(|x| x.as_arr());
        let ents = tl_entities_from_td(entities);
        let mut fields: Vec<(&str, TlValue)> = vec![
            ("peer", object(peer.clone())),
            ("message", string(text.clone())),
            ("random_id", long(random_i64())),
        ];
        if !ents.is_empty() {
            fields.push(("entities", vec(ents)));
        }
        if let Some(reply) = req.get("reply_to") {
            let rname = reply.text_of("@type");
            if rname == "inputMessageReplyToMessage" || rname == "messageReplyToMessage" {
                let mid = j_i32(reply, "message_id");
                if mid > 0 {
                    let mut rf: Vec<(&str, TlValue)> = vec![("reply_to_msg_id", int(mid))];
                    if thread_id > 0 { rf.push(("top_msg_id", int(thread_id))); }
                    let r = obj("inputReplyToMessage", rf);
                    fields.push(("reply_to", object(r)));
                }
            }
        } else if thread_id > 0 {
            let r = obj("inputReplyToMessage", vec![
                ("reply_to_msg_id", int(thread_id)),
                ("top_msg_id", int(thread_id)),
            ]);
            fields.push(("reply_to", object(r)));
        }
        let mut request = obj("messages.sendMessage", fields);
        if chat_id < -1_000_000_000_000 {
            let rec = self.chats.get(&chat_id).unwrap().clone();
            for (k, v) in request.fields.iter_mut() {
                if k == "peer" {
                    *v = object(input_peer_channel(rec.inner_id, rec.access_hash));
                }
            }
        }
        let res = self.call(request)?;
        let mut sent: Option<TlObject> = None;
        if let Some(updates) = res.get_vec("updates") {
            for u in updates {
                if let TlValue::Object(uo) = u {
                    match schema().ctor_name(uo.ctor).unwrap_or("") {
                        "updateNewMessage" | "updateNewChannelMessage" | "updateEditMessage" => {
                            if let Some(m) = uo.get_obj("message") { sent = Some(m.clone()); }
                        }
                        _ => {}
                    }
                }
            }
        }
        if let Some(m) = sent {
            return Ok(self.ingest_tl_message(&m, true));
        }
        // 没有携带消息体时，返回本地合成消息
        let id = res.get_i32("id");
        if id > 0 {
            let rec = self.chats.get(&chat_id).cloned();
            let date = now_secs();
            let from = Json::obj(vec![("@type", "messageSenderUser".into()), ("user_id", self.me_id.into())]);
            let msg = Json::obj(vec![
                ("@type", "message".into()),
                ("id", id.into()),
                ("chat_id", chat_id.into()),
                ("sender_id", from),
                ("date", date.into()),
                ("is_outgoing", true.into()),
                ("content", Json::obj(vec![
                    ("@type", "messageText".into()),
                    ("text", Json::obj(vec![("@type", "formattedText".into()), ("text", text.into()), ("entities", Json::Arr(vec![]))])),
                ])),
            ]);
            if let Some(r) = rec {
                let mut r = r;
                r.last_message = Some(msg.clone());
                r.last_message_id = id;
                r.last_date = date;
                self.chats.insert(chat_id, r.clone());
                emit(self.handle, Json::obj(vec![("@type", "updateChatLastMessage".into()), ("chat_id", chat_id.into()), ("last_message", msg.clone()), ("positions", Json::Arr(vec![chat_position(0, date as i64, r.pinned)]))]));
            }
            return Ok(msg);
        }
        Err(RpcError::new(-1, "发送成功但未取到新消息 id"))
    }

    fn send_reaction(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let msg_id = j_i32(req, "message_id");
        if msg_id <= 0 {
            return Err(RpcError::new(400, "缺少消息编号"));
        }
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在，请先加载会话列表"))?;
        let emoji = req.get("emoji").map(|v| v.as_str().unwrap_or("").trim().to_string()).unwrap_or_default();
        let mut fields: Vec<(&str, TlValue)> = vec![
            ("peer", object(peer)),
            ("msg_id", int(msg_id)),
            ("add_to_recent", bool_val(true)),
        ];
        if !emoji.is_empty() {
            // 不传 reaction 字段即取消回应；传一个 reactionEmoji 即选中该表情。
            fields.push((
                "reaction",
                vec(std::vec![object(obj(
                    "reactionEmoji",
                    std::vec![("emoticon", string(emoji))],
                ))]),
            ));
        }
        let res = self.call(obj("messages.sendReaction", fields))?;
        // sendReaction 返回 Updates，其中通常带有 updateMessageReactions；
        // 主动处理一次，让本机消息立即刷新（同时不依赖后续补推）。
        self.process_tl_update(&res);
        Ok(empty_ok())
    }

    fn view_messages(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        if Self::secret_id_from_chat_id(chat_id).is_some() {
            return Ok(empty_ok());
        }
        let max_id = req.get("message_ids").and_then(|v| v.as_arr()).and_then(|a| a.iter().filter_map(|x| x.as_i64()).max()).unwrap_or(0) as i32;
        if max_id <= 0 { return Ok(empty_ok()); }
        let req_tl = if chat_id < -1_000_000_000_000 {
            let rec = self.chats.get(&chat_id).cloned().ok_or_else(|| RpcError::new(404, "会话不存在"))?;
            obj("channels.readHistory", vec![("channel", object(input_channel(rec.inner_id, rec.access_hash))), ("max_id", int(max_id))])
        } else {
            let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在"))?;
            obj("messages.readHistory", vec![("peer", object(peer)), ("max_id", int(max_id))])
        };
        let _ = self.call(req_tl);
        Ok(empty_ok())
    }

    fn get_callback_answer(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let msg_id = j_i32(req, "message_id");
        let payload = req.get("payload");
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        let mut fields: Vec<(&str, TlValue)> = vec![("peer", object(peer)), ("msg_id", int(msg_id))];
        let mut data_len = 0usize;
        let mut pname_log = "none".to_string();
        if let Some(p) = payload {
            let pname = p.text_of("@type");
            pname_log = pname.clone();
            if pname == "callbackQueryPayloadGame" {
                fields.push(("game", bool_val(true)));
            } else {
                let data = base64_decode(&p.text_of("data"));
                data_len = data.len();
                fields.push(("data", bytes(data)));
                if pname == "callbackQueryPayloadDataWithPassword" {
                    fields.push(("password", string(p.text_of("password"))));
                }
            }
        }
        self.debug_log(&format!(
            "callback answer send chat={chat_id} msg={msg_id} payload={pname_log} data_len={data_len}"
        ));
        let call = obj("messages.getBotCallbackAnswer", fields);
        match self.call(call) {
            Ok(res) => {
                self.debug_log(&format!(
                    "callback answer ok chat={chat_id} msg={msg_id} alert={} text_len={} url_len={}",
                    res.get_bool("alert"),
                    res.get_str("message").len(),
                    res.get_str("url").len()
                ));
                Ok(Json::obj(vec![
                    ("@type", "callbackQueryAnswer".into()),
                    ("text", res.get_str("message").into()),
                    ("show_alert", res.get_bool("alert").into()),
                    ("url", res.get_str("url").into()),
                ]))
            }
            Err(e) => {
                self.debug_log(&format!(
                    "callback answer err chat={chat_id} msg={msg_id} code={} message={}",
                    e.code, e.message
                ));
                Err(e)
            }
        }
    }

    fn build_push_token_call(&self, dev: &Json) -> Result<TlObject, RpcError> {
        let typ = dev.text_of("@type");
        let token = dev.text_of("token");
        if token.is_empty() {
            return Err(RpcError::new(400, "缺少推送 Token"));
        }
        if typ != "deviceTokenFirebaseCloudMessaging" {
            return Err(RpcError::new(400, "当前客户端仅支持 FCM 推送"));
        }
        let token_type = 2;
        Ok(obj("account.registerDevice", vec![
            ("token_type", int(token_type)),
            ("token", string(token)),
            ("app_sandbox", bool_val(false)),
            ("secret", bytes(Self::push_secret_bytes(dev))),
            ("other_uids", vec(Vec::<TlValue>::new())),
        ]))
    }

    fn push_secret_bytes(dev: &Json) -> Vec<u8> {
        let encrypt = dev.get("encrypt").and_then(|v| v.as_bool()).unwrap_or(false);
        if !encrypt { return Vec::new(); }
        let hex = dev.text_of("secret").trim().to_ascii_lowercase();
        if hex.len() != 512 { return Vec::new(); }
        let mut out = Vec::with_capacity(256);
        let bytes = hex.as_bytes();
        for i in (0..bytes.len()).step_by(2) {
            let hi = (bytes[i] as char).to_digit(16);
            let lo = (bytes[i + 1] as char).to_digit(16);
            match (hi, lo) {
                (Some(h), Some(l)) => out.push(((h << 4) | l) as u8),
                _ => return Vec::new(),
            }
        }
        out
    }

    fn register_device(&mut self, req: &Json) -> Result<Json, RpcError> {
        let dev = req.get("device_token").ok_or_else(|| RpcError::new(400, "缺少 device_token"))?;
        let call = self.build_push_token_call(dev)?;
        self.call(call)?;
        Ok(empty_ok())
    }

    fn unregister_device(&mut self, req: &Json) -> Result<Json, RpcError> {
        let dev = req.get("device_token").ok_or_else(|| RpcError::new(400, "缺少 device_token"))?;
        let token = dev.text_of("token");
        let typ = dev.text_of("@type");
        let token_type = if typ.starts_with("deviceTokenApplePush") { 1 } else { 2 };
        let call = obj("account.unregisterDevice", vec![
            ("token_type", int(token_type)),
            ("token", string(token)),
            ("other_uids", vec(Vec::<TlValue>::new())),
        ]);
        self.call(call)?;
        Ok(empty_ok())
    }

    fn get_active_sessions(&mut self) -> Result<Json, RpcError> {
        let call = obj("account.getAuthorizations", vec![]);
        let res = self.call(call)?;
        let mut sessions = Vec::new();
        let mut current_hash: i64 = 0;
        for v in res.get_vec("authorizations").unwrap_or(&[]) {
            if let TlValue::Object(a) = v {
                let is_current = a.get_bool("current");
                let hash = a.get_i64("hash");
                if is_current { current_hash = hash; }
                let ip = a.get_str("ip");
                let country = a.get_str("country");
                let region = a.get_str("region");
                let location = [country, region].into_iter().filter(|s| !s.is_empty()).collect::<Vec<_>>().join(" · ");
                let _ = &current_hash;
                sessions.push(Json::obj(vec![
                    ("@type", "session".into()),
                    ("id", hash.into()),
                    ("is_current", is_current.into()),
                    ("device_model", a.get_str("device_model").into()),
                    ("platform", a.get_str("platform").into()),
                    ("system_version", a.get_str("system_version").into()),
                    ("application_name", a.get_str("app_name").into()),
                    ("application_version", a.get_str("app_version").into()),
                    ("location", if location.is_empty() { ip.clone() } else { location }.into()),
                    ("ip_address", ip.into()),
                    ("last_active_date", a.get_i32("date_active").into()),
                    ("date_created", a.get_i32("date_created").into()),
                ]));
            }
        }
        let ttl = if res.has("authorization_ttl_days") { res.get_i32("authorization_ttl_days") } else { 180 };
        Ok(Json::obj(vec![
            ("@type", "sessions".into()),
            ("sessions", Json::Arr(sessions)),
            ("inactive_session_ttl_days", ttl.into()),
        ]))
    }

    fn set_inactive_session_ttl(&mut self, req: &Json) -> Result<Json, RpcError> {
        let days = req.get("inactive_session_ttl_days").and_then(|v| v.as_i64()).unwrap_or(180) as i32;
        let call = obj("account.setAuthorizationTTL", vec![("authorization_ttl_days", int(days))]);
        self.call(call)?;
        Ok(empty_ok())
    }

    fn terminate_session(&mut self, req: &Json) -> Result<Json, RpcError> {
        let hash = j_i64(req, "session_id");
        if hash != 0 {
            let call = obj("account.resetAuthorization", vec![("hash", long(hash))]);
            self.call(call)?;
        }
        Ok(empty_ok())
    }

    fn terminate_all_other_sessions(&mut self) -> Result<Json, RpcError> {
        let call = obj("account.getAuthorizations", vec![]);
        let res = self.call(call)?;
        let mut hashes = Vec::new();
        for v in res.get_vec("authorizations").unwrap_or(&[]) {
            if let TlValue::Object(a) = v {
                if !a.get_bool("current") { hashes.push(a.get_i64("hash")); }
            }
        }
        for h in hashes {
            let c = obj("account.resetAuthorization", vec![("hash", long(h))]);
            let _ = self.call(c);
        }
        Ok(empty_ok())
    }

    fn proxy_to_json(&self, e: &LocalProxyEntry) -> Json {
        Json::obj(vec![
            ("@type", "proxy".into()),
            ("id", e.id.into()),
            ("server", e.host.clone().into()),
            ("port", (e.port as i32).into()),
            ("type", Json::obj(vec![
                ("@type", "proxyTypeMtproto".into()),
                ("secret", e.secret_hex.clone().into()),
            ])),
            ("is_enabled", e.is_enabled.into()),
            ("last_used_date", e.last_used_date.into()),
        ])
    }

    fn parse_proxy_object(&self, proxy: &Json) -> Result<ProxyConfig, RpcError> {
        let server = proxy.text_of("server");
        let port = proxy.get("port").and_then(|v| v.as_i64()).unwrap_or(0);
        if port <= 0 || port > 65535 {
            return Err(RpcError::new(400, "代理端口无效"));
        }
        let secret = match proxy.get("type") {
            Some(t) => t.text_of("secret"),
            None => String::new(),
        };
        ProxyConfig::parse(&server, port as u16, &secret).map_err(|e| RpcError::new(400, &e))
    }

    fn trigger_proxy_reconnect(&mut self) -> Result<(), RpcError> {
        // 首次直连失败时 self.client 还是 None，必须从磁盘的已存会话恢复，
        // 否则自动代理/缓存代理切换会静默返回，界面永远停在“连接中”。
        let saved = match self.current_saved().or_else(|| SavedAuth::load(&self.auth_path())) {
            Some(s) => s,
            None => return Ok(()),
        };
        self.client = None;
        self.media_clients.clear();
        self.emit_conn("connectionStateConnecting");
        let timeout = if self.proxy.is_some() { Duration::from_secs(4) } else { Duration::from_secs(2) };
        match MtClient::reconnect(
            saved.dc_id,
            self.api_id,
            self.identity.clone(),
            &saved,
            self.proxy.as_ref(),
            timeout,
        ) {
            Ok(c) => {
                self.client = Some(c);
                self.load_secret_chats();
                self.load_secret_files();
                self.emit_conn("connectionStateReady");
                // 首启直连失败后由自动代理接管时，也必须补发授权就绪，
                // 否则界面会停在“连接中”，不会开始加载会话列表。
                self.emit_auth("authorizationStateReady");
                self.request_updates_sync();
                Ok(())
            }
            Err(e) => {
                self.emit_error_update(-1, &format!("通过代理连接 Telegram 失败：{e}"));
                self.emit_conn("connectionStateConnecting");
                Err(RpcError::new(-1, format!("通过代理连接 Telegram 失败：{e}")))
            }
        }
    }

    fn get_proxies(&self) -> Result<Json, RpcError> {
        let arr = self.proxies.iter().map(|e| self.proxy_to_json(e)).collect();
        Ok(Json::obj(vec![
            ("@type", "proxies".into()),
            ("proxies", Json::Arr(arr)),
        ]))
    }

    fn add_proxy(&mut self, req: &Json) -> Result<Json, RpcError> {
        let proxy_obj = req.get("proxy").ok_or_else(|| RpcError::new(400, "缺少 proxy 参数"))?;
        let cfg = self.parse_proxy_object(proxy_obj)?;
        let enable = req.get("enable").and_then(|v| v.as_bool()).unwrap_or(false);
        let now = now_secs();
        let existing = self.proxies.iter().position(|e| {
            e.host == cfg.host && e.port == cfg.port && e.secret_hex == cfg.secret_hex
        });
        let idx = match existing {
            Some(i) => i,
            None => {
                let id = self.next_proxy_id;
                self.next_proxy_id = self.next_proxy_id.saturating_add(1);
                self.proxies.push(LocalProxyEntry {
                    id,
                    host: cfg.host.clone(),
                    port: cfg.port,
                    secret_hex: cfg.secret_hex.clone(),
                    is_enabled: false,
                    last_used_date: 0,
                });
                self.proxies.len() - 1
            }
        };
        if enable {
            for (i, e) in self.proxies.iter_mut().enumerate() {
                e.is_enabled = i == idx;
            }
            self.proxies[idx].last_used_date = now;
            let same = self.same_proxy(&cfg);
            let has_client = self.client.is_some();
            self.proxy = Some(cfg);
            self.save_proxy();
            if !(same && has_client) {
                self.trigger_proxy_reconnect()?;
            }
        } else {
            self.save_proxy();
        }
        let entry = self.proxies[idx].clone();
        Ok(self.proxy_to_json(&entry))
    }

    fn same_proxy(&self, cfg: &ProxyConfig) -> bool {
        self.proxy.as_ref().map(|p| p.host == cfg.host && p.port == cfg.port && p.secret_hex == cfg.secret_hex).unwrap_or(false)
    }

    fn enable_proxy(&mut self, req: &Json) -> Result<Json, RpcError> {
        let id = req.get("proxy_id").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        let idx = self.proxies.iter().position(|e| e.id == id)
            .ok_or_else(|| RpcError::new(404, "代理不存在"))?;
        let cfg = {
            let e = &self.proxies[idx];
            ProxyConfig::parse(&e.host, e.port, &e.secret_hex).map_err(|err| RpcError::new(400, &err))?
        };
        let now = now_secs();
        for (i, e) in self.proxies.iter_mut().enumerate() {
            e.is_enabled = i == idx;
            if i == idx { e.last_used_date = now; }
        }
        let same = self.same_proxy(&cfg);
        let has_client = self.client.is_some();
        self.proxy = Some(cfg);
        self.save_proxy();
        if !(same && has_client) {
            self.trigger_proxy_reconnect()?;
        }
        Ok(empty_ok())
    }

    fn disable_proxy(&mut self) -> Result<Json, RpcError> {
        for e in self.proxies.iter_mut() {
            e.is_enabled = false;
        }
        let had = self.proxy.take().is_some();
        if had {
            self.save_proxy();
            let _ = self.trigger_proxy_reconnect();
        }
        Ok(empty_ok())
    }

    fn test_proxy(&mut self, req: &Json) -> Result<Json, RpcError> {
        let proxy_obj = req.get("proxy").ok_or_else(|| RpcError::new(400, "缺少 proxy 参数"))?;
        let cfg = self.parse_proxy_object(proxy_obj)?;
        let dc = req.get("dc_id").and_then(|v| v.as_i64()).unwrap_or(2) as i32;
        let secs = req.get("timeout").and_then(|v| v.as_f64()).unwrap_or(3.0).clamp(1.0, 20.0);
        match MtClient::connect(
            dc,
            self.api_id,
            self.identity.clone(),
            Some(&cfg),
            Duration::from_secs_f64(secs),
        ) {
            Ok((client, _saved)) => {
                drop(client);
                Ok(empty_ok())
            }
            Err(e) => Err(RpcError::new(400, format!("代理不可用：{e}"))),
        }
    }

    fn log_out(&mut self) -> Result<Json, RpcError> {
        if self.client.is_some() && self.me_id != 0 {
            let _ = self.call(obj("auth.logOut", vec![]));
        }
        let _ = fs::remove_file(self.auth_path());
        let _ = fs::remove_file(self.updates_state_path());
        self.client = None;
        self.me_id = 0;
        self.pending_me = None;
        self.users.clear();
        self.chats.clear();
        self.updates_pts = 0;
        self.updates_qts = 0;
        self.updates_date = 0;
        self.updates_seq = 0;
        self.channel_pts.clear();
        self.pending_channel_syncs.clear();
        self.need_updates_sync = false;
        self.emit_conn("connectionStateConnecting");
        self.emit_auth("authorizationStateWaitPhoneNumber");
        Ok(empty_ok())
    }
}

impl NativeAccount {
    fn set_name(&mut self, req: &Json) -> Result<Json, RpcError> {
        let first = req.text_of("first_name");
        let last = req.text_of("last_name");
        let call = obj("account.updateProfile", vec![("first_name", string(first)), ("last_name", string(last))]);
        let u = self.call(call)?;
        self.ingest_user(&u);
        if let Some(td) = self.users.get(&self.me_id).map(|r| user_to_td(&r.raw, self.me_id)) {
            emit(self.handle, Json::obj(vec![("@type", "updateUser".into()), ("user", td)]));
        }
        Ok(empty_ok())
    }

    fn set_bio(&mut self, req: &Json) -> Result<Json, RpcError> {
        let bio = req.text_of("bio");
        let call = obj("account.updateProfile", vec![("about", string(bio))]);
        let _ = self.call(call)?;
        Ok(empty_ok())
    }

    fn edit_message_text(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        if Self::secret_id_from_chat_id(chat_id).is_some() {
            return Err(RpcError::new(400, "私密聊天消息不支持编辑"));
        }
        let msg_id = j_i32(req, "message_id");
        let content = req.get("input_message_content").or_else(|| req.get("content")).ok_or_else(|| RpcError::new(400, "缺少消息内容"))?;
        let ft = content.get("text");
        let text = ft.map(|x| x.text_of("text")).unwrap_or_default();
        let ents = tl_entities_from_td(ft.and_then(|x| x.get("entities")).and_then(|x| x.as_arr()));
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        let mut fields: Vec<(&str, TlValue)> = vec![("peer", object(peer.clone())), ("id", int(msg_id)), ("message", string(text))];
        if !ents.is_empty() { fields.push(("entities", vec(ents.clone()))); }
        let res = if chat_id < -1_000_000_000_000 {
            let rec = self.chats.get(&chat_id).unwrap().clone();
            let mut cf: Vec<(&str, TlValue)> = vec![
                ("channel", object(input_channel(rec.inner_id, rec.access_hash))),
                ("id", int(msg_id)),
                ("message", string(fields.iter().find(|(k, _)| *k == "message").and_then(|(_, v)| match v { TlValue::Str(s) => Some(s.clone()), _ => None }).unwrap_or_default())),
            ];
            if !ents.is_empty() { cf.push(("entities", vec(ents))); }
            obj("messages.editMessage", cf)
        } else {
            obj("messages.editMessage", fields)
        };
        let _ = self.call(res)?;
        let edit_date = now_secs();
        emit(self.handle, Json::obj(vec![
            ("@type", "updateMessageContent".into()),
            ("chat_id", chat_id.into()),
            ("message_id", msg_id.into()),
            ("new_content", content.clone()),
        ]));
        emit(self.handle, Json::obj(vec![
            ("@type", "updateMessageEdited".into()),
            ("chat_id", chat_id.into()),
            ("message_id", msg_id.into()),
            ("edit_date", edit_date.into()),
            ("reply_markup", Json::Null),
        ]));
        Ok(Json::obj(vec![("@type", "message".into()), ("id", msg_id.into()), ("chat_id", chat_id.into()), ("content", content.clone()), ("edit_date", edit_date.into())]))
    }

    fn delete_messages(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let mut ids: Vec<TlValue> = j_arr(req, "message_ids").iter().filter_map(|x| x.as_i64()).map(|i| int(i as i32)).collect();
        if ids.is_empty() { return Ok(empty_ok()); }
        if let Some(sid) = Self::secret_id_from_chat_id(chat_id) {
            let remove_ids: Vec<i64> = j_arr(req, "message_ids").iter().filter_map(|x| x.as_i64()).collect();
            if let Some(h) = self.secret_history.get_mut(&sid) {
                h.retain(|m| !remove_ids.contains(&m.get("id").and_then(|v| v.as_i64()).unwrap_or(0)));
            }
            self.save_secret_history();
            if let Some(rec) = self.chats.get_mut(&chat_id) {
                let last = self.secret_history.get(&sid).and_then(|h| h.last()).cloned();
                rec.last_message = last.clone();
                rec.last_message_id = last.as_ref().and_then(|m| m.get("id").and_then(|v| v.as_i64())).unwrap_or(0) as i32;
            }
            emit(self.handle, Json::obj(vec![
                ("@type", "updateDeleteMessages".into()),
                ("chat_id", chat_id.into()),
                ("message_ids", req.get("message_ids").cloned().unwrap_or(Json::Arr(vec![]))),
                ("is_permanent", true.into()),
                ("from_cache", false.into()),
            ]));
            return Ok(empty_ok());
        }
        let revoke = req.get("revoke").and_then(|v| v.as_bool()).unwrap_or(true);
        let call = if chat_id < -1_000_000_000_000 && revoke {
            let rec = self.chats.get(&chat_id).cloned().ok_or_else(|| RpcError::new(404, "会话不存在"))?;
            obj("channels.deleteMessages", vec![("channel", object(input_channel(rec.inner_id, rec.access_hash))), ("id", vec(ids))])
        } else {
            // 频道「仅删除本地」不能调用 channels.deleteMessages（会变成对所有人删除），
            // 需要走 messages.deleteMessages 且不带 revoke。
            obj("messages.deleteMessages", vec![("revoke", bool_val(revoke)), ("id", vec(ids))])
        };
        let res = self.call(call)?;
        if !revoke {
            let remove_ids: Vec<i32> = j_arr(req, "message_ids").iter().filter_map(|x| x.as_i64()).map(|i| i as i32).collect();
            for mid in remove_ids {
                self.message_cache.remove(&(chat_id, mid));
            }
        }
        emit(self.handle, Json::obj(vec![("@type", "updateDeleteMessages".into()), ("chat_id", chat_id.into()), ("message_ids", req.get("message_ids").cloned().unwrap_or(Json::Arr(vec![]))), ("is_permanent", true.into()), ("from_cache", false.into())]));
        Ok(empty_ok())
    }

    fn pin_message(&mut self, req: &Json, pin: bool) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let msg_id = j_i32(req, "message_id");
        if let Some(sid) = Self::secret_id_from_chat_id(chat_id) {
            if let Some(h) = self.secret_history.get_mut(&sid) {
                for m in h.iter_mut() {
                    if m.get("id").and_then(|v| v.as_i64()).unwrap_or(0) == msg_id as i64 {
                        m.set("is_pinned", pin.into());
                    } else if pin {
                        m.set("is_pinned", false.into());
                    }
                }
            }
            self.save_secret_history();
            emit(self.handle, Json::obj(vec![
                ("@type", "updateMessageIsPinned".into()),
                ("chat_id", chat_id.into()),
                ("message_id", msg_id.into()),
                ("is_pinned", pin.into()),
            ]));
            return Ok(empty_ok());
        }
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        let call = obj(if pin { "messages.updatePinnedMessage" } else { "messages.unpinAllMessages" }, if pin {
            vec![("peer", object(peer)), ("id", int(msg_id))]
        } else {
            vec![("peer", object(peer))]
        });
        let _ = self.call(call)?;
        emit(self.handle, Json::obj(vec![
            ("@type", "updateMessageIsPinned".into()),
            ("chat_id", chat_id.into()),
            ("message_id", msg_id.into()),
            ("is_pinned", pin.into()),
        ]));
        Ok(empty_ok())
    }

    fn toggle_unread(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let flag = req.get("is_marked_as_unread").and_then(|v| v.as_bool()).unwrap_or(false);
        if Self::secret_id_from_chat_id(chat_id).is_some() {
            if let Some(r) = self.chats.get_mut(&chat_id) { r.marked_unread = flag; }
            emit(self.handle, Json::obj(vec![
                ("@type", "updateChatIsMarkedAsUnread".into()),
                ("chat_id", chat_id.into()),
                ("is_marked_as_unread", flag.into()),
            ]));
            return Ok(empty_ok());
        }
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        let dialog_peer = object(obj("inputDialogPeer", vec![("peer", object(peer))]));
        let call = obj("messages.markDialogUnread", vec![("unread", bool_val(flag)), ("peer", dialog_peer)]);
        let _ = self.call(call);
        if let Some(r) = self.chats.get_mut(&chat_id) { r.marked_unread = flag; }
        emit(self.handle, Json::obj(vec![
            ("@type", "updateChatIsMarkedAsUnread".into()),
            ("chat_id", chat_id.into()),
            ("is_marked_as_unread", flag.into()),
        ]));
        Ok(empty_ok())
    }

    fn toggle_pin_chat(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let pinned = req.get("is_pinned").and_then(|v| v.as_bool()).unwrap_or(false);
        if Self::secret_id_from_chat_id(chat_id).is_some() {
            if let Some(r) = self.chats.get_mut(&chat_id) { r.pinned = pinned; }
            if let Some(r) = self.chats.get(&chat_id).cloned() {
                emit(self.handle, Json::obj(vec![
                    ("@type", "updateChatPosition".into()),
                    ("chat_id", chat_id.into()),
                    ("position", chat_position(LIST_MAIN, r.order, r.pinned)),
                ]));
            }
            return Ok(empty_ok());
        }
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        let call = obj("messages.toggleDialogPin", vec![("pinned", bool_val(pinned)), ("peer", object(obj("inputDialogPeer", vec![("peer", object(peer))])))]);
        let _ = self.call(call)?;
        if let Some(r) = self.chats.get_mut(&chat_id) { r.pinned = pinned; }
        if let Some(r) = self.chats.get(&chat_id).cloned() {
            emit(self.handle, Json::obj(vec![
                ("@type", "updateChatPosition".into()),
                ("chat_id", chat_id.into()),
                ("position", chat_position(LIST_MAIN, r.order, r.pinned)),
            ]));
        }
        Ok(empty_ok())
    }

    fn join_chat_impl(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let rec = self
            .chats
            .get(&chat_id)
            .cloned()
            .ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        if rec.kind != 2 || rec.is_member {
            return Ok(self.chat_json(&rec));
        }
        let call = obj(
            "channels.joinChannel",
            vec![("channel", object(input_channel(rec.inner_id, rec.access_hash)))],
        );
        match self.call(call) {
            Ok(res) => {
                self.handle_common_result(&res);
                self.process_tl_update(&res);
                if let Some(r) = self.chats.get_mut(&chat_id) {
                    r.is_member = true;
                }
                if let Some(r) = self.chats.get(&chat_id).cloned() {
                    self.send_chat_update(&r);
                    Ok(self.chat_json(&r))
                } else {
                    Ok(empty_ok())
                }
            }
            Err(e) if e.message.contains("USER_ALREADY_PARTICIPANT") => {
                if let Some(r) = self.chats.get_mut(&chat_id) {
                    r.is_member = true;
                }
                if let Some(r) = self.chats.get(&chat_id).cloned() {
                    self.send_chat_update(&r);
                    Ok(self.chat_json(&r))
                } else {
                    Ok(empty_ok())
                }
            }
            Err(e) => Err(e),
        }
    }

    fn leave_chat(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let rec = self.chats.get(&chat_id).cloned().ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        if rec.kind == 3 {
            let sid = rec.inner_id as i32;
            let _ = self.call(obj("messages.discardEncryption", vec![
                ("chat_id", int(sid)),
                ("delete_history", bool_val(true)),
            ]));
            self.chats.remove(&chat_id);
            self.secret_chats.remove(&sid);
            self.secret_history.remove(&sid);
            self.secret_sent.remove(&sid);
            self.save_secret_chats();
            self.save_secret_history();
            return Ok(empty_ok());
        }
        let call = if rec.kind == 2 {
            obj("channels.leaveChannel", vec![("channel", object(input_channel(rec.inner_id, rec.access_hash)))])
        } else {
            obj("messages.deleteChatUser", vec![("chat_id", long(rec.inner_id)), ("user_id", object(input_user_self()))])
        };
        let _ = self.call(call)?;
        self.chats.remove(&chat_id);
        Ok(empty_ok())
    }

    fn delete_chat_history(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        if let Some(sid) = Self::secret_id_from_chat_id(chat_id) {
            self.secret_history.remove(&sid);
            self.save_secret_history();
            if let Some(r) = self.chats.get_mut(&chat_id) { r.last_message = None; r.last_message_id = 0; }
            return Ok(empty_ok());
        }
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        let call = obj("messages.deleteHistory", vec![("peer", object(peer)), ("max_id", int(0))]);
        let _ = self.call(call)?;
        if let Some(r) = self.chats.get_mut(&chat_id) { r.last_message = None; r.last_message_id = 0; }
        Ok(empty_ok())
    }

    fn forward_messages(&mut self, req: &Json) -> Result<Json, RpcError> {
        let from_chat = j_i64(req, "chat_id");
        let to_chat = j_i64(req, "to_chat_id");
        let from_peer = self.peer_for_chat(from_chat).ok_or_else(|| RpcError::new(404, "源会话不存在"))?;
        let to_peer = self.peer_for_chat(to_chat).ok_or_else(|| RpcError::new(404, "目标会话不存在"))?;
        let ids: Vec<TlValue> = j_arr(req, "message_ids").iter().filter_map(|x| x.as_i64()).map(|i| int(i as i32)).collect();
        let call = obj("messages.forwardMessages", vec![
            ("from_peer", object(from_peer)),
            ("id", vec(ids)),
            ("random_id", vec(vec![long(random_i64()), long(random_i64()), long(random_i64())])),
            ("to_peer", object(to_peer)),
        ]);
        let _ = self.call(call);
        Ok(Json::obj(vec![("@type", "messages".into()), ("total_count", 0.into()), ("messages", Json::Arr(vec![]))]))
    }

    fn search_chat_messages(&mut self, _req: &Json) -> Result<Json, RpcError> {
        Ok(Json::obj(vec![("@type", "foundMessages".into()), ("total_count", 0.into()), ("messages", Json::Arr(vec![])), ("next_offset", "".into())]))
    }
    fn get_supergroup_members(&mut self, _req: &Json) -> Result<Json, RpcError> {
        Ok(Json::obj(vec![("@type", "chatMembers".into()), ("total_count", 0.into()), ("members", Json::Arr(vec![]))]))
    }
    fn get_group_full_info(&mut self, _req: &Json) -> Result<Json, RpcError> {
        Ok(Json::obj(vec![("@type", "supergroupFullInfo".into()), ("description", "".into()), ("member_count", 0.into())]))
    }
    fn search_public_chat(&mut self, _req: &Json) -> Result<Json, RpcError> {
        Err(RpcError::new(404, "公开频道搜索尚未迁移到自研协议层"))
    }
    fn check_invite(&mut self, _req: &Json) -> Result<Json, RpcError> {
        Err(RpcError::new(404, "邀请链接检查尚未迁移到自研协议层"))
    }
    fn join_invite(&mut self, _req: &Json) -> Result<Json, RpcError> {
        Err(RpcError::new(404, "通过邀请链接加入尚未迁移到自研协议层"))
    }
    fn create_invite(&mut self, _req: &Json) -> Result<Json, RpcError> {
        Err(RpcError::new(404, "创建邀请链接尚未迁移到自研协议层"))
    }
    fn add_chat_member(&mut self, _req: &Json) -> Result<Json, RpcError> {
        Err(RpcError::new(404, "添加群成员尚未迁移到自研协议层"))
    }
    fn set_chat_title(&mut self, _req: &Json) -> Result<Json, RpcError> {
        Err(RpcError::new(404, "修改会话标题尚未迁移到自研协议层"))
    }
    fn set_chat_description(&mut self, _req: &Json) -> Result<Json, RpcError> {
        Err(RpcError::new(404, "修改会话描述尚未迁移到自研协议层"))
    }
    fn set_chat_mute(&mut self, _req: &Json) -> Result<Json, RpcError> {
        Ok(empty_ok())
    }
    fn storage_category(name: &str) -> &'static str {
        let ext = name.rsplit('.').next().unwrap_or("").to_ascii_lowercase();
        match ext.as_str() {
            "mp4" | "webm" | "mkv" | "mov" | "avi" | "m4v" | "3gp" => "video",
            "jpg" | "jpeg" | "png" | "webp" | "gif" | "bmp" | "heic" => "image",
            "ogg" | "oga" => "voice",
            "mp3" | "m4a" | "aac" | "flac" | "wav" | "opus" => "audio",
            _ => "document",
        }
    }

    fn storage_type_td(cat: &str) -> &'static str {
        match cat {
            "video" => "fileTypeVideo",
            "image" => "fileTypePhoto",
            "voice" => "fileTypeVoiceNote",
            "audio" => "fileTypeAudio",
            _ => "fileTypeDocument",
        }
    }

    fn storage_stats(&self) -> Json {
        let dir = self.account_dir.join("files");
        let cats = ["video", "document", "voice", "audio", "image"];
        let mut sizes: HashMap<&str, i64> = HashMap::new();
        let mut counts: HashMap<&str, i64> = HashMap::new();
        let mut total = 0i64;
        let mut total_count = 0i64;
        if let Ok(rd) = fs::read_dir(&dir) {
            for ent in rd.flatten() {
                let Ok(md) = ent.metadata() else { continue };
                if !md.is_file() { continue; }
                let name = ent.file_name().to_string_lossy().to_string();
                let cat = Self::storage_category(&name);
                let sz = md.len() as i64;
                *sizes.entry(cat).or_insert(0) += sz;
                *counts.entry(cat).or_insert(0) += 1;
                total += sz;
                total_count += 1;
            }
        }
        let by_type: Vec<Json> = cats.iter().filter_map(|cat| {
            let sz = *sizes.get(cat).unwrap_or(&0);
            if sz <= 0 { return None; }
            Some(Json::obj(vec![
                ("file_type", Json::obj(vec![("@type", Self::storage_type_td(cat).into())])),
                ("size", sz.into()),
                ("count", (*counts.get(cat).unwrap_or(&0)).into()),
            ]))
        }).collect();
        let by_chat = if total > 0 {
            vec![Json::obj(vec![
                ("chat_id", 0.into()),
                ("size", total.into()),
                ("count", total_count.into()),
                ("by_file_type", Json::Arr(by_type)),
            ])]
        } else { vec![] };
        Json::obj(vec![
            ("@type", "storageStatistics".into()),
            ("size", total.into()),
            ("count", total_count.into()),
            ("by_chat", Json::Arr(by_chat)),
        ])
    }

    fn optimize_storage(&mut self, req: &Json) -> Result<Json, RpcError> {
        let mut wanted: HashSet<&'static str> = HashSet::new();
        if let Some(types) = req.get("file_types").and_then(|v| v.as_arr()) {
            for t in types {
                let name = t.text_of("@type");
                let cat = match name.as_str() {
                    "fileTypeVideo" | "fileTypeVideoNote" | "fileTypeAnimation" | "fileTypeVideoStory" => Some("video"),
                    "fileTypeDocument" => Some("document"),
                    "fileTypeVoiceNote" => Some("voice"),
                    "fileTypeAudio" | "fileTypeNotificationSound" => Some("audio"),
                    "fileTypePhoto" | "fileTypeProfilePhoto" | "fileTypeSticker" | "fileTypeThumbnail" | "fileTypeWallpaper" => Some("image"),
                    _ => None,
                };
                if let Some(c) = cat { wanted.insert(c); }
            }
        }
        let dir = self.account_dir.join("files");
        let mut freed = 0i64;
        let mut deleted = 0i64;
        if let Ok(rd) = fs::read_dir(&dir) {
            for ent in rd.flatten() {
                let Ok(md) = ent.metadata() else { continue };
                if !md.is_file() { continue; }
                let name = ent.file_name().to_string_lossy().to_string();
                let cat = Self::storage_category(&name);
                if !wanted.is_empty() && !wanted.contains(cat) { continue; }
                if fs::remove_file(ent.path()).is_ok() {
                    freed += md.len() as i64;
                    deleted += 1;
                }
            }
        }
        Ok(Json::obj(vec![
            ("@type", "storageStatistics".into()),
            ("size", freed.into()),
            ("count", deleted.into()),
            ("by_chat", Json::Arr(vec![])),
        ]))
    }
}


fn bare_hash(link: &str) -> String {
    let s = link.trim().trim_end_matches('/');
    let tail = s.rsplit('/').next().unwrap_or(s);
    tail.trim_start_matches('+').to_string()
}

impl NativeAccount {
    fn fetch_chats_tl(&mut self, ids: Vec<i64>) -> Result<(), RpcError> {
        let mut basic = Vec::new();
        let mut channels = Vec::new();
        for id in ids {
            if id < -1_000_000_000_000 {
                let inner = -id - 1_000_000_000_000;
                let hash = self.chats.get(&id).map(|c| c.access_hash).unwrap_or(0);
                channels.push(object(input_channel(inner, hash)));
            } else {
                basic.push(long(-id));
            }
        }
        if !basic.is_empty() {
            let call = obj("messages.getChats", vec![("id", vec(basic))]);
            let res = self.call(call)?;
            self.handle_common_result(&res);
        }
        if !channels.is_empty() {
            let call = obj("channels.getChannels", vec![("id", vec(channels))]);
            let res = self.call(call)?;
            self.handle_common_result(&res);
        }
        Ok(())
    }

    fn get_basic_group(&mut self, req: &Json) -> Result<Json, RpcError> {
        let gid = j_i64(req, "basic_group_id");
        let chat_id = -gid;
        if !self.chats.contains_key(&chat_id) { self.fetch_chats_tl(vec![chat_id])?; }
        let rec = self.chats.get(&chat_id).cloned().ok_or_else(|| RpcError::new(404, "群组不存在"))?;
        let status = if rec.raw.get_bool("deactivated") || !rec.is_member {
            Json::obj(vec![("@type", "chatMemberStatusLeft".into())])
        } else {
            Json::obj(vec![("@type", "chatMemberStatusMember".into())])
        };
        Ok(Json::obj(vec![
            ("@type", "basicGroup".into()),
            ("id", gid.into()),
            ("title", rec.title.clone().into()),
            ("member_count", rec.raw.get_i32("participants_count").into()),
            ("status", status),
            ("is_active", true.into()),
            ("is_marked_as_unread", false.into()),
            ("is_blocked", false.into()),
            ("can_be_deleted_only_for_self", true.into()),
            ("can_be_deleted_for_all_users", true.into()),
            ("can_get_added_reactions", false.into()),
            ("can_get_statistics", false.into()),
            ("can_get_members", true.into()),
            ("can_set_sticker_set", false.into()),
            ("can_set_location", false.into()),
            ("can_get_invite_link", true.into()),
            ("can_manage", false.into()),
            ("description", "".into()),
            ("invite_link", Json::Null),
            ("upgrade_required", false.into()),
            ("available_reactions", Json::Null),
            ("profile_accent_color_id", (-1i64).into()),
            ("accent_color_id", (-1i64).into()),
        ]))
    }

    fn get_supergroup(&mut self, req: &Json) -> Result<Json, RpcError> {
        let sid = j_i64(req, "supergroup_id");
        let chat_id = -1_000_000_000_000i64 - sid;
        if !self.chats.contains_key(&chat_id) { self.fetch_chats_tl(vec![chat_id])?; }
        let rec = self.chats.get(&chat_id).cloned().ok_or_else(|| RpcError::new(404, "群组不存在"))?;
        let status = if !rec.is_member {
            Json::obj(vec![("@type", "chatMemberStatusLeft".into())])
        } else {
            Json::obj(vec![("@type", "chatMemberStatusMember".into())])
        };
        Ok(Json::obj(vec![
            ("@type", "supergroup".into()),
            ("id", sid.into()),
            ("usernames", Json::obj(vec![("@type", "usernames".into()), ("active_usernames", Json::Arr(vec![])), ("disabled_usernames", Json::Arr(vec![])), ("editable_username", rec.raw.get_str("username").into())])),
            ("date", now_secs().into()),
            ("status", status),
            ("member_count", rec.raw.get_i32("participants_count").into()),
            ("has_linked_chat", false.into()),
            ("has_location", false.into()),
            ("sign_messages", false.into()),
            ("join_to_send_messages", false.into()),
            ("join_by_request", false.into()),
            ("is_slow_mode_enabled", false.into()),
            ("is_channel", rec.is_channel.into()),
            ("is_broadcast_group", false.into()),
            ("is_forum", rec.raw.get_bool("forum").into()),
            ("is_verified", rec.raw.get_bool("verified").into()),
            ("is_scam", rec.raw.get_bool("scam").into()),
            ("is_fake", rec.raw.get_bool("fake").into()),
            ("restriction_reason", "".into()),
            ("available_reactions", Json::Null),
        ]))
    }

    fn chat_full_objects(&mut self, res: &TlObject) -> (Option<TlObject>, Option<TlObject>) {
        let full = res.get_obj("full_chat").cloned();
        let chat = res.get_vec("chats").and_then(|v| v.iter().find_map(|x| match x { TlValue::Object(o) if ctor_is(o, "channel") || ctor_is(o, "chat") => Some(o.clone()), _ => None }));
        (full, chat)
    }

    fn exported_link(full: &TlObject, chat: Option<&TlObject>) -> Option<String> {
        let ex = full.get_obj("exported_invite").or_else(|| chat.and_then(|c| c.get_obj("exported_invite")))?;
        let name = schema().ctor_name(ex.ctor).unwrap_or("");
        if name == "chatInviteExported" || name == "chatInvitePublicJoinRequests" {
            let l = ex.get_str("link");
            if !l.is_empty() { return Some(l); }
        }
        None
    }

    fn get_basic_group_full_info(&mut self, req: &Json) -> Result<Json, RpcError> {
        let gid = j_i64(req, "basic_group_id");
        let call = obj("messages.getFullChat", vec![("chat_id", long(gid))]);
        let res = self.call(call)?;
        self.handle_common_result(&res);
        let (full, chat) = self.chat_full_objects(&res);
        let full = full.ok_or_else(|| RpcError::new(404, "未取到群组资料"))?;
        let mut members = Vec::new();
        if let Some(part) = full.get_obj("participants") {
            for p in part.get_vec("participants").unwrap_or(&[]) {
                if let TlValue::Object(po) = p {
                    let uid = po.get_i64("user_id");
                    if uid <= 0 { continue; }
                    members.push(Json::obj(vec![
                        ("@type", "chatMember".into()),
                        ("member_id", Json::obj(vec![("@type", "messageSenderUser".into()), ("user_id", uid.into())])),
                        ("inviter_user_id", 0.into()),
                        ("joined_chat_date", 0.into()),
                        ("status", Json::obj(vec![("@type", "chatMemberStatusMember".into())])),
                        ("bot_info", Json::Null),
                    ]));
                }
            }
        }
        let link = Self::exported_link(&full, chat.as_ref());
        Ok(Json::obj(vec![
            ("@type", "basicGroupFullInfo".into()),
            ("description", full.get_str("about").into()),
            ("members", Json::Arr(members)),
            ("can_set_sticker_set", false.into()),
            ("sticker_set_id", "0".into()),
            ("invite_link", link.map(|l| Json::obj(vec![("@type", "chatInviteLink".into()), ("invite_link", l.into()), ("name", "".into()), ("creator_user_id", self.me_id.into()), ("date", 0.into()), ("is_primary", true.into()), ("is_revoked", false.into()), ("is_permanent", true.into()), ("member_limit", 0.into()), ("pending_join_request_count", 0.into()), ("subscription_period", 0.into()), ("subscription_price", 0.into())])).unwrap_or(Json::Null)),
        ]))
    }

    fn get_supergroup_full_info(&mut self, req: &Json) -> Result<Json, RpcError> {
        let sid = j_i64(req, "supergroup_id");
        let chat_id = -1_000_000_000_000i64 - sid;
        let hash = self.chats.get(&chat_id).map(|c| c.access_hash).unwrap_or(0);
        let call = obj("channels.getFullChannel", vec![("channel", object(input_channel(sid, hash)))]);
        let res = self.call(call)?;
        self.handle_common_result(&res);
        let (full, chat) = self.chat_full_objects(&res);
        let full = full.ok_or_else(|| RpcError::new(404, "未取到频道资料"))?;
        let link = Self::exported_link(&full, chat.as_ref());
        Ok(Json::obj(vec![
            ("@type", "supergroupFullInfo".into()),
            ("description", full.get_str("about").into()),
            ("member_count", full.get_i32("participants_count").into()),
            ("administrator_count", full.get_i32("admins_count").into()),
            ("restricted_count", full.get_i32("kicked_count").into()),
            ("banned_count", full.get_i32("banned_count").into()),
            ("linked_chat_id", 0.into()),
            ("can_get_members", true.into()),
            ("can_set_username", false.into()),
            ("can_set_sticker_set", false.into()),
            ("can_set_location", false.into()),
            ("can_view_statistics", false.into()),
            ("is_all_history_available", true.into()),
            ("sticker_set_id", "0".into()),
            ("location", Json::Null),
            ("invite_link", link.map(|l| Json::obj(vec![("@type", "chatInviteLink".into()), ("invite_link", l.into()), ("name", "".into()), ("creator_user_id", self.me_id.into()), ("date", 0.into()), ("is_primary", true.into()), ("is_revoked", false.into()), ("is_permanent", true.into()), ("member_limit", 0.into()), ("pending_join_request_count", 0.into()), ("subscription_period", 0.into()), ("subscription_price", 0.into())])).unwrap_or(Json::Null)),
            ("slow_mode_delay", 0.into()),
            ("slow_mode_delay_expires_in", 0.0.into()),
            ("can_get_message_thread", false.into()),
            ("has_pinned_stories", false.into()),
            ("my_boost_count", 0.into()),
            ("unrestrict_boost_count", 0.into()),
        ]))
    }

    fn get_supergroup_members_impl(&mut self, req: &Json) -> Result<Json, RpcError> {
        let sid = j_i64(req, "supergroup_id");
        let offset = j_i32(req, "offset");
        let limit = req.get("limit").and_then(|v| v.as_i64()).unwrap_or(50).clamp(1, 200) as i32;
        let chat_id = -1_000_000_000_000i64 - sid;
        let hash = self.chats.get(&chat_id).map(|c| c.access_hash).unwrap_or(0);
        let call = obj("channels.getParticipants", vec![
            ("channel", object(input_channel(sid, hash))),
            ("filter", object(obj("channelParticipantsRecent", vec![]))),
            ("offset", int(offset)),
            ("limit", int(limit)),
            ("hash", long(0)),
        ]);
        let res = self.call(call)?;
        self.handle_common_result(&res);
        let mut members = Vec::new();
        for p in res.get_vec("participants").unwrap_or(&[]) {
            if let TlValue::Object(po) = p {
                let uid = po.get_i64("user_id");
                if uid <= 0 { continue; }
                members.push(Json::obj(vec![
                    ("@type", "chatMember".into()),
                    ("member_id", Json::obj(vec![("@type", "messageSenderUser".into()), ("user_id", uid.into())])),
                    ("inviter_user_id", 0.into()),
                    ("joined_chat_date", 0.into()),
                    ("status", Json::obj(vec![("@type", "chatMemberStatusMember".into())])),
                    ("bot_info", Json::Null),
                ]));
            }
        }
        let total = res.get_i32("count");
        let users: Vec<Json> = res
            .get_vec("users")
            .unwrap_or(&[])
            .iter()
            .filter_map(|v| match v {
                TlValue::Object(u) => Some(user_to_td(u, self.me_id)),
                _ => None,
            })
            .collect();
        Ok(Json::obj(vec![
            ("@type", "chatMembers".into()),
            ("total_count", (if total > 0 { total } else { members.len() as i32 }).into()),
            ("members", Json::Arr(members)),
            ("users", Json::Arr(users)),
        ]))
    }

    fn import_contacts(&mut self, req: &Json) -> Result<Json, RpcError> {
        let mut contacts = Vec::new();
        for c in j_arr(req, "contacts") {
            let phone = c.text_of("phone_number");
            let first = c.text_of("first_name");
            let last = c.text_of("last_name");
            contacts.push(object(obj("inputPhoneContact", vec![
                ("client_id", long(random_i64())),
                ("phone", string(phone)),
                ("first_name", string(first)),
                ("last_name", string(last)),
            ])));
        }
        let call = obj("contacts.importContacts", vec![("contacts", vec(contacts))]);
        let res = self.call(call)?;
        let mut user_ids = Vec::new();
        for v in res.get_vec("imported").unwrap_or(&[]) {
            if let TlValue::Object(o) = v {
                let uid = o.get_i64("user_id");
                if uid > 0 { user_ids.push(Json::from(uid)); }
            }
        }
        self.handle_common_result(&res);
        // 重新拉取联系人补全用户缓存
        let _ = self.get_contacts();
        Ok(Json::obj(vec![
            ("@type", "importedContacts".into()),
            ("user_ids", Json::Arr(user_ids)),
        ]))
    }

    fn remove_contacts(&mut self, req: &Json) -> Result<Json, RpcError> {
        let mut ids = Vec::new();
        for v in j_arr(req, "user_ids") {
            if let Some(uid) = v.as_i64() {
                let hash = self.users.get(&uid).map(|u| u.access_hash).unwrap_or(0);
                ids.push(object(input_user(uid, hash)));
            }
        }
        if !ids.is_empty() {
            let call = obj("contacts.deleteContacts", vec![("id", vec(ids))]);
            let _ = self.call(call);
        }
        Ok(empty_ok())
    }

    fn add_chat_to_list(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let archived = req.get("chat_list").map(|l| l.text_of("@type") == "chatListArchive").unwrap_or(false);
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        let folder_peer = obj("inputFolderPeer", vec![("peer", object(peer)), ("folder_id", int(if archived { 1 } else { 0 }))]);
        let call = obj("folders.editPeerFolders", vec![("folder_peers", vec(vec![object(folder_peer)]))]);
        let _ = self.call(call);
        if let Some(r) = self.chats.get_mut(&chat_id) {
            r.archived = archived;
            let rec = r.clone();
            self.send_chat_update(&rec);
            emit(self.handle, Json::obj(vec![
                ("@type", if archived { "updateChatRemovedFromList".into() } else { "updateChatAddedToList".into() }),
                ("chat_id", chat_id.into()),
                ("chat_list", Json::obj(vec![("@type", "chatListMain".into())])),
            ]));
            emit(self.handle, Json::obj(vec![
                ("@type", if archived { "updateChatAddedToList".into() } else { "updateChatRemovedFromList".into() }),
                ("chat_id", chat_id.into()),
                ("chat_list", Json::obj(vec![("@type", "chatListArchive".into())])),
            ]));
        }
        Ok(empty_ok())
    }

    fn create_new_supergroup(&mut self, req: &Json) -> Result<Json, RpcError> {
        let title = req.text_of("title");
        let is_channel = req.get("is_channel").and_then(|v| v.as_bool()).unwrap_or(false);
        let about = req.text_of("description");
        let mut fields: Vec<(&str, TlValue)> = vec![("title", string(title)), ("about", string(about))];
        if is_channel {
            fields.push(("broadcast", bool_val(true)));
        } else {
            fields.push(("megagroup", bool_val(true)));
            if req.get("is_forum").and_then(|v| v.as_bool()).unwrap_or(false) {
                fields.push(("forum", bool_val(true)));
            }
        }
        let call = obj("channels.createChannel", fields);
        let res = self.call(call)?;
        self.handle_common_result(&res);
        let mut created: Option<i64> = None;
        for v in res.get_vec("chats").unwrap_or(&[]) {
            if let TlValue::Object(c) = v {
                if ctor_is(c, "channel") {
                    let id = -1_000_000_000_000i64 - c.get_i64("id");
                    created = Some(id);
                }
            }
        }
        let chat_id = created.ok_or_else(|| RpcError::new(-1, "创建成功但未返回频道"))?;
        let rec = self.chats.get(&chat_id).cloned().ok_or_else(|| RpcError::new(-1, "创建成功但未缓存频道"))?;
        self.send_chat_update(&rec);
        Ok(self.chat_json(&rec))
    }

    fn get_privacy_rules(&mut self, req: &Json) -> Result<Json, RpcError> {
        let setting = req.get("setting").map(|s| s.text_of("@type")).unwrap_or_default();
        let key = match setting.as_str() {
            "userPrivacySettingShowStatus" => "inputPrivacyKeyStatusTimestamp",
            "userPrivacySettingShowProfilePhoto" => "inputPrivacyKeyProfilePhoto",
            "userPrivacySettingShowPhoneNumber" => "inputPrivacyKeyPhoneNumber",
            "userPrivacySettingAllowChatInvites" => "inputPrivacyKeyChatInvite",
            "userPrivacySettingAllowCalls" => "inputPrivacyKeyPhoneCall",
            "userPrivacySettingAllowPeerToPeerCalls" => "inputPrivacyKeyPhoneP2P",
            "userPrivacySettingAllowFindingByPhoneNumber" => "inputPrivacyKeyAddedByPhone",
            "userPrivacySettingShowLinkInForwardedMessages" => "inputPrivacyKeyForwards",
            "userPrivacySettingAllowVoiceMessages" => "inputPrivacyKeyVoiceMessages",
            "userPrivacySettingShowBio" => "inputPrivacyKeyAbout",
            "userPrivacySettingShowBirthday" => "inputPrivacyKeyBirthday",
            _ => "inputPrivacyKeyStatusTimestamp",
        };
        let call = obj("account.getPrivacy", vec![("key", object(obj(key, vec![])))]);
        let res = self.call(call)?;
        let mut rules = Vec::new();
        for v in res.get_vec("rules").unwrap_or(&[]) {
            if let TlValue::Object(o) = v {
                let td = match schema().ctor_name(o.ctor).unwrap_or("") {
                    "privacyValueAllowAll" => Json::obj(vec![("@type", "userPrivacySettingRuleAllowAll".into())]),
                    "privacyValueAllowContacts" => Json::obj(vec![("@type", "userPrivacySettingRuleAllowContacts".into())]),
                    "privacyValueDisallowAll" => Json::obj(vec![("@type", "userPrivacySettingRuleRestrictAll".into())]),
                    "privacyValueDisallowContacts" => Json::obj(vec![("@type", "userPrivacySettingRuleRestrictContacts".into())]),
                    "privacyValueAllowUsers" => Json::obj(vec![("@type", "userPrivacySettingRuleAllowUsers".into()), ("user_ids", Json::Arr(o.get_vec("users").map(|v| v.iter().filter_map(|x| match x { TlValue::Long(i) => Some(Json::from(*i)), TlValue::Int(i) => Some(Json::from(*i as i64)), _ => None }).collect()).unwrap_or_default()))]),
                    "privacyValueDisallowUsers" => Json::obj(vec![("@type", "userPrivacySettingRuleRestrictUsers".into()), ("user_ids", Json::Arr(o.get_vec("users").map(|v| v.iter().filter_map(|x| match x { TlValue::Long(i) => Some(Json::from(*i)), TlValue::Int(i) => Some(Json::from(*i as i64)), _ => None }).collect()).unwrap_or_default()))]),
                    _ => continue,
                };
                rules.push(td);
            }
        }
        Ok(Json::obj(vec![
            ("@type", "userPrivacySettingRules".into()),
            ("rules", Json::Arr(rules)),
        ]))
    }

    fn set_privacy_rules(&mut self, req: &Json) -> Result<Json, RpcError> {
        let setting = req.get("setting").map(|s| s.text_of("@type")).unwrap_or_default();
        let key = match setting.as_str() {
            "userPrivacySettingShowStatus" => "inputPrivacyKeyStatusTimestamp",
            "userPrivacySettingShowProfilePhoto" => "inputPrivacyKeyProfilePhoto",
            "userPrivacySettingShowPhoneNumber" => "inputPrivacyKeyPhoneNumber",
            "userPrivacySettingAllowChatInvites" => "inputPrivacyKeyChatInvite",
            "userPrivacySettingAllowCalls" => "inputPrivacyKeyPhoneCall",
            "userPrivacySettingAllowPeerToPeerCalls" => "inputPrivacyKeyPhoneP2P",
            "userPrivacySettingAllowFindingByPhoneNumber" => "inputPrivacyKeyAddedByPhone",
            "userPrivacySettingShowLinkInForwardedMessages" => "inputPrivacyKeyForwards",
            "userPrivacySettingAllowVoiceMessages" => "inputPrivacyKeyVoiceMessages",
            "userPrivacySettingShowBio" => "inputPrivacyKeyAbout",
            "userPrivacySettingShowBirthday" => "inputPrivacyKeyBirthday",
            _ => "inputPrivacyKeyStatusTimestamp",
        };
        let mut rules = Vec::new();
        if let Some(list) = req.get("rules").and_then(|r| r.get("rules")).and_then(|r| r.as_arr()) {
            for r in list {
                let t = r.text_of("@type");
                let ctor = match t.as_str() {
                    "userPrivacySettingRuleAllowAll" => "inputPrivacyValueAllowAll",
                    "userPrivacySettingRuleAllowContacts" => "inputPrivacyValueAllowContacts",
                    "userPrivacySettingRuleRestrictAll" => "inputPrivacyValueDisallowAll",
                    "userPrivacySettingRuleRestrictContacts" => "inputPrivacyValueDisallowContacts",
                    _ => continue,
                };
                rules.push(object(obj(ctor, vec![])));
            }
        }
        let call = obj("account.setPrivacy", vec![
            ("key", object(obj(key, vec![]))),
            ("rules", vec(rules)),
        ]);
        let _ = self.call(call)?;
        Ok(empty_ok())
    }

    fn search_call_messages(&mut self, req: &Json) -> Result<Json, RpcError> {
        let limit = req.get("limit").and_then(|v| v.as_i64()).unwrap_or(40).clamp(1, 100) as i32;
        let missed = req.get("only_missed").and_then(|v| v.as_bool()).unwrap_or(false);
        let offset_text = req.text_of("offset");
        // TDLib 语义的 offset 游标：空串表示从头刷新，其余为本地排序后列表的索引。
        if offset_text.is_empty() || !self.call_cache_loaded {
            self.reload_call_cache()?;
        }
        let mut filtered: Vec<&Json> = self
            .call_cache
            .iter()
            .filter(|m| !missed || call_json_is_missed(m))
            .collect();
        let total = filtered.len() as i32;
        let start = offset_text.parse::<usize>().unwrap_or(0).min(filtered.len());
        let end = (start + limit as usize).min(filtered.len());
        let page = filtered.drain(start..end).cloned().collect::<Vec<_>>();
        let next = if end < total as usize { end.to_string() } else { String::new() };
        Ok(Json::obj(vec![
            ("@type", "foundMessages".into()),
            ("total_count", total.into()),
            ("messages", Json::Arr(page)),
            ("next_offset", next.into()),
        ]))
    }

    /// 拉取最近通话：优先尝试服务端全局搜索；若服务端拒绝通话过滤条件
    /// （常见错误 INPUT_FILTER_INVALID），改为逐个私聊调用 messages.search
    /// 并汇总到本地缓存。这样旧服务器或受限账号也能看到通话记录。
    fn reload_call_cache(&mut self) -> Result<(), RpcError> {
        self.call_cache.clear();
        let mut dialog_ids: Vec<(i64, i64)> = self
            .chats
            .values()
            .filter(|c| c.kind == 0 && c.access_hash != 0)
            .map(|c| (c.id, c.last_date as i64))
            .collect();
        dialog_ids.sort_by(|a, b| b.1.cmp(&a.1));
        dialog_ids.truncate(60);

        let mut seen = HashSet::new();
        // 先把已经加载到本地的通话消息收进来，避免遗漏最近浏览过的会话。
        for ((chat_id, _), m) in self.message_cache.iter() {
            let jm = message_to_td(m, self.me_id);
            if !is_call_json(&jm) {
                continue;
            }
            let mid = jm.get("id").and_then(|v| v.as_i64()).unwrap_or(0);
            if mid != 0 && seen.insert((*chat_id, mid as i32)) {
                self.call_cache.push(jm);
            }
        }

        let filter = obj("inputMessagesFilterPhoneCalls", vec![("missed", bool_val(false))]);
        for (chat_id, _) in dialog_ids {
            let Some(peer) = self.peer_for_chat(chat_id) else { continue };
            let call = obj("messages.search", vec![
                ("peer", object(peer)),
                ("q", string("")),
                ("filter", object(filter.clone())),
                ("min_date", int(0)),
                ("max_date", int(0)),
                ("offset_id", int(0)),
                ("add_offset", int(0)),
                ("limit", int(20)),
                ("max_id", int(0)),
                ("min_id", int(0)),
                ("hash", long(0)),
            ]);
            let Ok(res) = self.call(call) else { continue };
            for v in res.get_vec("messages").unwrap_or(&[]) {
                if let TlValue::Object(m) = v {
                    if !ctor_is(m, "message") && !ctor_is(m, "messageService") {
                        continue;
                    }
                    let jm = self.ingest_tl_message(m, false);
                    if !is_call_json(&jm) {
                        continue;
                    }
                    let mid = jm.get("id").and_then(|x| x.as_i64()).unwrap_or(0);
                    if mid != 0 && seen.insert((chat_id, mid as i32)) {
                        self.call_cache.push(jm);
                    }
                }
            }
        }
        self.call_cache.sort_by(|a, b| {
            let da = a.get("date").and_then(|v| v.as_i64()).unwrap_or(0);
            let db = b.get("date").and_then(|v| v.as_i64()).unwrap_or(0);
            db.cmp(&da)
        });
        self.call_cache_loaded = true;
        Ok(())
    }

    fn search_public_tag(&mut self, req: &Json) -> Result<Json, RpcError> {
        let tag = req.text_of("tag");
        let limit = req.get("limit").and_then(|v| v.as_i64()).unwrap_or(30);
        let copy = Json::obj(vec![
            ("query", tag.into()),
            ("limit", limit.into()),
            ("offset", 0.into()),
            ("chat_id", 0.into()),
        ]);
        self.search_messages(&copy)
    }

    fn emit_speech_result(&mut self, chat_id: i64, msg_id: i32, result: Json) {
        let Some(m) = self.message_cache.get(&(chat_id, msg_id)).cloned() else { return; };
        let jm = message_to_td(&m, self.me_id);
        let mut content = match jm.get("content") { Some(c) => c.clone(), None => return };
        if content.text_of("@type") != "messageVoiceNote" { return; }
        let mut vn = content.get("voice_note").cloned().unwrap_or_else(|| Json::obj(vec![("@type", "voiceNote".into())]));
        vn.set("speech_recognition_result", result);
        content.set("voice_note", vn);
        emit(self.handle, Json::obj(vec![
            ("@type", "updateMessageContent".into()),
            ("chat_id", chat_id.into()),
            ("message_id", msg_id.into()),
            ("new_content", content),
        ]));
    }

    fn recognize_speech(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let msg_id = j_i32(req, "message_id");
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        let call = obj("messages.transcribeAudio", vec![("peer", object(peer)), ("msg_id", int(msg_id))]);
        let res = self.call(call)?;
        let pending = res.get_bool("pending");
        let text = res.get_str("text");
        let result = if pending {
            Json::obj(vec![("@type", "speechRecognitionResultPending".into()), ("partial_text", text.into())])
        } else {
            Json::obj(vec![("@type", "speechRecognitionResultText".into()), ("text", text.into())])
        };
        self.emit_speech_result(chat_id, msg_id, result);
        Ok(empty_ok())
    }

    fn search_messages(&mut self, req: &Json) -> Result<Json, RpcError> {
        let q = req.text_of("query");
        let limit = req.get("limit").and_then(|v| v.as_i64()).unwrap_or(30).clamp(1, 100) as i32;
        let offset = j_i32(req, "offset");
        let chat_id = req.get("chat_id").and_then(|v| v.as_i64()).unwrap_or(0);
        let filter_name = req.get("filter").map(|f| f.text_of("@type")).unwrap_or_default();
        let filter_ctor = match filter_name.as_str() {
            "searchMessagesFilterPhotos" | "searchMessagesFilterPhoto" => "inputMessagesFilterPhotos",
            "searchMessagesFilterVideo" => "inputMessagesFilterVideo",
            "searchMessagesFilterDocument" => "inputMessagesFilterDocument",
            "searchMessagesFilterUrl" => "inputMessagesFilterUrl",
            "searchMessagesFilterVoiceNote" => "inputMessagesFilterVoice",
            "searchMessagesFilterAudio" | "searchMessagesFilterMusic" => "inputMessagesFilterMusic",
            "searchMessagesFilterPinned" => "inputMessagesFilterPinned",
            _ => "inputMessagesFilterEmpty",
        };
        let call = if chat_id != 0 {
            let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在"))?;
            obj("messages.search", vec![
                ("peer", object(peer)),
                ("q", string(q)),
                ("filter", object(obj(filter_ctor, vec![]))),
                ("min_date", int(0)),
                ("max_date", int(0)),
                ("offset_id", int(0)),
                ("add_offset", int(offset)),
                ("limit", int(limit)),
                ("max_id", int(0)),
                ("min_id", int(0)),
                ("hash", long(0)),
            ])
        } else {
            obj("messages.searchGlobal", vec![
                ("q", string(q)),
                ("filter", object(obj(filter_ctor, vec![]))),
                ("min_date", int(0)),
                ("max_date", int(0)),
                ("offset_rate", int(0)),
                ("offset_peer", object(input_peer_empty())),
                ("offset_id", int(0)),
                ("limit", int(limit)),
            ])
        };
        let res = self.call(call)?;
        self.handle_common_result(&res);
        let mut msgs = Vec::new();
        for v in res.get_vec("messages").unwrap_or(&[]) {
            if let TlValue::Object(m) = v {
                if ctor_is(m, "message") || ctor_is(m, "messageService") {
                    msgs.push(self.ingest_tl_message(m, false));
                }
            }
        }
        let total = res.get_i32("count");
        Ok(Json::obj(vec![
            ("@type", "foundMessages".into()),
            ("total_count", (if total > 0 { total } else { msgs.len() as i32 }).into()),
            ("messages", Json::Arr(msgs)),
            ("next_offset", Json::Null),
        ]))
    }
}

impl NativeAccount {
    fn chat_id_from_invite(link: &str, hash: &str, res: &TlObject) -> Option<i64> {
        if let Some(chat) = res.get_obj("chat") {
            return Some(match schema().ctor_name(chat.ctor).unwrap_or("") {
                "channel" => -1_000_000_000_000i64 - chat.get_i64("id"),
                "chat" => -chat.get_i64("id"),
                _ => chat.get_i64("id"),
            });
        }
        let _ = (link, hash);
        None
    }

    fn check_invite_impl(&mut self, req: &Json) -> Result<Json, RpcError> {
        let link = req.text_of("invite_link");
        let hash = bare_hash(&link);
        let call = obj("messages.checkChatInvite", vec![("hash", string(hash.clone()))]);
        let res = self.call(call)?;
        self.handle_common_result(&res);
        let name = schema().ctor_name(res.ctor).unwrap_or("");
        let chat_obj = res.get_obj("chat");
        let title = res.get_str("title");
        let count = res.get_i32("participants_count");
        let is_channel = res.get_bool("channel") || res.get_bool("broadcast");
        let already = chat_obj.is_some();
        let chat_id = chat_obj.map(|c| if ctor_is(c, "channel") { -1_000_000_000_000i64 - c.get_i64("id") } else if ctor_is(c, "chat") { -c.get_i64("id") } else { c.get_i64("id") }).unwrap_or(0);
        if let Some(c) = chat_obj {
            if ctor_is(c, "channel") { self.ingest_channel(c, None); } else if ctor_is(c, "chat") { self.ingest_basic_chat(c); }
        }
        Ok(Json::obj(vec![
            ("@type", "chatInviteLinkInfo".into()),
            ("chat_id", chat_id.into()),
            ("accessible_for", 0.into()),
            ("title", title.into()),
            ("photo", Json::Null),
            ("member_count", count.into()),
            ("type", if is_channel { "inviteLinkChatTypeChannel".into() } else if res.get_bool("megagroup") { "inviteLinkChatTypeSupergroup".into() } else { "inviteLinkChatTypeBasicGroup".into() }),
            ("requires_approval", res.get_bool("request_needed").into()),
            ("creates_join_request", res.get_bool("request_needed").into()),
            ("is_public", false.into()),
            ("is_owned_by_current_user", false.into()),
            ("verification_status", Json::Null),
        ]))
    }

    fn join_invite_impl(&mut self, req: &Json) -> Result<Json, RpcError> {
        let link = req.text_of("invite_link");
        let hash = bare_hash(&link);
        let call = obj("messages.importChatInvite", vec![("hash", string(hash))]);
        let res = self.call(call)?;
        self.handle_common_result(&res);
        let mut new_chat_id = 0i64;
        for v in res.get_vec("chats").unwrap_or(&[]) {
            if let TlValue::Object(c) = v {
                if ctor_is(c, "channel") {
                    new_chat_id = -1_000_000_000_000i64 - c.get_i64("id");
                    if let Some(r) = self.chats.get(&new_chat_id).cloned() { self.send_chat_update(&r); }
                } else if ctor_is(c, "chat") {
                    new_chat_id = -c.get_i64("id");
                    if let Some(r) = self.chats.get(&new_chat_id).cloned() { self.send_chat_update(&r); }
                }
            }
        }
        if new_chat_id == 0 {
            return Ok(Json::obj(vec![("@type", "chatJoinResultRequestSent".into())]));
        }
        Ok(Json::obj(vec![
            ("@type", "chatJoinResultSuccess".into()),
            ("chat_id", new_chat_id.into()),
        ]))
    }

    fn exported_invite_json(&self, link: &str) -> Json {
        Json::obj(vec![
            ("@type", "chatInviteLink".into()),
            ("invite_link", link.into()),
            ("name", "".into()),
            ("creator_user_id", self.me_id.into()),
            ("date", now_secs().into()),
            ("is_primary", false.into()),
            ("is_revoked", false.into()),
            ("is_permanent", true.into()),
            ("member_limit", 0.into()),
            ("pending_join_request_count", 0.into()),
            ("subscription_period", 0.into()),
            ("subscription_price", 0.into()),
        ])
    }

    fn create_invite_impl(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        let mut fields: Vec<(&str, TlValue)> = vec![("peer", object(peer))];
        let name = req.text_of("name");
        if !name.is_empty() { fields.push(("title", string(name))); }
        if let Some(limit) = req.get("member_limit").and_then(|v| v.as_i64()) {
            if limit > 0 { fields.push(("usage_limit", int(limit as i32))); }
        }
        let call = obj("messages.exportChatInvite", fields);
        let res = self.call(call)?;
        let link = res.get_str("link");
        if link.is_empty() { return Err(RpcError::new(-1, "未返回邀请链接")); }
        Ok(self.exported_invite_json(&link))
    }

    fn add_chat_member_impl(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let user_id = j_i64(req, "user_id");
        let hash = self.users.get(&user_id).map(|u| u.access_hash).unwrap_or(0);
        let rec = self.chats.get(&chat_id).cloned().ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        let (call, is_channel) = if rec.kind == 2 {
            (obj("channels.inviteToChannel", vec![("channel", object(input_channel(rec.inner_id, rec.access_hash))), ("users", vec(vec![object(input_user(user_id, hash))]))]), true)
        } else {
            (obj("messages.addChatUser", vec![("chat_id", long(rec.inner_id)), ("user_id", object(input_user(user_id, hash))), ("fwd_limit", int(0))]), false)
        };
        let res = self.call(call)?;
        if is_channel {
            for v in res.get_vec("missing_invitees").unwrap_or(&[]) {
                if let TlValue::Object(u) = v { let _ = u; }
            }
        }
        let _ = res;
        Ok(empty_ok())
    }

    fn set_chat_title_impl(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let title = req.text_of("title");
        let rec = self.chats.get(&chat_id).cloned().ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        let call = if rec.kind == 2 {
            obj("channels.editTitle", vec![("channel", object(input_channel(rec.inner_id, rec.access_hash))), ("title", string(title.clone()))])
        } else if rec.kind == 1 {
            obj("messages.editChatTitle", vec![("chat_id", long(rec.inner_id)), ("title", string(title.clone()))])
        } else {
            return Err(RpcError::new(400, "私聊不能修改标题"));
        };
        let _ = self.call(call)?;
        if let Some(r) = self.chats.get_mut(&chat_id) {
            r.title = title;
            let rec = r.clone();
            emit(self.handle, Json::obj(vec![("@type", "updateChatTitle".into()), ("chat_id", chat_id.into()), ("title", rec.title.into())]));
        }
        Ok(empty_ok())
    }

    fn set_chat_description_impl(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let about = req.text_of("description");
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        let call = obj("messages.editChatAbout", vec![("peer", object(peer)), ("about", string(about))]);
        let _ = self.call(call)?;
        Ok(empty_ok())
    }

    fn update_chat_notify_settings_call(
        &mut self,
        chat_id: i64,
        until: i32,
        show: Option<bool>,
    ) -> Result<(), RpcError> {
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        let mut ns_fields: Vec<(&str, TlValue)> = vec![("mute_until", int(until))];
        if let Some(v) = show { ns_fields.push(("show_previews", bool_val(v))); }
        let notify_peer = obj("inputNotifyPeer", vec![("peer", object(peer))]);
        let call = obj("account.updateNotifySettings", vec![
            ("peer", object(notify_peer)),
            ("settings", object(obj("inputPeerNotifySettings", ns_fields))),
        ]);
        self.call(call)?;
        Ok(())
    }

    fn set_chat_mute_impl(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let settings = req.get("notification_settings");
        let mute_for = settings.and_then(|s| s.get("mute_for")).and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        let until = if mute_for > 0 { now_secs().saturating_add(mute_for) } else { 0 };
        let show = settings.and_then(|s| s.get("show_preview")).and_then(|v| v.as_bool());
        let is_channel = chat_id < -1_000_000_000_000;
        if is_channel {
            let missing_hash = self
                .chats
                .get(&chat_id)
                .map(|r| r.kind == 2 && r.access_hash == 0)
                .unwrap_or(false);
            if missing_hash {
                self.refresh_channel_access_from_dialogs();
            }
        }
        match self.update_chat_notify_settings_call(chat_id, until, show) {
            Ok(()) => {}
            Err(e) if is_channel && e.message.contains("CHANNEL_INVALID") => {
                self.debug_log(&format!(
                    "设置免打扰返回 CHANNEL_INVALID chat={chat_id}，刷新频道 access_hash 后重试"
                ));
                if self.refresh_channel_access_from_dialogs() {
                    self.update_chat_notify_settings_call(chat_id, until, show)?;
                } else {
                    return Err(e);
                }
            }
            Err(e) => return Err(e),
        }
        let show_preview_value = show.unwrap_or_else(|| {
            self.chats.get(&chat_id).map(|c| c.notify_show_previews).unwrap_or(true)
        });
        if let Some(r) = self.chats.get_mut(&chat_id) {
            r.muted_until = until;
            r.notify_show_previews = show_preview_value;
        }
        if let Some(r) = self.chats.get(&chat_id).cloned() {
            let mute_for = if r.muted_until > 0 { (r.muted_until - now_secs()).max(0) } else { 0 };
            emit(self.handle, Json::obj(vec![
                ("@type", "updateChatNotificationSettings".into()),
                ("chat_id", chat_id.into()),
                ("notification_settings", Json::obj(vec![
                    ("@type", "chatNotificationSettings".into()),
                    ("use_default_mute_for", false.into()),
                    ("mute_for", mute_for.into()),
                    ("use_default_sound", false.into()),
                    ("sound_id", 0.into()),
                    ("use_default_show_preview", false.into()),
                    ("show_preview", r.notify_show_previews.into()),
                    ("use_default_disable_pinned_message_notifications", true.into()),
                    ("disable_pinned_message_notifications", false.into()),
                    ("use_default_disable_mention_notifications", true.into()),
                    ("disable_mention_notifications", false.into()),
                ])),
            ]));
        }
        Ok(empty_ok())
    }

    fn forward_messages_impl(&mut self, req: &Json) -> Result<Json, RpcError> {
        let from_chat = j_i64(req, "chat_id");
        let to_chat = j_i64(req, "to_chat_id");
        let from_peer = self.peer_for_chat(from_chat).ok_or_else(|| RpcError::new(404, "源会话不存在"))?;
        let to_peer = self.peer_for_chat(to_chat).ok_or_else(|| RpcError::new(404, "目标会话不存在"))?;
        let mut ids = Vec::new();
        let mut rids = Vec::new();
        for v in j_arr(req, "message_ids") {
            if let Some(id) = v.as_i64() {
                ids.push(int(id as i32));
                rids.push(long(random_i64()));
            }
        }
        if ids.is_empty() { return Ok(Json::obj(vec![("@type", "messages".into()), ("total_count", 0.into()), ("messages", Json::Arr(vec![]))])); }
        let call = obj("messages.forwardMessages", vec![
            ("from_peer", object(from_peer)),
            ("id", vec(ids)),
            ("random_id", vec(rids)),
            ("to_peer", object(to_peer)),
        ]);
        let res = self.call(call)?;
        self.handle_common_result(&res);
        let mut out = Vec::new();
        if let Some(updates) = res.get_vec("updates") {
            for u in updates {
                if let TlValue::Object(uo) = u {
                    if let Some(m) = uo.get_obj("message") {
                        out.push(self.ingest_tl_message(m, true));
                    }
                }
            }
        }
        Ok(Json::obj(vec![
            ("@type", "messages".into()),
            ("total_count", out.len().into()),
            ("messages", Json::Arr(out)),
        ]))
    }
}

fn ext_for_mime(mime: &str, file_name: &str) -> String {
    let lower = file_name.to_ascii_lowercase();
    if let Some(pos) = lower.rfind('.') {
        let e = &lower[pos..];
        if e.len() >= 2 && e.len() <= 6 && e.chars().skip(1).all(|c| c.is_ascii_alphanumeric()) { return e.to_string(); }
    }
    match mime {
        "image/jpeg" => ".jpg", "image/png" => ".png", "image/webp" => ".webp", "image/gif" => ".gif",
        "video/mp4" => ".mp4", "video/webm" => ".webm", "audio/ogg" => ".ogg", "audio/mpeg" => ".mp3",
        "audio/mp4" | "audio/m4a" => ".m4a", "application/pdf" => ".pdf", _ => ".bin",
    }.to_string()
}

impl NativeAccount {
    fn file_path_for(&self, id: i64, ext: &str) -> PathBuf {
        self.account_dir.join("files").join(format!("{id}{ext}"))
    }

    fn file_index_path(&self) -> PathBuf {
        self.account_dir.join("file_locations.json")
    }

    /// 把消息/贴纸里拿到的文件位置写入内存，并标记需要落盘。
    /// 同一文件在后续消息里会带更新的 file_reference，必须覆盖旧位置，
    /// 否则旧引用过期后贴纸、图片会在下载时报 FILE_REFERENCE_EXPIRED。
    fn put_file_loc(&mut self, id: i64, info: FileLoc) {
        if self.files.get(&id).map(|f| f.decrypt.is_some()).unwrap_or(false) {
            return;
        }
        self.files.insert(id, info);
        self.files_dirty = true;
    }

    /// 冷启动先展示本地缓存消息时，原生层还没有收到任何历史消息；
    /// 把文件位置索引持久化后，缓存里的贴纸/图片/文档才能立刻下载，
    /// 不必等后台同步历史把位置重新注册一遍。
    fn load_file_index(&mut self) {
        let Ok(text) = fs::read_to_string(self.file_index_path()) else { return };
        let Ok(doc) = parse_json(&text) else { return };
        for e in doc.get("files").and_then(|v| v.as_arr()).unwrap_or(&[]) {
            let fid = e.get("id").and_then(|v| v.as_i64()).unwrap_or(0);
            if fid == 0 { continue; }
            let raw = base64_decode(&e.text_of("location"));
            if raw.is_empty() { continue; }
            let Ok(location) = deserialize_object(&raw) else { continue };
            let path = PathBuf::from(e.text_of("path"));
            if path.as_os_str().is_empty() { continue; }
            let size = e.get("size").and_then(|v| v.as_i64()).unwrap_or(0);
            let kind = e.get("kind").and_then(|v| v.as_i64()).unwrap_or(1) as i32;
            let dc_id = e.get("dc_id").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
            self.files.insert(fid, FileLoc { location, size, path, kind, decrypt: None, dc_id });
        }
    }

    fn flush_file_index(&mut self) {
        if !self.files_dirty { return; }
        let mut arr = Vec::new();
        for (fid, info) in &self.files {
            // 私密文件密钥、头像文件不写入索引：头像失败时会走资料接口重新解析。
            if info.decrypt.is_some() || self.profile_files.contains(fid) { continue; }
            let Ok(raw) = serialize_tl(&info.location) else { continue };
            arr.push(Json::obj(vec![
                ("id", (*fid).into()),
                ("location", base64_encode(&raw).into()),
                ("size", info.size.into()),
                ("path", info.path.to_string_lossy().to_string().into()),
                ("kind", info.kind.into()),
                ("dc_id", info.dc_id.into()),
            ]));
        }
        let doc = Json::obj(vec![
            ("@type", "fileLocations".into()),
            ("v", 1.into()),
            ("files", Json::Arr(arr)),
        ]);
        let tmp = self.account_dir.join("file_locations.json.tmp");
        if fs::write(&tmp, doc.to_json_string()).is_ok() {
            let _ = fs::rename(&tmp, self.file_index_path());
        }
        self.files_dirty = false;
    }

    pub fn register_message_files(&mut self, m: &TlObject) {
        let Some(media) = m.get_obj("media") else { return };
        self.register_media_files(media);
    }

    pub fn register_media_files(&mut self, media: &TlObject) {
        match schema().ctor_name(media.ctor).unwrap_or("") {
            "messageMediaPhoto" => {
                if let Some(photo) = media.get_obj("photo") {
                    if !ctor_is(photo, "photoEmpty") {
                        let id = photo.get_i64("id");
                        if id == 0 { return; }
                        let mut size = 0i64;
                        let mut thumb_type = String::new();
                        for s in photo.get_vec("sizes").unwrap_or(&[]) {
                            if let TlValue::Object(so) = s {
                                if ctor_is(so, "photoSizeEmpty") || ctor_is(so, "photoStrippedSize") { continue; }
                                let typ = so.get_str("type");
                                if typ.is_empty() { continue; }
                                let sz = if ctor_is(so, "photoSizeProgressive") {
                                    so.get_vec("sizes").and_then(|v| v.last()).map(|v| match v { TlValue::Int(x) => *x as i64, _ => 0 }).unwrap_or(0)
                                } else { so.get_i32("size") as i64 };
                                if thumb_type.is_empty() || sz >= size {
                                    size = sz.max(0);
                                    thumb_type = typ;
                                }
                            }
                        }
                        // upload.getFile 的 inputPhotoFileLocation 必须携带实际存在的 thumb_size，
                        // 之前传空字符串会导致照片下载失败；这里始终选最大尺寸对应的 type。
                        if thumb_type.is_empty() { return; }
                        let loc = obj("inputPhotoFileLocation", vec![
                            ("id", long(id)),
                            ("access_hash", long(photo.get_i64("access_hash"))),
                            ("file_reference", bytes(photo.get_bytes("file_reference"))),
                            ("thumb_size", string(thumb_type)),
                        ]);
                        let path = self.file_path_for(id, ".jpg");
                        let dc_id = photo.get_i32("dc_id");
                        self.put_file_loc(id, FileLoc { location: loc, size, path, kind: 0, decrypt: None, dc_id });
                    }
                }
            }
            "messageMediaDocument" => {
                if let Some(doc) = media.get_obj("document") {
                    if !ctor_is(doc, "documentEmpty") {
                        let id = doc.get_i64("id");
                        if id == 0 { return; }
                        let mime = doc.get_str("mime_type");
                        let name = doc_filename(doc);
                        let ext = ext_for_mime(&mime, &name);
                        let loc = obj("inputDocumentFileLocation", vec![
                            ("id", long(id)),
                            ("access_hash", long(doc.get_i64("access_hash"))),
                            ("file_reference", bytes(doc.get_bytes("file_reference"))),
                            ("thumb_size", string("")),
                        ]);
                        let dsize = doc.get_i64("size");
                        let path = self.file_path_for(id, &ext);
                        let dc_id = doc.get_i32("dc_id");
                        self.put_file_loc(id, FileLoc { location: loc, size: dsize, path, kind: 1, decrypt: None, dc_id });
                        // 视频/动图的封面缩略图用负数文件编号单独登记：下载位置必须带
                        // inputDocumentFileLocation 的真实 thumb_size，不能拿完整文档位置下载封面。
                        if let Some(th) = best_doc_thumb(doc) {
                            let thumb_fid = if id > 0 { -id } else { id };
                            let mut thumb_size = th.size.max(1);
                            let thumb_path = self.file_path_for(thumb_fid, ".jpg");
                            if let Some(bytes) = th.inline.as_ref() {
                                if !bytes.is_empty() {
                                    if let Some(parent) = thumb_path.parent() { let _ = fs::create_dir_all(parent); }
                                    if fs::write(&thumb_path, bytes).is_ok() {
                                        thumb_size = bytes.len() as i64;
                                    }
                                }
                            }
                            let thumb_loc = obj("inputDocumentFileLocation", vec![
                                ("id", long(id)),
                                ("access_hash", long(doc.get_i64("access_hash"))),
                                ("file_reference", bytes(doc.get_bytes("file_reference"))),
                                ("thumb_size", string(th.typ.clone())),
                            ]);
                            self.put_file_loc(thumb_fid, FileLoc {
                                location: thumb_loc,
                                size: thumb_size,
                                path: thumb_path,
                                kind: 1,
                                decrypt: None,
                                dc_id,
                            });
                        }
                    }
                }
            }
            _ => {}
        }
    }

    fn file_state_json(fid: i64, info: &FileLoc, completed: bool) -> Json {
        let mut f = file_json(fid, info.size, &info.path.to_string_lossy(), completed, "");
        f.set("local", local_file_json(&info.path.to_string_lossy(), !completed, completed));
        f
    }

    fn fetch_file_range(&mut self, info: &FileLoc, offset: i64, limit: i64) -> Result<Vec<u8>, RpcError> {
        self.fetch_file_range_timeout(info, offset, limit, None)
    }

    fn fetch_file_range_timeout(&mut self, info: &FileLoc, offset: i64, limit: i64, timeout: Option<Duration>) -> Result<Vec<u8>, RpcError> {
        const CHUNK: i64 = 512 * 1024;
        let offset = offset.max(0);
        let limit = limit.max(0);
        let mut data = Vec::with_capacity(limit as usize);
        if limit == 0 { return Ok(data); }
        let end = offset.saturating_add(limit);
        // upload.getFile 未带 precise 时要求 offset 能被 limit 整除，且请求不能跨越 1MB 边界。
        // 之前按剩余字节向上取整生成尾块 limit，offset 不再是 limit 的整数倍，图片超过 512KB 后
        // 在尾块请求上会被服务端拒绝为 LIMIT_INVALID。这里改为固定 512KB 分片：
        // 偏移始终按 512KB 对齐、limit 固定 512KB，服务端在文件末尾返回短块，再按需切出目标区间。
        let mut chunk_start = offset / CHUNK * CHUNK;
        while chunk_start < end {
            let req = obj("upload.getFile", vec![
                ("location", object(info.location.clone())),
                ("offset", long(chunk_start)),
                ("limit", int(CHUNK as i32)),
            ]);
            let direct_dc = {
                let main = self.client.as_ref().map(|c| c.dc_id).unwrap_or(0);
                if info.dc_id > 0 && info.dc_id != main { Some(info.dc_id) } else { None }
            };
            let res = if let Some(dc) = direct_dc {
                // 头像/媒体自带 dc_id：直接去对应 DC 下载，省掉主 DC 的 FILE_MIGRATE 往返与额外超时。
                self.call_on_media_dc_timeout(dc, &req, timeout)?
            } else {
                match self.call_with_timeout(req.clone(), timeout) {
                    Ok(r) => r,
                    Err(e) => {
                        if let Some(dc) = file_migrate_dc(&e.message) {
                            // 头像/媒体常位于与账号主连接不同的 DC，首次请求会返回 FILE_MIGRATE_X，
                            // 需要导出当前 DC 授权并在目标 DC 上重试，而不是把错误直接抛给上层。
                            self.call_on_media_dc_timeout(dc, &req, timeout)?
                        } else {
                            return Err(e);
                        }
                    }
                }
            };
            let chunk = res.get_bytes("bytes");
            if chunk.is_empty() { break; }
            let chunk_end = chunk_start + chunk.len() as i64;
            let from = offset.max(chunk_start);
            let to = end.min(chunk_end);
            if to > from {
                let slice_start = (from - chunk_start) as usize;
                let slice_end = (to - chunk_start).min(chunk.len() as i64) as usize;
                if slice_end > slice_start {
                    data.extend_from_slice(&chunk[slice_start..slice_end]);
                }
            }
            if (chunk.len() as i64) < CHUNK { break; }
            chunk_start += CHUNK;
        }
        Ok(data)
    }

    fn call_with_timeout(&mut self, request: TlObject, timeout: Option<Duration>) -> Result<TlObject, RpcError> {
        match timeout {
            Some(t) => {
                let client = self.client.as_mut().ok_or_else(|| RpcError::new(401, "尚未连接 Telegram"))?;
                let bytes = client.call_raw_timeout(&request, t)?;
                crate::mtproto::schema::deserialize_object(&bytes)
                    .map_err(|e| RpcError::new(-1, format!("解析响应失败：{e}")))
            }
            None => self.call(request),
        }
    }

    fn call_on_media_dc(&mut self, dc: i32, request: &TlObject) -> Result<TlObject, RpcError> {
        self.call_on_media_dc_timeout(dc, request, None)
    }

    fn call_on_media_dc_timeout(&mut self, dc: i32, request: &TlObject, timeout: Option<Duration>) -> Result<TlObject, RpcError> {
        if self.client.as_ref().map(|c| c.dc_id) == Some(dc) {
            return self.call_with_timeout(request.clone(), timeout);
        }
        if !self.media_clients.contains_key(&dc) {
            let export = self.call_with_timeout(obj("auth.exportAuthorization", vec![("dc_id", int(dc))]), timeout)?;
            let auth_id = export.get_i64("id");
            let auth_bytes = export.get_bytes("bytes");
            if auth_bytes.is_empty() {
                return Err(RpcError::new(401, format!("导出 DC{dc} 授权失败")));
            }
            let connect_timeout = timeout.unwrap_or(Duration::from_secs(6)).min(Duration::from_secs(6));
            let (mut media, _saved) = MtClient::connect(
                dc, self.api_id, self.identity.clone(), self.proxy.as_ref(), connect_timeout,
            ).map_err(|e| RpcError::new(-1, e))?;
            let import = obj("auth.importAuthorization", vec![
                ("id", long(auth_id)),
                ("bytes", bytes(auth_bytes)),
            ]);
            let import_res = match timeout {
                Some(t) => {
                    let raw = media.call_raw_timeout(&import, t).map_err(|e| RpcError::new(e.code, format!("导入 DC{dc} 授权失败：{}", e.message)))?;
                    crate::mtproto::schema::deserialize_object(&raw)
                        .map_err(|e| RpcError::new(-1, format!("解析响应失败：{e}")))
                }
                None => media.call(&import).map_err(|e| RpcError::new(e.code, format!("导入 DC{dc} 授权失败：{}", e.message))),
            };
            import_res?;
            self.media_clients.insert(dc, media);
        }
        let res = match self.media_clients.get_mut(&dc) {
            Some(media) => match timeout {
                Some(t) => match media.call_raw_timeout(request, t) {
                    Ok(raw) => crate::mtproto::schema::deserialize_object(&raw)
                        .map_err(|e| RpcError::new(-1, format!("解析响应失败：{e}"))),
                    Err(e) => Err(e),
                },
                None => media.call(request),
            },
            None => Err(RpcError::new(-1, format!("媒体连接 DC{dc} 不可用"))),
        };
        if let Err(ref e) = res {
            if Self::is_reconnectable_error(e) {
                self.media_clients.remove(&dc);
            }
        }
        res
    }

    fn write_at(path: &PathBuf, offset: i64, data: &[u8]) -> Result<(), RpcError> {
        if let Some(parent) = path.parent() { let _ = fs::create_dir_all(parent); }
        let mut f = fs::OpenOptions::new().create(true).read(true).write(true).open(path)
            .map_err(|e| RpcError::new(-1, format!("打开本地文件失败：{e}")))?;
        f.seek(SeekFrom::Start(offset as u64)).map_err(|e| RpcError::new(-1, format!("定位文件失败：{e}")))?;
        f.write_all(data).map_err(|e| RpcError::new(-1, format!("写入文件失败：{e}")))?;
        Ok(())
    }

    fn download_secret_file(&mut self, fid: i64, info: &FileLoc, crypto: &SecretFileCrypto) -> Result<Json, RpcError> {
        let mut cipher = Vec::new();
        if crypto.cipher_size > 0 {
            let mut off = 0i64;
            while off < crypto.cipher_size {
                let want = (crypto.cipher_size - off).min(512 * 1024);
                let chunk = self.fetch_file_range(info, off, want)?;
                if chunk.is_empty() { break; }
                off += chunk.len() as i64;
                cipher.extend_from_slice(&chunk);
                if (chunk.len() as i64) < want { break; }
            }
        } else {
            let mut off = 0i64;
            loop {
                let chunk = self.fetch_file_range(info, off, 512 * 1024)?;
                if chunk.is_empty() { break; }
                off += chunk.len() as i64;
                cipher.extend_from_slice(&chunk);
                if chunk.len() < 512 * 1024 { break; }
            }
        }
        let plain_size = if info.size > 0 { info.size as usize } else { cipher.len() };
        let data = secret::file_decrypt(&cipher, &crypto.key, &crypto.iv, plain_size)
            .map_err(|e| RpcError::new(400, format!("解密私密文件失败：{e}")))?;
        if let Some(parent) = info.path.parent() { let _ = fs::create_dir_all(parent); }
        fs::write(&info.path, &data).map_err(|e| RpcError::new(-1, format!("写入本地文件失败：{e}")))?;
        let mut done = info.clone();
        if done.size <= 0 { done.size = data.len() as i64; }
        if let Some(f) = self.files.get_mut(&fid) { if f.size <= 0 { f.size = data.len() as i64; } }
        self.stream_downloads.retain(|t| t.fid != fid);
        Ok(Self::file_state_json(fid, &done, true))
    }

    fn download_file(&mut self, req: &Json) -> Result<Json, RpcError> {
        let fid = j_i64(req, "file_id");
        let tracked_profile = self.profile_files.contains(&fid) || !self.files.contains_key(&fid);
        let res = self.download_file_inner(req);
        if res.is_err() && tracked_profile {
            // 头像下载失败时清掉旧 location / file_reference，避免后续重试一直复用过期位置。
            self.files.remove(&fid);
            self.profile_files.remove(&fid);
        }
        res
    }

    fn download_file_inner(&mut self, req: &Json) -> Result<Json, RpcError> {
        let fid = j_i64(req, "file_id");
        if !self.files.contains_key(&fid) {
            let _ = self.resolve_profile_photo(fid);
        }
        let Some(info) = self.files.get(&fid).cloned() else {
            return Err(RpcError::new(404, "文件位置尚未缓存，请重新加载消息"));
        };
        if let Some(crypto) = info.decrypt.clone() {
            return self.download_secret_file(fid, &info, &crypto);
        }
        let synchronous = req.get("synchronous").and_then(|v| v.as_bool()).unwrap_or(true);
        let offset = req.get("offset").and_then(|v| v.as_i64()).unwrap_or(0).max(0);
        let limit = req.get("limit").and_then(|v| v.as_i64()).unwrap_or(0);
        // 头像等资料文件使用较短超时，网络不佳时快速失败并让出 worker，不阻塞会话历史请求。
        let profile_timeout = if self.profile_files.contains(&fid) { Some(Duration::from_secs(10)) } else { None };
        if !synchronous {
            if !info.path.exists() { let _ = Self::write_at(&info.path, 0, &[]); }
            if let Some(task) = self.stream_downloads.iter_mut().find(|t| t.fid == fid) {
                if offset > 0 { task.next_offset = offset; }
            } else {
                self.stream_downloads.push(StreamTask { fid, next_offset: offset });
            }
            return Ok(Self::file_state_json(fid, &info, false));
        }
        if limit > 0 {
            let data = self.fetch_file_range_timeout(&info, offset, limit, profile_timeout)?;
            Self::write_at(&info.path, offset, &data)?;
            return Ok(Self::file_state_json(fid, &info, false));
        }
        // 同步全量下载
        if info.size > 0 && info.path.exists() {
            if let Ok(md) = fs::metadata(&info.path) {
                let cache_ok = if info.kind == 0 || fid < 0 {
                    md.len() > 0
                } else {
                    md.len() as i64 == info.size
                };
                if cache_ok {
                    let mut done = info.clone();
                    done.size = md.len() as i64;
                    return Ok(Self::file_state_json(fid, &done, true));
                }
            }
        }
        let data = if info.size > 0 {
            self.fetch_file_range_timeout(&info, 0, info.size, profile_timeout)?
        } else {
            let mut out = Vec::new();
            let mut off = 0i64;
            loop {
                let chunk = self.fetch_file_range_timeout(&info, off, 512 * 1024, profile_timeout)?;
                if chunk.is_empty() { break; }
                off += chunk.len() as i64;
                out.extend_from_slice(&chunk);
                if (chunk.len() as i64) < 512 * 1024 { break; }
            }
            out
        };
        if data.is_empty() {
            return Err(RpcError::new(502, "下载内容为空，请稍后重试"));
        }
        // 账号目录下的 files/ 可能尚未创建；全量同步下载必须自己补建父目录，
// 否则头像等首次下载会在写入阶段 ENOENT，界面一直停留在字母占位头像。
        if let Some(parent) = info.path.parent() {
            fs::create_dir_all(parent).map_err(|e| RpcError::new(-1, format!("创建文件目录失败：{e}")))?;
        }
        fs::write(&info.path, &data).map_err(|e| RpcError::new(-1, format!("写入文件失败：{e}")))?;
        let written = data.len() as i64;
        let mut done = info.clone();
        // 服务端返回的长度才是真实字节数（photoSizeProgressive 的 size 字段偶尔会有偏差），
        // 这里以实际写入长度为准，后续缓存命中检查才能正确显示本地图片。
        done.size = written;
        if let Some(f) = self.files.get_mut(&fid) { f.size = written; }
        self.stream_downloads.retain(|t| t.fid != fid);
        Ok(Self::file_state_json(fid, &done, true))
    }

    fn step_stream_downloads(&mut self) {
        if self.stream_downloads.is_empty() { return; }
        // 每轮最多推进 2 个分片，避免长时间阻塞请求处理
        for _ in 0..2 {
            let Some(task) = self.stream_downloads.first().cloned() else { return; };
            let Some(info) = self.files.get(&task.fid).cloned() else {
                self.stream_downloads.remove(0);
                continue;
            };
            let total = info.size;
            if total > 0 && task.next_offset >= total {
                self.stream_downloads.remove(0);
                emit(self.handle, Json::obj(vec![("@type", "updateFile".into()), ("file", Self::file_state_json(task.fid, &info, true))]));
                continue;
            }
            let want = if total > 0 { (total - task.next_offset).min(512 * 1024) } else { 512 * 1024 };
            let data = match self.fetch_file_range(&info, task.next_offset, want) {
                Ok(d) => d,
                Err(e) => {
                    self.emit_error_update(e.code, &e.message);
                    self.stream_downloads.remove(0);
                    continue;
                }
            };
            if data.is_empty() {
                self.stream_downloads.remove(0);
                continue;
            }
            if let Err(e) = Self::write_at(&info.path, task.next_offset, &data) {
                self.emit_error_update(e.code, &e.message);
                self.stream_downloads.remove(0);
                continue;
            }
            let next = task.next_offset + data.len() as i64;
            let completed = total > 0 && next >= total;
            if let Some(t) = self.stream_downloads.first_mut() { t.next_offset = next; }
            if completed { self.stream_downloads.remove(0); }
            emit(self.handle, Json::obj(vec![("@type", "updateFile".into()), ("file", Self::file_state_json(task.fid, &info, completed))]));
            if (data.len() as i64) < want && !completed {
                let Some(t) = self.stream_downloads.iter_mut().find(|t| t.fid == task.fid) else { return; };
                t.next_offset = next;
            }
        }
    }

    fn upload_local_file(&mut self, path: &str, name: &str) -> Result<(i64, TlObject), RpcError> {
        let data = fs::read(path).map_err(|e| RpcError::new(400, format!("读取本地文件失败：{e}")))?;
        if data.is_empty() { return Err(RpcError::new(400, "文件为空")); }
        let part_size = 512 * 1024usize;
        let parts = (data.len() + part_size - 1) / part_size;
        let mut file_id = random_i64().abs();
        if file_id == 0 { file_id = 1; }
        let big = data.len() > 10 * 1024 * 1024;
        let file_name = if name.is_empty() { format!("file_{file_id}") } else { name.to_string() };
        for (idx, chunk) in data.chunks(part_size).enumerate() {
            let call = if big {
                obj("upload.saveBigFilePart", vec![
                    ("file_id", long(file_id)),
                    ("file_part", int(idx as i32)),
                    ("file_total_parts", int(parts as i32)),
                    ("bytes", bytes(chunk.to_vec())),
                ])
            } else {
                obj("upload.saveFilePart", vec![
                    ("file_id", long(file_id)),
                    ("file_part", int(idx as i32)),
                    ("bytes", bytes(chunk.to_vec())),
                ])
            };
            let c = self.client.as_mut().ok_or_else(|| RpcError::new(401, "尚未连接 Telegram"))?;
            c.call_typed(&call, "Bool")?;
        }
        let input_file = if big {
            obj("inputFileBig", vec![
                ("id", long(file_id)),
                ("parts", int(parts as i32)),
                ("name", string(file_name)),
            ])
        } else {
            obj("inputFile", vec![
                ("id", long(file_id)),
                ("parts", int(parts as i32)),
                ("name", string(file_name)),
                ("md5_checksum", string("")),
            ])
        };
        Ok((file_id, input_file))
    }

    fn local_input_path(v: &Json) -> String {
        // v 可能是 inputFileLocal 本身，也可能带一层嵌套
        if let Some(p) = v.get("path").and_then(|p| p.as_str()) { return p.to_string(); }
        for key in ["photo", "video", "voice_note", "audio", "document", "file"] {
            if let Some(inner) = v.get(key) {
                if let Some(p) = inner.get("path").and_then(|p| p.as_str()) { return p.to_string(); }
            }
        }
        String::new()
    }

    fn caption_of(content: &Json) -> (String, Vec<TlValue>) {
        let cap = content.get("caption");
        let text = cap.map(|c| c.text_of("text")).unwrap_or_default();
        let ents = tl_entities_from_td(cap.and_then(|c| c.get("entities")).and_then(|c| c.as_arr()));
        (text, ents)
    }

    fn send_media_and_return(&mut self, chat_id: i64, peer: TlObject, reply_to: Option<&Json>, thread_id: i32, media: TlObject, caption: &str, ents: Vec<TlValue>, random_id: i64) -> Result<Json, RpcError> {
        let mut fields: Vec<(&str, TlValue)> = vec![
            ("peer", object(peer)),
            ("media", object(media)),
            ("message", string(caption.to_string())),
            ("random_id", long(random_id)),
        ];
        if !ents.is_empty() { fields.push(("entities", vec(ents))); }
        if let Some(reply) = reply_to {
            let rname = reply.text_of("@type");
            if rname == "inputMessageReplyToMessage" || rname == "messageReplyToMessage" {
                let mid = j_i32(reply, "message_id");
                if mid > 0 {
                    let mut rf: Vec<(&str, TlValue)> = vec![("reply_to_msg_id", int(mid))];
                    if thread_id > 0 { rf.push(("top_msg_id", int(thread_id))); }
                    fields.push(("reply_to", object(obj("inputReplyToMessage", rf))));
                }
            }
        } else if thread_id > 0 {
            fields.push(("reply_to", object(obj("inputReplyToMessage", vec![
                ("reply_to_msg_id", int(thread_id)),
                ("top_msg_id", int(thread_id)),
            ]))));
        }
        let mut request = obj("messages.sendMedia", fields);
        if chat_id < -1_000_000_000_000 {
            if let Some(rec) = self.chats.get(&chat_id).cloned() {
                for (k, v) in request.fields.iter_mut() {
                    if k == "peer" { *v = object(input_peer_channel(rec.inner_id, rec.access_hash)); }
                }
            }
        }
        let res = self.call(request)?;
        let mut sent: Option<TlObject> = None;
        let mut short_id = 0i32;
        let mut short_date = now_secs();
        for v in res.get_vec("updates").unwrap_or(&[]) {
            if let TlValue::Object(uo) = v {
                if let Some(m) = uo.get_obj("message") { sent = Some(m.clone()); }
                if ctor_is(uo, "updateShortSentMessage") {
                    short_id = uo.get_i32("id");
                    short_date = uo.get_i32("date");
                }
            }
        }
        if sent.is_none() && ctor_is(&res, "updateShortSentMessage") {
            short_id = res.get_i32("id");
            short_date = res.get_i32("date");
        }
        if let Some(m) = sent { return Ok(self.ingest_tl_message(&m, true)); }
        Ok(Json::obj(vec![
            ("@type", "message".into()),
            ("id", short_id.into()),
            ("chat_id", chat_id.into()),
            ("is_outgoing", true.into()),
            ("date", short_date.into()),
            ("content", Json::obj(vec![("@type", "messageText".into()), ("text", Json::obj(vec![("@type", "formattedText".into()), ("text", caption.into()), ("entities", Json::Arr(vec![]))]))])),
        ]))
    }

    fn send_media_from_content(&mut self, chat_id: i64, peer: TlObject, content: &Json, reply_to: Option<&Json>, thread_id: i32) -> Result<Json, RpcError> {
        let ctype = content.text_of("@type");
        let (caption, ents) = Self::caption_of(content);
        let rid = random_i64();
        match ctype.as_str() {
            "inputMessagePhoto" => {
                let photo = content.get("photo").ok_or_else(|| RpcError::new(400, "缺少图片"))?;
                // TDLib inputPhoto.photo 是 inputFile
                let file_obj = photo.get("photo").unwrap_or(photo);
                let path = Self::local_input_path(file_obj);
                if path.is_empty() { return Err(RpcError::new(400, "缺少本地图片路径")); }
                let name = PathBuf::from(&path).file_name().map(|s| s.to_string_lossy().to_string()).unwrap_or_else(|| "photo.jpg".into());
                let (_, input_file) = self.upload_local_file(&path, &name)?;
                let media = obj("inputMediaUploadedPhoto", vec![("file", object(input_file))]);
                self.send_media_and_return(chat_id, peer, reply_to, thread_id, media, &caption, ents, rid)
            }
            "inputMessageVideo" | "inputMessageVoiceNote" | "inputMessageAudio" | "inputMessageDocument" => {
                let (inner_key, caption_extra) = match ctype.as_str() {
                    "inputMessageVideo" => ("video", ""),
                    "inputMessageVoiceNote" => ("voice_note", ""),
                    "inputMessageAudio" => ("audio", ""),
                    _ => ("document", ""),
                };
                let _ = caption_extra;
                let inner = content.get(inner_key).ok_or_else(|| RpcError::new(400, "缺少媒体对象"))?;
                let file_obj = match ctype.as_str() {
                    "inputMessageVideo" => inner.get("video"),
                    "inputMessageVoiceNote" => inner.get("voice_note"),
                    "inputMessageAudio" => inner.get("audio"),
                    _ => inner.get("document"),
                }.unwrap_or(inner);
                let path = Self::local_input_path(file_obj);
                if path.is_empty() { return Err(RpcError::new(400, "缺少本地文件路径")); }
                let pb = PathBuf::from(&path);
                let fname = pb.file_name().map(|s| s.to_string_lossy().to_string()).unwrap_or_else(|| "file.bin".into());
                let (_, input_file) = self.upload_local_file(&path, &fname)?;
                let mime = match ctype.as_str() {
                    "inputMessageVideo" => "video/mp4".to_string(),
                    "inputMessageVoiceNote" => "audio/ogg".to_string(),
                    "inputMessageAudio" => "audio/mpeg".to_string(),
                    _ => "application/octet-stream".to_string(),
                };
                let mut attrs: Vec<TlValue> = vec![object(obj("documentAttributeFilename", vec![("file_name", string(fname.clone()))]))];
                match ctype.as_str() {
                    "inputMessageVideo" => {
                        let dur = inner.get("duration").and_then(|v| v.as_i64()).unwrap_or(0) as f64;
                        let w = inner.get("width").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                        let h = inner.get("height").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                        let mut vf: Vec<(&str, TlValue)> = vec![("duration", TlValue::Double(dur)), ("w", int(w)), ("h", int(h))];
                        if inner.get("supports_streaming").and_then(|v| v.as_bool()).unwrap_or(true) { vf.push(("supports_streaming", bool_val(true))); }
                        attrs.push(object(obj("documentAttributeVideo", vf)));
                    }
                    "inputMessageVoiceNote" => {
                        let dur = inner.get("duration").and_then(|v| v.as_i64()).unwrap_or(1) as i32;
                        let mut af: Vec<(&str, TlValue)> = vec![("voice", bool_val(true)), ("duration", int(dur))];
                        let wf = inner.text_of("waveform");
                        if !wf.is_empty() { af.push(("waveform", bytes(base64_decode(&wf)))); }
                        attrs.push(object(obj("documentAttributeAudio", af)));
                    }
                    "inputMessageAudio" => {
                        let dur = inner.get("duration").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                        let title = inner.text_of("title");
                        let performer = inner.text_of("performer");
                        let mut af: Vec<(&str, TlValue)> = vec![("duration", int(dur))];
                        if !title.is_empty() { af.push(("title", string(title))); }
                        if !performer.is_empty() { af.push(("performer", string(performer))); }
                        attrs.push(object(obj("documentAttributeAudio", af)));
                    }
                    _ => {}
                }
                let media = obj("inputMediaUploadedDocument", vec![
                    ("file", object(input_file)),
                    ("mime_type", string(mime)),
                    ("attributes", vec(attrs)),
                ]);
                self.send_media_and_return(chat_id, peer, reply_to, thread_id, media, &caption, ents, rid)
            }
            "inputMessageContact" => {
                let c = content.get("contact").ok_or_else(|| RpcError::new(400, "缺少联系人信息"))?;
                let media = obj("inputMediaContact", vec![
                    ("phone_number", string(c.text_of("phone_number"))),
                    ("first_name", string(c.text_of("first_name"))),
                    ("last_name", string(c.text_of("last_name"))),
                    ("vcard", string(c.text_of("vcard"))),
                ]);
                self.send_media_and_return(chat_id, peer, reply_to, thread_id, media, "", vec![], rid)
            }
            _ => Err(RpcError::new(400, format!("不支持的消息内容类型：{ctype}"))),
        }
    }

    fn send_poll(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        if Self::secret_id_from_chat_id(chat_id).is_some() {
            return Err(RpcError::new(400, "加密聊天暂不支持投票"));
        }
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在，请先加载会话列表"))?;
        let content = req.get("input_message_content").or_else(|| req.get("content")).ok_or_else(|| RpcError::new(400, "缺少投票内容"))?;
        let question = content.get("question").map(|q| q.text_of("text")).unwrap_or_default();
        if question.trim().is_empty() {
            return Err(RpcError::new(400, "投票问题不能为空"));
        }
        let options = j_arr(content, "options");
        if options.len() < 2 || options.len() > 10 {
            return Err(RpcError::new(400, "投票选项需要 2 到 10 项"));
        }
        let mut answer_objs: Vec<TlValue> = Vec::new();
        let mut answer_bytes: Vec<Vec<u8>> = Vec::new();
        for opt in options {
            let text = match opt {
                Json::Str(s) => s.clone(),
                _ => opt.text_of("text"),
            };
            if text.trim().is_empty() {
                return Err(RpcError::new(400, "投票选项不能为空"));
            }
            let mut b = Vec::with_capacity(32);
            b.extend_from_slice(&(random_i64() as u64).to_le_bytes());
            b.extend_from_slice(&(random_i64() as u64).to_le_bytes());
            answer_bytes.push(b.clone());
            answer_objs.push(object(obj("pollAnswer", vec![
                ("text", object(obj("textWithEntities", vec![("text", string(text)), ("entities", vec(Vec::new()))]))),
                ("option", bytes(b)),
            ])));
        }
        let mut pf: Vec<(&str, TlValue)> = vec![
            ("id", long(random_i64().abs().max(1))),
            ("question", object(obj("textWithEntities", vec![("text", string(question)), ("entities", vec(Vec::new()))]))),
            ("answers", vec(answer_objs)),
        ];
        let anonymous = content.get("is_anonymous").and_then(|v| v.as_bool()).unwrap_or(true);
        let multiple = content.get("allows_multiple_answers").and_then(|v| v.as_bool()).unwrap_or(false);
        let quiz = content.get("is_quiz").and_then(|v| v.as_bool()).unwrap_or(false);
        if !anonymous { pf.push(("public_voters", bool_val(true))); }
        if multiple { pf.push(("multiple_choice", bool_val(true))); }
        if quiz { pf.push(("quiz", bool_val(true))); }
        let mut imf: Vec<(&str, TlValue)> = vec![("poll", object(obj("poll", pf)))];
        if quiz {
            let idx = content.get("correct_option_index").and_then(|v| v.as_i64()).unwrap_or(-1);
            if idx >= 0 && (idx as usize) < answer_bytes.len() {
                imf.push(("correct_answers", vec(vec![bytes(answer_bytes[idx as usize].clone())])));
            }
        }
        let media = obj("inputMediaPoll", imf);
        self.send_media_and_return(chat_id, peer, req.get("reply_to"), 0, media, "", vec![], random_i64())
    }

    fn send_vote(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let message_id = j_i32(req, "message_id");
        if Self::secret_id_from_chat_id(chat_id).is_some() {
            return Err(RpcError::new(400, "加密聊天暂不支持投票"));
        }
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在，请先加载会话列表"))?;
        let options: Vec<TlValue> = j_arr(req, "options").iter().filter_map(|v| v.as_str().map(|s| bytes(base64_decode(s)))).collect();
        if options.is_empty() {
            return Err(RpcError::new(400, "请选择投票选项"));
        }
        let call = obj("messages.sendVote", vec![
            ("peer", object(peer)),
            ("msg_id", int(message_id)),
            ("options", vec(options)),
        ]);
        let res = self.call(call)?;
        self.process_updates_result(&res);
        Ok(empty_ok())
    }

    fn get_poll_results(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let message_id = j_i32(req, "message_id");
        if message_id <= 0 {
            return Err(RpcError::new(400, "缺少投票消息编号"));
        }
        if Self::secret_id_from_chat_id(chat_id).is_some() {
            return Err(RpcError::new(400, "加密聊天暂不支持投票结果刷新"));
        }
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在，请先加载会话列表"))?;
        let call = obj("messages.getPollResults", vec![
            ("peer", object(peer)),
            ("msg_id", int(message_id)),
        ]);
        let res = self.call(call)?;
        self.process_updates_result(&res);
        Ok(empty_ok())
    }

    fn sticker_json_from_doc(&mut self, doc: &TlObject) -> Json {
        let id = doc.get_i64("id");
        let mime = doc.get_str("mime_type");
        let size = doc.get_i64("size");
        let dc_id = doc.get_i32("dc_id");
        let mut emoji = String::new();
        let mut width = 0i32;
        let mut height = 0i32;
        for attr in doc.get_vec("attributes").unwrap_or(&[]) {
            if let TlValue::Object(o) = attr {
                if ctor_is(o, "documentAttributeSticker") {
                    emoji = o.get_str("alt");
                } else if ctor_is(o, "documentAttributeImageSize") {
                    width = o.get_i32("w");
                    height = o.get_i32("h");
                }
            }
        }
        let mut thumb_type = String::new();
        let mut thumb_size = 0i64;
        for t in doc.get_vec("thumbs").unwrap_or(&[]) {
            if let TlValue::Object(so) = t {
                let typ = so.get_str("type");
                if typ.is_empty() { continue; }
                let sz = if ctor_is(so, "photoSizeProgressive") {
                    so.get_vec("sizes").and_then(|v| v.last()).map(|v| match v { TlValue::Int(x) => *x as i64, _ => 0 }).unwrap_or(0)
                } else if ctor_is(so, "photoSize") {
                    so.get_i32("size") as i64
                } else if ctor_is(so, "photoCachedSize") {
                    so.get_bytes("bytes").len() as i64
                } else {
                    continue;
                };
                if thumb_type.is_empty() || sz > thumb_size {
                    thumb_type = typ;
                    thumb_size = sz;
                }
            }
        }
        // 贴纸搜索结果的缩略图使用负数独立编号，避免与聊天里同一文档的完整文件缓存路径冲突。
        let thumb_fid = if id > 0 { -id } else { id };
        let (loc, path, file_size) = if !thumb_type.is_empty() {
            let loc = obj("inputDocumentFileLocation", vec![
                ("id", long(id)),
                ("access_hash", long(doc.get_i64("access_hash"))),
                ("file_reference", bytes(doc.get_bytes("file_reference"))),
                ("thumb_size", string(thumb_type.clone())),
            ]);
            let path = self.file_path_for(thumb_fid, ".jpg");
            (loc, path, thumb_size.max(1))
        } else {
            let loc = obj("inputDocumentFileLocation", vec![
                ("id", long(id)),
                ("access_hash", long(doc.get_i64("access_hash"))),
                ("file_reference", bytes(doc.get_bytes("file_reference"))),
                ("thumb_size", string("")),
            ]);
            let path = self.file_path_for(thumb_fid, &ext_for_mime(&mime, ""));
            (loc, path, size.max(1))
        };
        self.put_file_loc(thumb_fid, FileLoc {
            location: loc,
            size: file_size,
            path,
            kind: 1,
            decrypt: None,
            dc_id,
        });
        Json::obj(vec![
            ("@type", "stickerResult".into()),
            ("id", id.into()),
            ("thumb_file_id", thumb_fid.into()),
            ("access_hash", doc.get_i64("access_hash").into()),
            ("file_reference", Json::Str(base64_encode(&doc.get_bytes("file_reference")))),
            ("emoji", emoji.into()),
            ("mime_type", mime.into()),
            ("size", size.into()),
            ("width", (width as i64).into()),
            ("height", (height as i64).into()),
        ])
    }

    fn search_stickers(&mut self, req: &Json) -> Result<Json, RpcError> {
        let query = req.text_of("query");
        let limit = req.get("limit").and_then(|v| v.as_i64()).unwrap_or(30).clamp(1, 50) as i32;
        let call = obj("messages.searchStickers", vec![
            ("q", string(query)),
            ("emoticon", string("")),
            ("lang_code", vec(Vec::<TlValue>::new())),
            ("offset", int(0)),
            ("limit", int(limit)),
            ("hash", long(0)),
        ]);
        let res = self.call(call)?;
        let mut list: Vec<Json> = Vec::new();
        for d in res.get_vec("stickers").unwrap_or(&[]) {
            if let TlValue::Object(doc) = d {
                if !ctor_is(doc, "documentEmpty") {
                    list.push(self.sticker_json_from_doc(doc));
                }
            }
        }
        Ok(Json::obj(vec![
            ("@type", "stickers".into()),
            ("stickers", Json::Arr(list)),
        ]))
    }

    fn send_sticker(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        if Self::secret_id_from_chat_id(chat_id).is_some() {
            return Err(RpcError::new(400, "加密聊天暂不支持贴纸"));
        }
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在，请先加载会话列表"))?;
        let sticker_id = j_i64(req, "sticker_id");
        if sticker_id <= 0 {
            return Err(RpcError::new(400, "缺少贴纸编号"));
        }
        let access_hash = j_i64(req, "access_hash");
        let file_ref = base64_decode(&req.text_of("file_reference"));
        let input_doc = obj("inputDocument", vec![
            ("id", long(sticker_id)),
            ("access_hash", long(access_hash)),
            ("file_reference", bytes(file_ref)),
        ]);
        let media = obj("inputMediaDocument", vec![("id", object(input_doc))]);
        self.send_media_and_return(chat_id, peer, req.get("reply_to"), 0, media, "", vec![], random_i64())
    }

    fn get_scheduled_messages(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let mut result = Vec::new();
        if Self::secret_id_from_chat_id(chat_id).is_some() {
            return Ok(Json::obj(vec![("@type", "messages".into()), ("messages", Json::Arr(result))]));
        }
        let Some(peer) = self.peer_for_chat(chat_id) else {
            return Ok(Json::obj(vec![("@type", "messages".into()), ("messages", Json::Arr(result))]));
        };
        let mut call = obj("messages.getScheduledMessages", vec![
            ("peer", object(peer)),
            ("id", vec(Vec::<TlValue>::new())),
        ]);
        if chat_id < -1_000_000_000_000 {
            if let Some(rec) = self.chats.get(&chat_id).cloned() {
                for (k, v) in call.fields.iter_mut() {
                    if k == "peer" { *v = object(input_peer_channel(rec.inner_id, rec.access_hash)); }
                }
            }
        }
        let res = self.call(call)?;
        for m in res.get_vec("messages").unwrap_or(&[]) {
            if let TlValue::Object(mo) = m {
                if ctor_is(mo, "message") {
                    result.push(self.message_json_cached(mo));
                }
            }
        }
        Ok(Json::obj(vec![
            ("@type", "messages".into()),
            ("messages", Json::Arr(result)),
        ]))
    }

    fn delete_scheduled_message(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let message_id = j_i32(req, "message_id");
        if message_id <= 0 {
            return Err(RpcError::new(400, "缺少定时消息编号"));
        }
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在，请先加载会话列表"))?;
        let mut call = obj("messages.deleteScheduledMessages", vec![
            ("peer", object(peer)),
            ("id", vec(vec![int(message_id)])),
        ]);
        if chat_id < -1_000_000_000_000 {
            if let Some(rec) = self.chats.get(&chat_id).cloned() {
                for (k, v) in call.fields.iter_mut() {
                    if k == "peer" { *v = object(input_peer_channel(rec.inner_id, rec.access_hash)); }
                }
            }
        }
        let res = self.call(call)?;
        self.process_updates_result(&res);
        Ok(empty_ok())
    }

    fn schedule_message(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        if Self::secret_id_from_chat_id(chat_id).is_some() {
            return Err(RpcError::new(400, "加密聊天暂不支持定时发送"));
        }
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在，请先加载会话列表"))?;
        let content = req.get("input_message_content").or_else(|| req.get("content")).ok_or_else(|| RpcError::new(400, "缺少消息内容"))?;
        let ctype = content.text_of("@type");
        if ctype != "inputMessageText" {
            return Err(RpcError::new(400, "定时发送当前仅支持文字消息"));
        }
        let text = content.get("text").map(|x| x.text_of("text")).unwrap_or_default();
        if text.trim().is_empty() {
            return Err(RpcError::new(400, "定时发送内容不能为空"));
        }
        let schedule_date = req.get("schedule_date").and_then(|v| v.as_i64()).unwrap_or(0);
        if schedule_date <= now_secs() as i64 {
            return Err(RpcError::new(400, "定时发送时间必须晚于当前时间"));
        }
        let ents = tl_entities_from_td(content.get("text").and_then(|x| x.get("entities")).and_then(|x| x.as_arr()));
        let mut fields: Vec<(&str, TlValue)> = vec![
            ("peer", object(peer.clone())),
            ("message", string(text)),
            ("random_id", long(random_i64())),
            ("schedule_date", int(schedule_date as i32)),
            ("clear_draft", bool_val(true)),
        ];
        if !ents.is_empty() {
            fields.push(("entities", vec(ents)));
        }
        if let Some(reply) = req.get("reply_to") {
            let rname = reply.text_of("@type");
            if rname == "inputMessageReplyToMessage" || rname == "messageReplyToMessage" {
                let mid = j_i32(reply, "message_id");
                if mid > 0 {
                    fields.push(("reply_to", object(obj("inputReplyToMessage", vec![("reply_to_msg_id", int(mid))]))));
                }
            }
        }
        let mut request = obj("messages.sendMessage", fields);
        if chat_id < -1_000_000_000_000 {
            if let Some(rec) = self.chats.get(&chat_id).cloned() {
                for (k, v) in request.fields.iter_mut() {
                    if k == "peer" { *v = object(input_peer_channel(rec.inner_id, rec.access_hash)); }
                }
            }
        }
        let res = self.call(request)?;
        self.process_updates_result(&res);
        Ok(empty_ok())
    }

    fn save_draft(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        if Self::secret_id_from_chat_id(chat_id).is_some() {
            return Ok(empty_ok());
        }
        let Some(peer) = self.peer_for_chat(chat_id) else { return Ok(empty_ok()); };
        let text = req.text_of("text");
        let call = obj("messages.saveDraft", vec![
            ("peer", object(peer)),
            ("message", string(text)),
        ]);
        let _ = self.call(call)?;
        Ok(empty_ok())
    }

    fn album_item_media(&mut self, item: &Json) -> Result<TlObject, RpcError> {
        let kind = item.text_of("kind");
        let path = item.text_of("path");
        if path.is_empty() { return Err(RpcError::new(400, "缺少本地文件路径")); }
        let pb = PathBuf::from(&path);
        let fname = pb.file_name().map(|s| s.to_string_lossy().to_string()).unwrap_or_else(|| "file.bin".into());
        let (_, input_file) = self.upload_local_file(&path, &fname)?;
        if kind == "video" {
            let dur = item.get("duration").and_then(|v| v.as_i64()).unwrap_or(0) as f64;
            let w = item.get("width").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
            let h = item.get("height").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
            let attrs: Vec<TlValue> = vec![
                object(obj("documentAttributeFilename", vec![("file_name", string(fname))])),
                object(obj("documentAttributeVideo", vec![
                    ("duration", TlValue::Double(dur)),
                    ("w", int(w)),
                    ("h", int(h)),
                    ("supports_streaming", bool_val(true)),
                ])),
            ];
            let mime = {
                let m = item.text_of("mime");
                if m.is_empty() { "video/mp4".to_string() } else { m }
            };
            Ok(obj("inputMediaUploadedDocument", vec![
                ("file", object(input_file)),
                ("mime_type", string(mime)),
                ("attributes", vec(attrs)),
            ]))
        } else {
            Ok(obj("inputMediaUploadedPhoto", vec![("file", object(input_file))]))
        }
    }

    fn send_album(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        if Self::secret_id_from_chat_id(chat_id).is_some() {
            return Err(RpcError::new(400, "加密聊天暂不支持相册"));
        }
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在，请先加载会话列表"))?;
        let items = j_arr(req, "items");
        if items.len() < 2 || items.len() > 10 {
            return Err(RpcError::new(400, "相册一次需要 2 到 10 个文件"));
        }
        let caption = req.text_of("caption");
        let ents = tl_entities_from_td(req.get("caption_entities").and_then(|x| x.as_arr()));
        let mut singles: Vec<TlValue> = Vec::new();
        for (idx, item) in items.iter().enumerate() {
            let media = self.album_item_media(item)?;
            let mut sf: Vec<(&str, TlValue)> = vec![
                ("media", object(media)),
                ("random_id", long(random_i64())),
                ("message", string(if idx == 0 { caption.clone() } else { String::new() })),
            ];
            if idx == 0 && !ents.is_empty() {
                sf.push(("entities", vec(ents.clone())));
            }
            singles.push(object(obj("inputSingleMedia", sf)));
        }
        let mut fields: Vec<(&str, TlValue)> = vec![
            ("peer", object(peer)),
            ("multi_media", vec(singles)),
        ];
        if let Some(reply) = req.get("reply_to") {
            let rname = reply.text_of("@type");
            if rname == "inputMessageReplyToMessage" || rname == "messageReplyToMessage" {
                let mid = j_i32(reply, "message_id");
                if mid > 0 {
                    fields.push(("reply_to", object(obj("inputReplyToMessage", vec![("reply_to_msg_id", int(mid))]))));
                }
            }
        }
        let mut request = obj("messages.sendMultiMedia", fields);
        if chat_id < -1_000_000_000_000 {
            if let Some(rec) = self.chats.get(&chat_id).cloned() {
                for (k, v) in request.fields.iter_mut() {
                    if k == "peer" { *v = object(input_peer_channel(rec.inner_id, rec.access_hash)); }
                }
            }
        }
        let res = self.call(request)?;
        let mut out: Vec<Json> = Vec::new();
        for v in res.get_vec("updates").unwrap_or(&[]) {
            if let TlValue::Object(uo) = v {
                if let Some(m) = uo.get_obj("message") {
                    out.push(self.ingest_tl_message(m, true));
                }
            }
        }
        Ok(Json::obj(vec![
            ("@type", "messages".into()),
            ("total_count", (out.len() as i32).into()),
            ("messages", Json::Arr(out)),
        ]))
    }
}

impl NativeAccount {
    fn enter_password_state(&mut self) -> Result<(), RpcError> {
        let call = obj("account.getPassword", vec![]);
        let res = self.call(call)?;
        if !res.get_bool("has_password") {
            return Err(RpcError::new(400, "账号需要密码验证，但 Telegram 未返回密码状态"));
        }
        let algo = res.get_obj("current_algo").cloned();
        let b = res.get_bytes("srp_B");
        let srp_id = res.get_i64("srp_id");
        if algo.is_none() || b.is_empty() {
            return Err(RpcError::new(400, "账号密码状态不完整，请稍后重试"));
        }
        self.password_algo = algo;
        self.password_srp_b = b;
        self.password_srp_id = srp_id;
        let hint = res.get_str("hint");
        self.password_hint = hint.clone();
        self.emit_auth_state("authorizationStateWaitPassword", vec![("password_hint", hint.into())]);
        Ok(())
    }

    fn auth_check_password(&mut self, req: &Json) -> Result<Json, RpcError> {
        let password = req.text_of("password");
        let algo = self.password_algo.clone().ok_or_else(|| RpcError::new(400, "尚未进入密码验证阶段，请重新登录"))?;
        let (a_pad, m1) = crate::mtproto::srp::calc_check_password(&algo, &password, &self.password_srp_b)
            .map_err(|e| RpcError::new(400, e))?;
        let check = obj("inputCheckPasswordSRP", vec![
            ("srp_id", long(self.password_srp_id)),
            ("A", bytes(a_pad)),
            ("M1", bytes(m1)),
        ]);
        let call = obj("auth.checkPassword", vec![("password", object(check))]);
        let res = match self.client.as_mut().ok_or_else(|| RpcError::new(401, "尚未连接 Telegram"))?.call(&call) {
            Ok(r) => r,
            Err(e) => return Err(e),
        };
        if let Some(auth) = res.get_obj("authorization") {
            self.finish_auth(auth)?;
            return Ok(empty_ok());
        }
        // 某些返回不包 authorization 层
        if schema().ctor_name(res.ctor).unwrap_or("") == "auth.authorization" {
            self.finish_auth(&res)?;
            return Ok(empty_ok());
        }
        Err(RpcError::new(400, "密码验证失败"))
    }
}

impl NativeAccount {
    fn get_user_full_info(&mut self, req: &Json) -> Result<Json, RpcError> {
        let uid = j_i64(req, "user_id");
        let input = if uid == 0 || uid == self.me_id {
            input_user_self()
        } else {
            let hash = self.users.get(&uid).map(|u| u.access_hash).unwrap_or(0);
            input_user(uid, hash)
        };
        let call = obj("users.getFullUser", vec![("id", object(input))]);
        let res = self.call(call)?;
        self.handle_common_result(&res);
        let full = res.get_obj("full_user").cloned();
        let bio = full.as_ref().map(|f| formatted_text(&f.get_str("about"), None)).unwrap_or(Json::Null);
        let is_blocked = full.as_ref().map(|f| f.get_bool("blocked")).unwrap_or(false);
        let can_be_called = full.as_ref().map(|f| f.get_bool("phone_calls_available")).unwrap_or(false);
        let can_video = full.as_ref().map(|f| f.get_bool("video_calls_available")).unwrap_or(false);
        Ok(Json::obj(vec![
            ("@type", "userFullInfo".into()),
            ("bio", bio),
            ("can_be_called", can_be_called.into()),
            ("supports_video_calls", can_video.into()),
            ("has_private_forwards", false.into()),
            ("has_restricted_voice_and_video_note_messages", false.into()),
            ("has_pinned_messages", false.into()),
            ("is_blocked", is_blocked.into()),
            ("can_be_edited", false.into()),
            ("can_change_info", false.into()),
            ("can_change_phone_number", Json::Bool(uid == self.me_id)),
            ("can_set_username", Json::Bool(uid == self.me_id)),
            ("group_in_common_count", 0.into()),
            ("personal_chat_id", 0.into()),
            ("bot_info", Json::Null),
        ]))
    }

    fn call_bytes_checked(&mut self, request: &TlObject) -> Result<Vec<u8>, RpcError> {
        if self.client.is_none() {
            self.reconnect_client()?;
        }
        let mut last_err: Option<RpcError> = None;
        for attempt in 0..2 {
            let res = {
                let c = match self.client.as_mut() {
                    Some(c) => c,
                    None => return Err(RpcError::new(401, "尚未连接 Telegram，请先登录或稍后重试")),
                };
                c.call_raw(request)
            };
            match res {
                Ok(bytes) => return Ok(bytes),
                Err(e) if attempt == 0 && Self::is_reconnectable_error(&e) => {
                    last_err = Some(e);
                    self.reconnect_client()?;
                }
                Err(e) => {
                    if Self::is_auth_invalid_error(&e) {
                        self.handle_session_expired(&e);
                    }
                    return Err(e);
                }
            }
        }
        Err(last_err.unwrap_or_else(|| RpcError::new(-1, "请求重试次数过多")))
    }

    fn call_ignore(&mut self, request: &TlObject) -> Result<(), RpcError> {
        self.call_bytes_checked(request)?;
        Ok(())
    }

    fn call_bool(&mut self, request: &TlObject) -> Result<bool, RpcError> {
        let bytes = self.call_bytes_checked(request)?;
        match crate::mtproto::schema::deserialize_typed("Bool", &bytes) {
            Ok(TlValue::Bool(v)) => Ok(v),
            _ => Ok(true),
        }
    }

    fn get_my_profile(&mut self) -> Result<Json, RpcError> {
        let mut me = self.get_me()?;
        let uid = self.me_id;
        if uid > 0 {
            if let Ok(res) = self.call(obj("users.getFullUser", vec![("id", object(input_user_self()))])) {
                if let Some(full) = res.get_obj("full_user") {
                    let about = full.get_str("about");
                    me.set("bio", formatted_text(&about, None));
                    if let Some(b) = full.get_obj("birthday") {
                        let mut fields: Vec<(&str, Json)> = vec![
                            ("@type", "birthday".into()),
                            ("day", b.get_i32("day").into()),
                            ("month", b.get_i32("month").into()),
                        ];
                        let year = b.get_i32("year");
                        if year > 0 {
                            fields.push(("year", year.into()));
                        }
                        me.set("birthday", Json::obj(fields));
                    } else {
                        me.set("birthday", Json::Null);
                    }
                }
            }
        }
        let (mut color_id, mut editable) = (-1i64, String::new());
        if let Some(u) = self.users.get(&uid).map(|r| r.raw.clone()).or_else(|| self.pending_me.clone()) {
            if let Some(c) = u.get_obj("profile_color").or_else(|| u.get_obj("color")) {
                if let Some(v) = c.get("color") {
                    color_id = match v {
                        TlValue::Int(i) => *i as i64,
                        TlValue::Long(i) => *i,
                        _ => color_id,
                    };
                }
            }
            if let Some(list) = u.get_vec("usernames") {
                for item in list {
                    if let TlValue::Object(o) = item {
                        if ctor_is(o, "username") && o.get_bool("editable") {
                            editable = o.get_str("username");
                            break;
                        }
                    }
                }
            }
            if editable.is_empty() {
                editable = u.get_str("username");
            }
        }
        me.set("color_id", color_id.into());
        me.set("editable_username", editable.into());
        Ok(me)
    }

    fn update_birthday(&mut self, req: &Json) -> Result<Json, RpcError> {
        let day = req.get("day").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        let month = req.get("month").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        let year = req.get("year").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        let call = if day <= 0 || month <= 0 {
            obj("account.updateBirthday", vec![])
        } else {
            if !(1..=12).contains(&month) || !(1..=31).contains(&day) {
                return Err(RpcError::new(400, "出生日期无效"));
            }
            let mut bf: Vec<(&str, TlValue)> = vec![("day", int(day)), ("month", int(month))];
            if year > 0 {
                bf.push(("year", int(year)));
            }
            obj("account.updateBirthday", vec![("birthday", object(obj("birthday", bf)))])
        };
        self.call_ignore(&call)?;
        Ok(empty_ok())
    }

    fn update_profile_color(&mut self, req: &Json) -> Result<Json, RpcError> {
        let color_id = req.get("color_id").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        if !(0..=15).contains(&color_id) {
            return Err(RpcError::new(400, "颜色编号无效"));
        }
        let color = obj("peerColor", vec![("color", int(color_id))]);
        let call = obj("account.updateColor", vec![
            ("for_profile", bool_val(true)),
            ("color", object(color)),
        ]);
        self.call_ignore(&call)?;
        Ok(empty_ok())
    }

    fn update_username(&mut self, req: &Json) -> Result<Json, RpcError> {
        let username = req.text_of("username").trim().trim_start_matches('@').to_string();
        if !username.is_empty() {
            let len = username.chars().count();
            if !(5..=32).contains(&len) || !username.chars().all(|c| c.is_ascii_alphanumeric() || c == '_') {
                return Err(RpcError::new(400, "用户名需要 5 到 32 位字母、数字或下划线"));
            }
            let check = obj("account.checkUsername", vec![("username", string(username.clone()))]);
            if !self.call_bool(&check)? {
                return Err(RpcError::new(400, "该用户名已被占用或不可用"));
            }
        }
        let call = obj("account.updateUsername", vec![("username", string(username))]);
        let res = self.call(call)?;
        if ctor_is(&res, "user") {
            self.pending_me = Some(res.clone());
            self.ingest_user(&res);
        }
        Ok(empty_ok())
    }

    fn send_change_phone_code(&mut self, req: &Json) -> Result<Json, RpcError> {
        let phone = req.text_of("phone_number").trim().to_string();
        if phone.is_empty() || !phone.chars().any(|c| c.is_ascii_digit()) {
            return Err(RpcError::new(400, "请输入新的手机号"));
        }
        let settings = obj("codeSettings", vec![]);
        let call = obj("account.sendChangePhoneCode", vec![
            ("phone_number", string(phone.clone())),
            ("settings", object(settings)),
        ]);
        let res = self.call(call)?;
        let hash = res.get_str("phone_code_hash");
        if hash.is_empty() {
            return Err(RpcError::new(400, "未能发送换号验证码"));
        }
        let mut code_len = 5i32;
        if let Some(t) = res.get_obj("type") {
            let l = t.get_i32("length");
            if l > 0 { code_len = l; }
        }
        Ok(Json::obj(vec![
            ("@type", "sentCode".into()),
            ("phone_number", phone.into()),
            ("phone_code_hash", hash.into()),
            ("code_length", code_len.into()),
        ]))
    }

    fn change_phone(&mut self, req: &Json) -> Result<Json, RpcError> {
        let phone = req.text_of("phone_number").trim().to_string();
        let hash = req.text_of("phone_code_hash");
        let code = req.text_of("code").trim().to_string();
        if phone.is_empty() || hash.is_empty() || code.is_empty() {
            return Err(RpcError::new(400, "请填写手机号、验证码哈希和验证码"));
        }
        let call = obj("account.changePhone", vec![
            ("phone_number", string(phone)),
            ("phone_code_hash", string(hash)),
            ("phone_code", string(code)),
        ]);
        let res = self.call(call)?;
        if ctor_is(&res, "user") {
            self.pending_me = Some(res.clone());
            self.ingest_user(&res);
        }
        Ok(empty_ok())
    }

    fn send_login_email_code(&mut self, req: &Json) -> Result<Json, RpcError> {
        let email = req.text_of("email").trim().to_string();
        if email.is_empty() || !email.contains('@') || !email.contains('.') {
            return Err(RpcError::new(400, "请输入有效的邮箱地址"));
        }
        let purpose = obj("emailVerifyPurposeLoginChange", vec![]);
        let call = obj("account.sendVerifyEmailCode", vec![
            ("purpose", object(purpose)),
            ("email", string(email)),
        ]);
        let res = self.call(call)?;
        let pattern = res.get_str("email_pattern");
        let length = res.get_i32("length").max(4);
        Ok(Json::obj(vec![
            ("@type", "sentEmailCode".into()),
            ("email_pattern", pattern.into()),
            ("length", length.into()),
        ]))
    }

    fn verify_login_email_code(&mut self, req: &Json) -> Result<Json, RpcError> {
        let code = req.text_of("code").trim().to_string();
        if code.is_empty() {
            return Err(RpcError::new(400, "请输入邮箱验证码"));
        }
        let purpose = obj("emailVerifyPurposeLoginChange", vec![]);
        let verification = obj("emailVerificationCode", vec![("code", string(code))]);
        let call = obj("account.verifyEmail", vec![
            ("purpose", object(purpose)),
            ("verification", object(verification)),
        ]);
        let res = self.call(call)?;
        let email = res.get_str("email");
        Ok(Json::obj(vec![
            ("@type", "ok".into()),
            ("email", email.into()),
        ]))
    }

    fn get_passkeys(&mut self) -> Result<Json, RpcError> {
        let res = self.call(obj("account.getPasskeys", vec![]))?;
        let mut out = Vec::new();
        for v in res.get_vec("passkeys").unwrap_or(&[]) {
            if let TlValue::Object(p) = v {
                out.push(Json::obj(vec![
                    ("@type", "passkey".into()),
                    ("id", p.get_str("id").into()),
                    ("name", p.get_str("name").into()),
                    ("date", p.get_i32("date").into()),
                    ("last_usage_date", p.get_i32("last_usage_date").into()),
                ]));
            }
        }
        Ok(Json::obj(vec![
            ("@type", "passkeys".into()),
            ("passkeys", Json::Arr(out)),
        ]))
    }

    fn add_passkey(&mut self) -> Result<Json, RpcError> {
        use ring::rand::{SecureRandom, SystemRandom};
        use ring::signature::{EcdsaKeyPair, KeyPair, ECDSA_P256_SHA256_ASN1_SIGNING};

        let res = self.call(obj("account.initPasskeyRegistration", vec![]))?;
        let raw_options = res
            .get_obj("options")
            .map(|o| o.get_str("data"))
            .unwrap_or_default();
        if raw_options.trim().is_empty() {
            return Err(RpcError::new(500, "通行密钥注册选项为空"));
        }
        let parsed = parse_json(&raw_options).map_err(|e| RpcError::new(500, format!("通行密钥注册选项无效：{e}")))?;
        let options = parsed.get("publicKey").unwrap_or(&parsed);
        let challenge = options.text_of("challenge");
        if challenge.is_empty() {
            return Err(RpcError::new(500, "通行密钥注册选项缺少 challenge"));
        }
        let rp_id = options
            .get("rp")
            .and_then(|v| v.get("id"))
            .and_then(|v| v.as_str())
            .filter(|s| !s.is_empty())
            .unwrap_or("telegram.org")
            .to_string();

        let rng = SystemRandom::new();
        let pkcs8 = EcdsaKeyPair::generate_pkcs8(&ECDSA_P256_SHA256_ASN1_SIGNING, &rng)
            .map_err(|_| RpcError::new(500, "生成通行密钥失败"))?;
        let key_pair = EcdsaKeyPair::from_pkcs8(&ECDSA_P256_SHA256_ASN1_SIGNING, pkcs8.as_ref(), &rng)
            .map_err(|_| RpcError::new(500, "加载通行密钥失败"))?;
        let public_key = key_pair.public_key().as_ref();
        if public_key.len() != 65 || public_key[0] != 0x04 {
            return Err(RpcError::new(500, "通行密钥公钥格式异常"));
        }
        let x = &public_key[1..33];
        let y = &public_key[33..65];

        let mut cred_id = [0u8; 32];
        rng.fill(&mut cred_id).map_err(|_| RpcError::new(500, "生成通行密钥编号失败"))?;
        let cred_id_b64 = base64_encode(&cred_id).trim_end_matches('=').replace('+', "-").replace('/', "_");

        let origin = format!("https://{rp_id}");
        let client_data_json = Json::obj(vec![
            ("type", Json::Str("webauthn.create".into())),
            ("challenge", Json::Str(challenge)),
            ("origin", Json::Str(origin)),
            ("crossOrigin", Json::Bool(false)),
        ])
        .to_json_string();

        let rp_hash = ring::digest::digest(&ring::digest::SHA256, rp_id.as_bytes());
        let mut cose = Vec::with_capacity(77);
        cose.extend_from_slice(&[0xA5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21, 0x58, 0x20]);
        cose.extend_from_slice(x);
        cose.extend_from_slice(&[0x22, 0x58, 0x20]);
        cose.extend_from_slice(y);

        let mut auth_data = Vec::with_capacity(32 + 4 + 16 + 2 + cred_id.len() + cose.len());
        auth_data.extend_from_slice(rp_hash.as_ref());
        auth_data.extend_from_slice(&[0x45, 0x00, 0x00, 0x00, 0x00]);
        auth_data.extend_from_slice(&[0u8; 16]);
        auth_data.extend_from_slice(&(cred_id.len() as u16).to_be_bytes());
        auth_data.extend_from_slice(&cred_id);
        auth_data.extend_from_slice(&cose);

        let mut attestation = Vec::with_capacity(auth_data.len() + 48);
        attestation.extend_from_slice(&[0xA3, 0x63]);
        attestation.extend_from_slice(b"fmt");
        attestation.extend_from_slice(&[0x64]);
        attestation.extend_from_slice(b"none");
        attestation.extend_from_slice(&[0x67]);
        attestation.extend_from_slice(b"attStmt");
        attestation.extend_from_slice(&[0xA0, 0x68]);
        attestation.extend_from_slice(b"authData");
        if auth_data.len() < 24 {
            attestation.push(0x40 + auth_data.len() as u8);
        } else if auth_data.len() < 256 {
            attestation.extend_from_slice(&[0x58, auth_data.len() as u8]);
        } else {
            attestation.extend_from_slice(&[0x59, (auth_data.len() >> 8) as u8, auth_data.len() as u8]);
        }
        attestation.extend_from_slice(&auth_data);

        let credential = obj("inputPasskeyCredentialPublicKey", vec![
            ("id", string(&cred_id_b64)),
            ("raw_id", string(&cred_id_b64)),
            ("response", object(obj("inputPasskeyResponseRegister", vec![
                ("client_data", object(obj("dataJSON", vec![("data", string(client_data_json))]))),
                ("attestation_data", bytes(attestation)),
            ]))),
        ]);
        let res = self.call(obj("account.registerPasskey", vec![("credential", object(credential))]))?;
        Ok(Json::obj(vec![
            ("@type", "passkey".into()),
            ("id", res.get_str("id").into()),
            ("name", res.get_str("name").into()),
            ("date", res.get_i32("date").into()),
            ("last_usage_date", res.get_i32("last_usage_date").into()),
        ]))
    }

    fn delete_passkey(&mut self, req: &Json) -> Result<Json, RpcError> {
        let id = req.text_of("passkey_id");
        if id.is_empty() {
            return Err(RpcError::new(400, "缺少通行密钥编号"));
        }
        let call = obj("account.deletePasskey", vec![("id", string(id))]);
        self.call_ignore(&call)?;
        Ok(empty_ok())
    }

    fn ingest_story_entities(&mut self, res: &TlObject) -> (HashMap<i64, TlObject>, HashMap<i64, TlObject>) {
        let mut users = HashMap::new();
        for v in res.get_vec("users").unwrap_or(&[]) {
            if let TlValue::Object(u) = v {
                users.insert(u.get_i64("id"), u.clone());
                self.ingest_user(u);
            }
        }
        let mut chats = HashMap::new();
        for v in res.get_vec("chats").unwrap_or(&[]) {
            if let TlValue::Object(c) = v {
                let name = schema().ctor_name(c.ctor).unwrap_or("");
                if name == "channel" || name == "channelForbidden" {
                    chats.insert(c.get_i64("id"), c.clone());
                    self.ingest_channel(c, None);
                }
            }
        }
        (users, chats)
    }

    fn story_media_fields(media: &TlObject) -> Option<(String, i64, i64, i32, i32, i32)> {
        let name = schema().ctor_name(media.ctor).unwrap_or("");
        match name {
            "messageMediaPhoto" => {
                let photo = media.get_obj("photo")?;
                if ctor_is(photo, "photoEmpty") { return None; }
                let id = photo.get_i64("id");
                if id == 0 { return None; }
                let (mut w, mut h) = (0i32, 0i32);
                for s in photo.get_vec("sizes").unwrap_or(&[]) {
                    if let TlValue::Object(so) = s {
                        let sw = so.get_i32("w");
                        let sh = so.get_i32("h");
                        if sw > 0 && sh > 0 && (sw as i64 * sh as i64) > (w as i64 * h as i64) {
                            w = sw;
                            h = sh;
                        }
                    }
                }
                Some(("photo".into(), id, id, w, h, 0))
            }
            "messageMediaDocument" => {
                let doc = media.get_obj("document")?;
                if ctor_is(doc, "documentEmpty") { return None; }
                let id = doc.get_i64("id");
                if id == 0 { return None; }
                let mime = doc.get_str("mime_type");
                let mut w = 0i32;
                let mut h = 0i32;
                let mut dur = 0i32;
                let mut is_video = mime.starts_with("video/");
                for attr in doc.get_vec("attributes").unwrap_or(&[]) {
                    if let TlValue::Object(a) = attr {
                        if ctor_is(a, "documentAttributeVideo") {
                            is_video = true;
                            w = a.get_i32("w");
                            h = a.get_i32("h");
                            dur = match a.get("duration") {
                                Some(TlValue::Double(d)) => *d as i32,
                                Some(TlValue::Int(i)) => *i,
                                _ => 0,
                            };
                        }
                    }
                }
                let thumb = if id > 0 { -id } else { id };
                Some((if is_video { "video".into() } else { "photo".into() }, id, thumb, w, h, dur))
            }
            _ => None,
        }
    }

    fn story_item_json(&mut self, item: &TlObject, _now: i32) -> Option<Json> {
        if !ctor_is(item, "storyItem") { return None; }
        let media = item.get_obj("media")?;
        let (kind, file_id, thumb_fid, w, h, dur) = Self::story_media_fields(media)?;
        self.register_media_files(media);
        let out = item.get_bool("out");
        let privacy = if item.get_bool("close_friends") {
            "close_friends"
        } else if let Some(rules) = item.get_vec("privacy") {
            let mut p = "public";
            for r in rules {
                if let TlValue::Object(o) = r {
                    match schema().ctor_name(o.ctor).unwrap_or("") {
                        "privacyValueAllowCloseFriends" => { p = "close_friends"; break; }
                        "privacyValueAllowContacts" => { p = "contacts"; }
                        "privacyValueAllowUsers" | "privacyValueAllowChatParticipants" => {
                            if p == "public" { p = "selected"; }
                        }
                        _ => {}
                    }
                }
            }
            p
        } else {
            "public"
        };
        let views = item.get_obj("views");
        let views_count = views.map(|v| v.get_i32("views_count")).unwrap_or(0);
        let mut reactions_count = views.map(|v| v.get_i32("reactions_count")).unwrap_or(0);
        if reactions_count == 0 {
            reactions_count = views.and_then(|v| v.get_vec("reactions")).map(|v| v.len() as i32).unwrap_or(0);
        }
        let sent_reaction = item.get_obj("sent_reaction").and_then(|r| {
            match schema().ctor_name(r.ctor).unwrap_or("") {
                "reactionEmoji" => {
                    let e = r.get_str("emoticon");
                    if e.is_empty() { None } else { Some(e) }
                }
                "reactionCustomEmoji" => Some("❤️".to_string()),
                _ => None,
            }
        }).unwrap_or_default();
        let mut fields: Vec<(&str, Json)> = vec![
            ("@type", "story".into()),
            ("id", item.get_i32("id").into()),
            ("date", item.get_i32("date").into()),
            ("expire_date", item.get_i32("expire_date").into()),
            ("pinned", item.get_bool("pinned").into()),
            ("out", out.into()),
            ("can_reply", (!out).into()),
            ("caption", item.get_str("caption").into()),
            ("kind", kind.into()),
            ("file_id", file_id.into()),
            ("thumbnail_file_id", thumb_fid.into()),
            ("width", w.into()),
            ("height", h.into()),
            ("duration", dur.into()),
            ("privacy", privacy.into()),
            ("views_count", views_count.into()),
            ("reactions_count", reactions_count.into()),
            ("sent_reaction", sent_reaction.into()),
        ];
        if item.get_bool("public") {
            fields.push(("is_public", true.into()));
        } else {
            fields.push(("is_public", (privacy == "public").into()));
        }
        Some(Json::obj(fields))
    }

    fn story_peer_json(&mut self, ps: &TlObject, users: &HashMap<i64, TlObject>, chats: &HashMap<i64, TlObject>, now: i32) -> Option<Json> {
        let peer = ps.get_obj("peer")?;
        let chat_id = peer_chat_id(peer);
        if chat_id == 0 { return None; }
        let mut title = String::new();
        let mut username = String::new();
        let mut photo_fid = 0i64;
        if chat_id > 0 {
            if let Some(u) = users.get(&chat_id).or_else(|| self.users.get(&chat_id).map(|r| &r.raw)) {
                title = format!("{} {}", u.get_str("first_name"), u.get_str("last_name")).trim().to_string();
                username = if !u.get_str("username").is_empty() { u.get_str("username") } else {
                    u.get_vec("usernames").and_then(|v| v.iter().find_map(|x| match x {
                        TlValue::Object(o) if ctor_is(o, "username") && !o.get_str("username").is_empty() => Some(o.get_str("username")),
                        _ => None,
                    })).unwrap_or_default()
                };
                photo_fid = u.get_obj("photo").map(|p| p.get_i64("photo_id")).unwrap_or(0);
            }
        } else if chat_id < -1_000_000_000_000 {
            let cid = -1_000_000_000_000i64 - chat_id;
            if let Some(c) = chats.get(&cid).or_else(|| self.chats.get(&chat_id).map(|r| &r.raw)) {
                title = c.get_str("title");
                username = c.get_str("username");
                photo_fid = c.get_obj("photo").map(|p| p.get_i64("photo_id")).unwrap_or(0);
            }
        } else if chat_id < 0 {
            title = format!("群组 {}", -chat_id);
        }
        if title.is_empty() { title = format!("用户 {}", chat_id); }
        let mut items = Vec::new();
        for v in ps.get_vec("stories").unwrap_or(&[]) {
            if let TlValue::Object(it) = v {
                if let Some(j) = self.story_item_json(it, now) {
                    items.push(j);
                }
            }
        }
        Some(Json::obj(vec![
            ("@type", "storyPeer".into()),
            ("chat_id", chat_id.into()),
            ("title", title.into()),
            ("username", username.into()),
            ("photo_file_id", photo_fid.into()),
            ("is_self", (chat_id == self.me_id).into()),
            ("max_read_id", ps.get_i32("max_read_id").into()),
            ("stories", Json::Arr(items)),
        ]))
    }

    fn self_story_peer_json(&self) -> Json {
        let raw = self.users.get(&self.me_id).map(|r| r.raw.clone()).or_else(|| self.pending_me.clone());
        let (title, username, photo_fid) = if let Some(u) = raw {
            let t = format!("{} {}", u.get_str("first_name"), u.get_str("last_name")).trim().to_string();
            (if t.is_empty() { "我的动态".to_string() } else { t }, u.get_str("username"), u.get_obj("photo").map(|p| p.get_i64("photo_id")).unwrap_or(0))
        } else {
            ("我的动态".to_string(), String::new(), 0)
        };
        Json::obj(vec![
            ("@type", "storyPeer".into()),
            ("chat_id", self.me_id.into()),
            ("title", title.into()),
            ("username", username.into()),
            ("photo_file_id", photo_fid.into()),
            ("is_self", true.into()),
            ("max_read_id", 0.into()),
            ("stories", Json::Arr(vec![])),
        ])
    }

    fn story_input_peer(&self, chat_id: i64) -> Option<TlObject> {
        if chat_id > 0 {
            if chat_id == self.me_id {
                Some(input_peer_self())
            } else {
                let hash = self.users.get(&chat_id).map(|u| u.access_hash).unwrap_or(0);
                Some(input_peer_user(chat_id, hash))
            }
        } else if chat_id < -1_000_000_000_000 {
            let rec = self.chats.get(&chat_id)?;
            Some(input_peer_channel(rec.inner_id, rec.access_hash))
        } else if chat_id < 0 {
            Some(input_peer_chat(-chat_id))
        } else {
            None
        }
    }

    fn chat_input_peer(&self, chat_id: i64) -> Option<TlObject> {
        if let Some(rec) = self.chats.get(&chat_id) {
            if rec.kind == 2 {
                return Some(input_peer_channel(rec.inner_id, rec.access_hash));
            }
            if rec.kind == 1 {
                return Some(input_peer_chat(rec.inner_id));
            }
        }
        self.story_input_peer(chat_id)
    }

    fn get_forum_topics(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let peer = self.chat_input_peer(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在，请先加载会话列表"))?;
        let query = req.text_of("query");
        let offset_date = req.get("offset_date").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        let offset_id = req.get("offset_id").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        let offset_topic = req.get("offset_topic").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        let limit = req.get("limit").and_then(|v| v.as_i64()).unwrap_or(30).clamp(1, 100) as i32;
        let mut fields: Vec<(&str, TlValue)> = vec![
            ("peer", object(peer)),
            ("offset_date", int(offset_date)),
            ("offset_id", int(offset_id)),
            ("offset_topic", int(offset_topic)),
            ("limit", int(limit)),
        ];
        if !query.trim().is_empty() {
            fields.push(("q", string(query.trim().to_string())));
        }
        let res = self.call(obj("messages.getForumTopics", fields))?;
        let _ = self.ingest_story_entities(&res);
        let mut msgs: HashMap<i32, Json> = HashMap::new();
        for v in res.get_vec("messages").unwrap_or(&[]) {
            if let TlValue::Object(m) = v {
                let name = schema().ctor_name(m.ctor).unwrap_or("");
                if name == "message" || name == "messageService" {
                    let id = m.get_i32("id");
                    if id > 0 {
                        msgs.insert(id, self.message_json_cached(m));
                    }
                }
            }
        }
        let mut topics = Vec::new();
        for v in res.get_vec("topics").unwrap_or(&[]) {
            if let TlValue::Object(t) = v {
                let name = schema().ctor_name(t.ctor).unwrap_or("");
                if name != "forumTopic" { continue; }
                let id = t.get_i32("id");
                let top_id = t.get_i32("top_message");
                let last = msgs.get(&top_id).cloned().unwrap_or(Json::Null);
                let mut tf: Vec<(&str, Json)> = vec![
                    ("@type", "forumTopic".into()),
                    ("id", id.into()),
                    ("date", t.get_i32("date").into()),
                    ("title", t.get_str("title").into()),
                    ("icon_color", t.get_i32("icon_color").into()),
                    ("icon_emoji_id", t.get_i64("icon_emoji_id").into()),
                    ("top_message_id", top_id.into()),
                    ("unread_count", t.get_i32("unread_count").into()),
                    ("unread_mentions_count", t.get_i32("unread_mentions_count").into()),
                    ("read_inbox_max_id", t.get_i32("read_inbox_max_id").into()),
                    ("read_outbox_max_id", t.get_i32("read_outbox_max_id").into()),
                    ("closed", t.get_bool("closed").into()),
                    ("pinned", t.get_bool("pinned").into()),
                    ("hidden", t.get_bool("hidden").into()),
                    ("is_my", t.get_bool("my").into()),
                    ("is_general", (id == 1).into()),
                    ("last_message", last),
                ];
                if t.get_bool("title_missing") { tf.push(("title_missing", true.into())); }
                topics.push(Json::obj(tf));
            }
        }
        let count = res.get_i32("count");
        Ok(Json::obj(vec![
            ("@type", "forumTopics".into()),
            ("count", (if count > 0 { count } else { topics.len() as i32 }).into()),
            ("topics", Json::Arr(topics)),
            ("order_by_create_date", res.get_bool("order_by_create_date").into()),
        ]))
    }

    fn create_forum_topic(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let title = req.text_of("title").trim().to_string();
        if title.is_empty() {
            return Err(RpcError::new(400, "话题名称不能为空"));
        }
        let peer = self.chat_input_peer(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在，请先加载会话列表"))?;
        let call = obj("messages.createForumTopic", vec![
            ("peer", object(peer)),
            ("title", string(title)),
            ("random_id", long(random_i64())),
        ]);
        let res = self.call(call)?;
        self.process_updates_result(&res);
        Ok(empty_ok())
    }

    fn toggle_forum_topic_pinned(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let topic_id = j_i32(req, "topic_id");
        let pinned = req.get("pinned").and_then(|v| v.as_bool()).unwrap_or(true);
        let peer = self.chat_input_peer(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在，请先加载会话列表"))?;
        let call = obj("messages.updatePinnedForumTopic", vec![
            ("peer", object(peer)),
            ("topic_id", int(topic_id)),
            ("pinned", bool_val(pinned)),
        ]);
        let res = self.call(call)?;
        self.process_updates_result(&res);
        Ok(empty_ok())
    }

    fn set_forum_topic_closed(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let topic_id = j_i32(req, "topic_id");
        let closed = req.get("closed").and_then(|v| v.as_bool()).unwrap_or(false);
        let peer = self.chat_input_peer(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在，请先加载会话列表"))?;
        let call = obj("messages.editForumTopic", vec![
            ("peer", object(peer)),
            ("topic_id", int(topic_id)),
            ("closed", bool_val(closed)),
        ]);
        let res = self.call(call)?;
        self.process_updates_result(&res);
        Ok(empty_ok())
    }

    fn get_all_stories(&mut self) -> Result<Json, RpcError> {
        let res = self.call(obj("stories.getAllStories", vec![]))?;
        if ctor_is(&res, "stories.allStoriesNotModified") {
            return Ok(Json::obj(vec![
                ("@type", "stories".into()),
                ("peers", Json::Arr(vec![self.self_story_peer_json()])),
            ]));
        }
        let (users, chats) = self.ingest_story_entities(&res);
        let now = now_secs();
        let mut groups: Vec<Json> = Vec::new();
        let mut has_self = false;
        for v in res.get_vec("peer_stories").unwrap_or(&[]) {
            if let TlValue::Object(ps) = v {
                if let Some(j) = self.story_peer_json(ps, &users, &chats, now) {
                    let is_self = j.get("chat_id").and_then(|c| c.as_i64()).unwrap_or(0) == self.me_id;
                    let count = j.get("stories").and_then(|s| s.as_arr()).map(|a| a.len()).unwrap_or(0);
                    if is_self {
                        has_self = true;
                        groups.insert(0, j);
                    } else if count > 0 {
                        groups.push(j);
                    }
                }
            }
        }
        if !has_self {
            groups.insert(0, self.self_story_peer_json());
        }
        Ok(Json::obj(vec![
            ("@type", "stories".into()),
            ("peers", Json::Arr(groups)),
        ]))
    }

    fn get_peer_stories(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let peer = self.story_input_peer(chat_id).ok_or_else(|| RpcError::new(404, "动态用户不存在，请重新加载动态"))?;
        let res = self.call(obj("stories.getPeerStories", vec![("peer", object(peer))]))?;
        let (users, chats) = self.ingest_story_entities(&res);
        let ps = res.get_obj("stories").ok_or_else(|| RpcError::new(404, "未获取到该用户的动态"))?;
        let now = now_secs();
        let j = self.story_peer_json(ps, &users, &chats, now).ok_or_else(|| RpcError::new(404, "未获取到该用户的动态"))?;
        Ok(j)
    }

    fn story_list_response(&mut self, res: &TlObject) -> Json {
        let _ = self.ingest_story_entities(res);
        let now = now_secs();
        let mut list = Vec::new();
        let mut pinned = Vec::new();
        for v in res.get_vec("stories").unwrap_or(&[]) {
            if let TlValue::Object(it) = v {
                if let Some(j) = self.story_item_json(it, now) {
                    list.push(j);
                }
            }
        }
        for v in res.get_vec("pinned_to_top").unwrap_or(&[]) {
            match v {
                TlValue::Int(i) => pinned.push(Json::from(*i as i64)),
                TlValue::Long(i) => pinned.push(Json::from(*i)),
                _ => {}
            }
        }
        Json::obj(vec![
            ("@type", "stories".into()),
            ("stories", Json::Arr(list)),
            ("pinned_to_top", Json::Arr(pinned)),
        ])
    }

    fn get_pinned_stories(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let peer = self.story_input_peer(chat_id).ok_or_else(|| RpcError::new(404, "动态用户不存在，请重新加载动态"))?;
        let offset_id = req.get("offset_id").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        let limit = req.get("limit").and_then(|v| v.as_i64()).unwrap_or(30).clamp(1, 100) as i32;
        let res = self.call(obj("stories.getPinnedStories", vec![
            ("peer", object(peer)),
            ("offset_id", int(offset_id)),
            ("limit", int(limit)),
        ]))?;
        Ok(self.story_list_response(&res))
    }

    fn get_stories_archive(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let peer = self.story_input_peer(chat_id).ok_or_else(|| RpcError::new(404, "动态用户不存在，请重新加载动态"))?;
        let offset_id = req.get("offset_id").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        let limit = req.get("limit").and_then(|v| v.as_i64()).unwrap_or(30).clamp(1, 100) as i32;
        let res = self.call(obj("stories.getStoriesArchive", vec![
            ("peer", object(peer)),
            ("offset_id", int(offset_id)),
            ("limit", int(limit)),
        ]))?;
        Ok(self.story_list_response(&res))
    }

    fn send_story(&mut self, req: &Json) -> Result<Json, RpcError> {
        let kind = req.text_of("media_type");
        let path = req.text_of("path");
        if path.is_empty() {
            return Err(RpcError::new(400, "缺少动态媒体文件"));
        }
        let pb = PathBuf::from(&path);
        let fname = pb.file_name().map(|s| s.to_string_lossy().to_string()).unwrap_or_else(|| "story.bin".into());
        let (_, input_file) = self.upload_local_file(&path, &fname)?;
        let media = if kind == "video" {
            let dur = req.get("duration").and_then(|v| v.as_i64()).unwrap_or(0) as f64;
            let w = req.get("width").and_then(|v| v.as_i64()).unwrap_or(720).max(1) as i32;
            let h = req.get("height").and_then(|v| v.as_i64()).unwrap_or(1280).max(1) as i32;
            let mime = {
                let m = req.text_of("mime");
                if m.is_empty() { "video/mp4".to_string() } else { m }
            };
            let attrs: Vec<TlValue> = vec![
                object(obj("documentAttributeFilename", vec![("file_name", string(fname))])),
                object(obj("documentAttributeVideo", vec![
                    ("duration", TlValue::Double(dur)),
                    ("w", int(w)),
                    ("h", int(h)),
                    ("supports_streaming", bool_val(true)),
                ])),
            ];
            obj("inputMediaUploadedDocument", vec![
                ("file", object(input_file)),
                ("mime_type", string(mime)),
                ("attributes", vec(attrs)),
            ])
        } else if kind == "photo" || kind.is_empty() {
            obj("inputMediaUploadedPhoto", vec![("file", object(input_file))])
        } else {
            return Err(RpcError::new(400, "动态仅支持图片或视频"));
        };
        let privacy = req.text_of("privacy");
        let rule = match privacy.as_str() {
            "contacts" => "inputPrivacyValueAllowContacts",
            "close_friends" => "inputPrivacyValueAllowCloseFriends",
            _ => "inputPrivacyValueAllowAll",
        };
        let rules = vec![object(obj(rule, vec![]))];
        let caption = req.text_of("caption");
        let mut fields: Vec<(&str, TlValue)> = vec![
            ("peer", object(input_peer_self())),
            ("media", object(media)),
            ("privacy_rules", vec(rules)),
            ("random_id", long(random_i64())),
        ];
        if !caption.trim().is_empty() {
            fields.push(("caption", string(caption)));
        }
        let period = req.get("period").and_then(|v| v.as_i64()).unwrap_or(86400).clamp(3600, 7 * 86400) as i32;
        fields.push(("period", int(period)));
        let res = self.call(obj("stories.sendStory", fields))?;
        self.process_updates_result(&res);
        Ok(empty_ok())
    }

    fn delete_story(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let story_id = j_i32(req, "story_id");
        let peer = self.story_input_peer(chat_id).ok_or_else(|| RpcError::new(404, "动态用户不存在，请重新加载动态"))?;
        let call = obj("stories.deleteStories", vec![
            ("peer", object(peer)),
            ("id", vec(vec![int(story_id)])),
        ]);
        self.call_ignore(&call)?;
        Ok(empty_ok())
    }

    fn toggle_story_pinned(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let story_id = j_i32(req, "story_id");
        let pinned = req.get("pinned").and_then(|v| v.as_bool()).unwrap_or(true);
        let peer = self.story_input_peer(chat_id).ok_or_else(|| RpcError::new(404, "动态用户不存在，请重新加载动态"))?;
        let call = obj("stories.togglePinned", vec![
            ("peer", object(peer)),
            ("id", vec(vec![int(story_id)])),
            ("pinned", bool_val(pinned)),
        ]);
        self.call_ignore(&call)?;
        Ok(empty_ok())
    }

    fn read_stories(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let max_id = j_i32(req, "max_id");
        if max_id <= 0 { return Ok(empty_ok()); }
        let peer = self.story_input_peer(chat_id).ok_or_else(|| RpcError::new(404, "动态用户不存在，请重新加载动态"))?;
        let call = obj("stories.readStories", vec![
            ("peer", object(peer)),
            ("max_id", int(max_id)),
        ]);
        self.call_ignore(&call)?;
        Ok(empty_ok())
    }

    fn react_story(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let story_id = j_i32(req, "story_id");
        let reaction = req.text_of("reaction");
        let peer = self.story_input_peer(chat_id).ok_or_else(|| RpcError::new(404, "动态用户不存在，请重新加载动态"))?;
        let reaction_obj = if reaction.is_empty() {
            obj("reactionEmpty", vec![])
        } else {
            obj("reactionEmoji", vec![("emoticon", string(reaction))])
        };
        let call = obj("stories.sendReaction", vec![
            ("peer", object(peer)),
            ("story_id", int(story_id)),
            ("reaction", object(reaction_obj)),
        ]);
        let res = self.call(call)?;
        self.process_updates_result(&res);
        Ok(empty_ok())
    }

    fn hide_story_peer(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let hidden = req.get("hidden").and_then(|v| v.as_bool()).unwrap_or(true);
        let peer = self.story_input_peer(chat_id).ok_or_else(|| RpcError::new(404, "动态用户不存在，请重新加载动态"))?;
        let call = obj("stories.togglePeerStoriesHidden", vec![
            ("peer", object(peer)),
            ("hidden", bool_val(hidden)),
        ]);
        self.call_ignore(&call)?;
        Ok(empty_ok())
    }

    fn reply_story(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let story_id = j_i32(req, "story_id");
        let text = req.text_of("text");
        if text.trim().is_empty() {
            return Err(RpcError::new(400, "回复内容不能为空"));
        }
        let peer = self.story_input_peer(chat_id).ok_or_else(|| RpcError::new(404, "动态用户不存在，请重新加载动态"))?;
        let reply = obj("inputReplyToStory", vec![
            ("peer", object(peer.clone())),
            ("story_id", int(story_id)),
        ]);
        let call = obj("messages.sendMessage", vec![
            ("peer", object(peer)),
            ("message", string(text)),
            ("random_id", long(random_i64())),
            ("reply_to", object(reply)),
        ]);
        let res = self.call(call)?;
        self.process_updates_result(&res);
        Ok(empty_ok())
    }

    fn get_story_views_list(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let story_id = j_i32(req, "story_id");
        let offset = req.text_of("offset");
        let limit = req.get("limit").and_then(|v| v.as_i64()).unwrap_or(50).clamp(1, 100) as i32;
        let peer = self.story_input_peer(chat_id).ok_or_else(|| RpcError::new(404, "动态用户不存在，请重新加载动态"))?;
        let res = self.call(obj("stories.getStoryViewsList", vec![
            ("peer", object(peer)),
            ("id", int(story_id)),
            ("offset", string(offset)),
            ("limit", int(limit)),
        ]))?;
        let (users, _) = self.ingest_story_entities(&res);
        let mut views = Vec::new();
        for v in res.get_vec("views").unwrap_or(&[]) {
            if let TlValue::Object(view) = v {
                let uid = view.get_obj("peer_id").map(peer_chat_id).unwrap_or(0);
                let mut name = String::new();
                if let Some(u) = users.get(&uid).or_else(|| self.users.get(&uid).map(|r| &r.raw)) {
                    name = format!("{} {}", u.get_str("first_name"), u.get_str("last_name")).trim().to_string();
                }
                if name.is_empty() { name = format!("用户 {}", uid); }
                let reaction = view.get_obj("reaction").and_then(|r| {
                    match schema().ctor_name(r.ctor).unwrap_or("") {
                        "reactionEmoji" => Some(r.get_str("emoticon")),
                        "reactionCustomEmoji" => Some("❤️".to_string()),
                        _ => None,
                    }
                }).unwrap_or_default();
                views.push(Json::obj(vec![
                    ("@type", "storyViewer".into()),
                    ("user_id", uid.into()),
                    ("name", name.into()),
                    ("date", view.get_i32("date").into()),
                    ("is_my", view.get_bool("my").into()),
                    ("reaction", reaction.into()),
                ]));
            }
        }
        let mut next = String::new();
        if let Some(TlValue::Str(s)) = res.get("next_offset") { next = s.clone(); }
        Ok(Json::obj(vec![
            ("@type", "storyViewsList".into()),
            ("count", res.get_i32("count").into()),
            ("views_count", res.get_i32("views_count").into()),
            ("forwards_count", res.get_i32("forwards_count").into()),
            ("reactions_count", res.get_i32("reactions_count").into()),
            ("views", Json::Arr(views)),
            ("next_offset", next.into()),
        ]))
    }

    fn export_story_link(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let story_id = j_i32(req, "story_id");
        let peer = self.story_input_peer(chat_id).ok_or_else(|| RpcError::new(404, "动态用户不存在，请重新加载动态"))?;
        let res = self.call(obj("stories.exportStoryLink", vec![
            ("peer", object(peer)),
            ("id", int(story_id)),
        ]))?;
        Ok(Json::obj(vec![
            ("@type", "exportedStoryLink".into()),
            ("link", res.get_str("link").into()),
        ]))
    }

    fn search_public_chat_impl(&mut self, req: &Json) -> Result<Json, RpcError> {
        // 兼容 @username、t.me/username、https://t.me/username/123 等粘贴形式。
        let mut username = req.text_of("username").trim().trim_start_matches('@').to_string();
        let mut lower = username.to_ascii_lowercase();
        if lower.starts_with("https://") {
            username = username[8..].to_string();
        } else if lower.starts_with("http://") {
            username = username[7..].to_string();
        }
        lower = username.to_ascii_lowercase();
        if lower.starts_with("www.") {
            username = username[4..].to_string();
        }
        lower = username.to_ascii_lowercase();
        for host in ["t.me/", "telegram.me/", "telegram.dog/"] {
            if lower.starts_with(host) {
                username = username[host.len()..].to_string();
                break;
            }
        }
        let username = username
            .split(|c| c == '/' || c == '?' || c == '#')
            .next()
            .unwrap_or("")
            .trim()
            .to_string();
        if username.is_empty() { return Err(RpcError::new(400, "用户名不能为空")); }
        let call = obj("contacts.resolveUsername", vec![("username", string(username))]);
        let res = self.call(call)?;
        let peer = res.get_obj("peer");
        let chat_id = peer.map(peer_chat_id).unwrap_or(0);
        if chat_id == 0 {
            return Err(RpcError::new(404, "未找到该用户名"));
        }
        if let Some(rec) = self.chats.get(&chat_id).cloned() {
            self.send_chat_update(&rec);
            return Ok(self.chat_json(&rec));
        }
        if chat_id > 0 {
            if let Some(u) = res.get_vec("users").and_then(|v| v.iter().find_map(|x| match x { TlValue::Object(o) if o.get_i64("id") == chat_id => Some(o.clone()), _ => None })) {
                self.ingest_user(&u);
                let rec = self.chats.get(&chat_id).cloned().unwrap_or_else(|| self.chat_from_user(&u, false, 0, false));
                self.chats.insert(chat_id, rec.clone());
                self.send_chat_update(&rec);
                return Ok(self.chat_json(&rec));
            }
        } else if let Some(c) = res.get_vec("chats").and_then(|v| v.iter().find_map(|x| match x {
            TlValue::Object(o) if schema().ctor_name(o.ctor).unwrap_or("") == "channel" && -1_000_000_000_000i64 - o.get_i64("id") == chat_id => Some(o.clone()),
            _ => None,
        })) {
            if let Some(rec) = self.ingest_channel(&c, None) {
                self.send_chat_update(&rec);
                return Ok(self.chat_json(&rec));
            }
        }
        Err(RpcError::new(404, "未找到该用户名"))
    }

    fn get_default_auto_delete(&mut self) -> Result<Json, RpcError> {
        let call = obj("messages.getDefaultHistoryTTL", vec![]);
        let res = self.call(call)?;
        Ok(Json::obj(vec![
            ("@type", "messageAutoDeleteTime".into()),
            ("time", res.get_i32("period").into()),
        ]))
    }

    fn set_default_auto_delete(&mut self, req: &Json) -> Result<Json, RpcError> {
        let period = req.get("message_auto_delete_time").map(|m| j_i32(m, "time")).unwrap_or(0);
        let call = obj("messages.setDefaultHistoryTTL", vec![("period", int(period))]);
        let _ = self.call(call);
        Ok(empty_ok())
    }

    fn set_profile_photo(&mut self, req: &Json) -> Result<Json, RpcError> {
        let photo = req.get("photo").ok_or_else(|| RpcError::new(400, "缺少头像文件"))?;
        let inner = photo.get("photo").unwrap_or(photo);
        let path = Self::local_input_path(inner);
        if path.is_empty() { return Err(RpcError::new(400, "当前仅支持上传本地静态头像")); }
        let name = PathBuf::from(&path).file_name().map(|s| s.to_string_lossy().to_string()).unwrap_or_else(|| "avatar.jpg".into());
        let (_, input_file) = self.upload_local_file(&path, &name)?;
        let call = obj("photos.uploadProfilePhoto", vec![("file", object(input_file))]);
        let res = self.call(call)?;
        self.handle_common_result(&res);
        // 重新拉取自己，更新头像 file_id
        self.pending_me = None;
        let _ = self.get_me();
        Ok(empty_ok())
    }
}

impl NativeAccount {
    fn set_auth_email(&mut self, req: &Json) -> Result<Json, RpcError> {
        let email = req.text_of("email_address");
        if email.is_empty() { return Err(RpcError::new(400, "缺少邮箱地址")); }
        let purpose = obj("emailVerifyPurposeLoginSetup", vec![
            ("phone_number", string(self.phone.clone())),
            ("phone_code_hash", string(self.phone_code_hash.clone())),
        ]);
        let call = obj("account.sendVerifyEmailCode", vec![
            ("purpose", object(purpose)),
            ("email", string(email.clone())),
        ]);
        let res = self.call(call)?;
        let pattern = res.get_str("email_pattern");
        let length = res.get_i32("length");
        self.email_address = email;
        self.email_pattern = pattern.clone();
        self.email_code_length = length;
        let info = Json::obj(vec![
            ("@type", "emailVerificationCodeInfo".into()),
            ("email_address_pattern", pattern.into()),
            ("length", length.into()),
        ]);
        self.emit_auth_state("authorizationStateWaitEmailCode", vec![("code_info", info)]);
        Ok(empty_ok())
    }

    fn check_auth_email_code(&mut self, req: &Json) -> Result<Json, RpcError> {
        let code = req.get("code").map(|c| c.text_of("code")).unwrap_or_default();
        if code.is_empty() { return Err(RpcError::new(400, "缺少邮箱验证码")); }
        let purpose = obj("emailVerifyPurposeLoginSetup", vec![
            ("phone_number", string(self.phone.clone())),
            ("phone_code_hash", string(self.phone_code_hash.clone())),
        ]);
        let verification = obj("emailVerificationCode", vec![("code", string(code))]);
        let call = obj("account.verifyEmail", vec![
            ("purpose", object(purpose)),
            ("verification", object(verification)),
        ]);
        let res = self.call(call)?;
        if schema().ctor_name(res.ctor).unwrap_or("") != "account.emailVerified" {
            return Err(RpcError::new(400, "邮箱验证码校验失败"));
        }
        // 邮箱验证通过后重新请求登录验证码
        let send = obj("auth.sendCode", vec![
            ("phone_number", string(self.phone.clone())),
            ("api_id", int(self.api_id)),
            ("api_hash", string(self.api_hash.clone())),
            ("settings", object(obj("codeSettings", vec![]))),
        ]);
        let res2 = self.client.as_mut().ok_or_else(|| RpcError::new(401, "尚未连接 Telegram"))?.call(&send)?;
        match schema().ctor_name(res2.ctor).unwrap_or("") {
            "auth.sentCode" => {
                self.phone_code_hash = res2.get_str("phone_code_hash");
                let mut info = Json::obj(vec![("@type", "authenticationCodeInfo".into()), ("phone_number", res2.get_str("phone_number").into())]);
                if let Some(t) = res2.get_obj("type") {
                    match schema().ctor_name(t.ctor).unwrap_or("") {
                        "auth.sentCodeTypeCall" => info.set("type", Json::obj(vec![("@type", "authenticationCodeTypeCall".into()), ("length", t.get_i32("length").into())])),
                        "auth.sentCodeTypeFlashCall" => info.set("type", Json::obj(vec![("@type", "authenticationCodeTypeFlashCall".into()), ("pattern", t.get_str("pattern").into())])),
                        "auth.sentCodeTypeEmailCode" => {
                            let pat = t.get_str("email_pattern");
                            self.email_pattern = pat.clone();
                            self.email_code_length = t.get_i32("length");
                            info.set("type", Json::obj(vec![("@type", "authenticationCodeTypeEmail".into()), ("pattern", Json::obj(vec![("@type", "emailAddressAuthenticationCodeInfo".into()), ("email_address_pattern", pat.into()), ("length", t.get_i32("length").into())]))]));
                        }
                        _ => info.set("type", Json::obj(vec![("@type", "authenticationCodeTypeSms".into()), ("length", t.get_i32("length").into())])),
                    }
                }
                self.code_info = Some(info.clone());
                self.emit_auth_state("authorizationStateWaitCode", vec![("code_info", info)]);
                Ok(empty_ok())
            }
            _ => {
                self.emit_auth("authorizationStateWaitPhoneNumber");
                Ok(empty_ok())
            }
        }
    }
}

impl NativeAccount {
    fn qr_token_url(token: &[u8]) -> String {
        format!("tg://login?token={}", base64_encode(token))
    }

    fn poll_qr_if_needed(&mut self) {
        if self.auth_state != "authorizationStateWaitOtherDeviceConfirmation" || self.client.is_none() { return; }
        let now = now_secs();
        if now < self.qr_next_poll { return; }
        self.qr_next_poll = now + 4;
        let call = obj("auth.exportLoginToken", vec![
            ("api_id", int(self.api_id)),
            ("api_hash", string(self.api_hash.clone())),
            ("except_ids", vec(vec![])),
        ]);
        let res = match self.client.as_mut().unwrap().call(&call) {
            Ok(r) => r,
            Err(_) => return,
        };
        match schema().ctor_name(res.ctor).unwrap_or("") {
            "auth.loginToken" => {
                let token = res.get_bytes("token");
                let changed = self.qr.as_ref().map(|q| q.token != token).unwrap_or(true);
                self.qr = Some(QrState { token: token.clone(), expires: res.get_i32("expires") });
                if changed {
                    self.emit_auth_state("authorizationStateWaitOtherDeviceConfirmation", vec![("link", Self::qr_token_url(&token).into())]);
                }
            }
            "auth.loginTokenSuccess" => {
                if let Some(auth) = res.get_obj("authorization") {
                    if self.finish_auth(auth).is_ok() {
                        self.qr = None;
                    }
                }
            }
            "auth.loginTokenMigrateTo" => {
                let dc = res.get_i32("dc_id");
                let token = res.get_bytes("token");
                self.migrate_qr_token(dc, token);
            }
            _ => {}
        }
    }

    fn migrate_qr_token(&mut self, dc: i32, token: Vec<u8>) {
        let old_client = self.client.take();
        drop(old_client);
        match MtClient::connect(dc, self.api_id, self.identity.clone(), self.proxy.as_ref(), Duration::from_secs(8)) {
            Ok((mut client, _)) => {
                let call = obj("auth.importLoginToken", vec![("token", bytes(token))]);
                match client.call(&call) {
                    Ok(res) => match schema().ctor_name(res.ctor).unwrap_or("") {
                        "auth.loginTokenSuccess" => {
                            self.client = Some(client);
                            if let Some(auth) = res.get_obj("authorization") {
                                if self.finish_auth(auth).is_ok() { self.qr = None; }
                            }
                        }
                        _ => {
                            self.client = Some(client);
                            self.qr_next_poll = now_secs() + 4;
                        }
                    },
                    Err(e) => self.emit_error_update(e.code, &e.message),
                }
            }
            Err(e) => self.emit_error_update(-1, &format!("切换登录数据中心失败：{e}")),
        }
    }
}

impl NativeAccount {
    fn register_photo_object(&mut self, photo: &TlObject, fallback_id: i64) -> Option<i64> {
        if !ctor_is(photo, "photo") { return None; }
        let id = photo.get_i64("id");
        let fid = if fallback_id > 0 { fallback_id } else { id };
        let mut chosen_size = 0i64;
        let mut chosen_type = String::new();
        let mut best_score = i32::MIN;
        for s in photo.get_vec("sizes").unwrap_or(&[]) {
            if let TlValue::Object(so) = s {
                if ctor_is(so, "photoSizeEmpty") || ctor_is(so, "photoStrippedSize") { continue; }
                let typ = so.get_str("type");
                if typ.is_empty() { continue; }
                let sz = if ctor_is(so, "photoSizeProgressive") {
                    so.get_vec("sizes").and_then(|v| v.last()).map(|v| match v { TlValue::Int(x) => *x as i64, _ => 0 }).unwrap_or(0)
                } else { so.get_i32("size") as i64 };
                // 头像优先取约 320px 档位，避免下载原图，也避免 thumb_size 为空导致 FILE_REFERENCE 失败。
                let score = match typ.as_str() {
                    "m" => 100,
                    "x" => 90,
                    "y" => 80,
                    "w" => 70,
                    "c" => 60,
                    "b" => 50,
                    "a" => 40,
                    "s" => 30,
                    _ => 10,
                };
                if score > best_score || (score == best_score && sz > chosen_size) {
                    best_score = score;
                    chosen_size = sz;
                    chosen_type = typ;
                }
            }
        }
        if chosen_type.is_empty() {
            for s in photo.get_vec("sizes").unwrap_or(&[]) {
                if let TlValue::Object(so) = s {
                    if ctor_is(so, "photoSizeEmpty") || ctor_is(so, "photoStrippedSize") { continue; }
                    let typ = so.get_str("type");
                    if !typ.is_empty() {
                        chosen_type = typ;
                        chosen_size = if ctor_is(so, "photoSizeProgressive") {
                            so.get_vec("sizes").and_then(|v| v.last()).map(|v| match v { TlValue::Int(x) => *x as i64, _ => 0 }).unwrap_or(0)
                        } else { so.get_i32("size") as i64 };
                        break;
                    }
                }
            }
        }
        if chosen_type.is_empty() { return None; }
        let loc = obj("inputPhotoFileLocation", vec![
            ("id", long(id)),
            ("access_hash", long(photo.get_i64("access_hash"))),
            ("file_reference", bytes(photo.get_bytes("file_reference"))),
            ("thumb_size", string(chosen_type)),
        ]);
        let path = self.file_path_for(fid, ".jpg");
        self.files.insert(fid, FileLoc { location: loc, size: chosen_size, path, kind: 0, decrypt: None, dc_id: 0 });
        self.profile_files.insert(fid);
        Some(fid)
    }

    /// 从已缓存的用户/会话记录中定位头像所属 peer 与 DC，直接用
    /// `inputPeerPhotoFileLocation` 下载，不再调用 users.getFullUser / getFullChannel 绕路。
    fn photo_peer_for_fid(&self, fid: i64) -> Option<(TlObject, i32)> {
        for u in self.users.values() {
            if let Some(p) = u.raw.get_obj("photo") {
                if p.get_i64("photo_id") == fid {
                    let dc = p.get_i32("dc_id");
                    let peer = if u.id == self.me_id { input_peer_self() } else { input_peer_user(u.id, u.access_hash) };
                    return Some((peer, dc));
                }
            }
        }
        if let Some(u) = self.pending_me.as_ref() {
            if let Some(p) = u.get_obj("photo") {
                if p.get_i64("photo_id") == fid {
                    return Some((input_peer_self(), p.get_i32("dc_id")));
                }
            }
        }
        for rec in self.chats.values() {
            if let Some(p) = rec.raw.get_obj("photo") {
                if p.get_i64("photo_id") == fid {
                    let dc = p.get_i32("dc_id");
                    let peer = match rec.kind {
                        0 => {
                            if rec.inner_id == self.me_id { input_peer_self() } else { input_peer_user(rec.inner_id, rec.access_hash) }
                        }
                        1 => input_peer_chat(rec.inner_id),
                        _ => input_peer_channel(rec.inner_id, rec.access_hash),
                    };
                    return Some((peer, dc));
                }
            }
        }
        None
    }

    fn resolve_profile_photo(&mut self, fid: i64) -> Option<FileLoc> {
        let (peer, dc_id) = self.photo_peer_for_fid(fid)?;
        // 层 222 的 inputPeerPhotoFileLocation 原生支持 UserProfilePhoto 与 ChatPhoto，
        // 自带 peer、photo_id 与 dc_id，不再依赖只接受 photo#... 的 register_photo_object。
        let loc = obj("inputPeerPhotoFileLocation", vec![
            ("peer", object(peer)),
            ("photo_id", long(fid)),
        ]);
        let path = self.file_path_for(fid, ".jpg");
        let info = FileLoc { location: loc, size: 0, path, kind: 0, decrypt: None, dc_id };
        self.files.insert(fid, info.clone());
        self.profile_files.insert(fid);
        Some(info)
    }

    fn resolve_profile_photo_legacy(&mut self, fid: i64) -> Option<FileLoc> {
        // 用户头像
        let mut target_user: Option<(i64, i64)> = None;
        if let Some(u) = self.pending_me.as_ref() {
            if u.get_obj("photo").map(|p| p.get_i64("photo_id")) == Some(fid) { target_user = Some((self.me_id, u.get_i64("access_hash"))); }
        }
        if target_user.is_none() {
            for u in self.users.values() {
                if u.raw.get_obj("photo").map(|p| p.get_i64("photo_id")) == Some(fid) {
                    target_user = Some((u.id, u.access_hash));
                    break;
                }
            }
        }
        if target_user.is_none() {
            for rec in self.chats.values() {
                if rec.kind == 0 {
                    if let Some(u) = self.users.get(&rec.inner_id) {
                        if u.raw.get_obj("photo").map(|p| p.get_i64("photo_id")) == Some(fid) {
                            target_user = Some((u.id, u.access_hash));
                            break;
                        }
                    }
                }
            }
        }
        if let Some((uid, hash)) = target_user {
            let input = if uid == self.me_id { input_user_self() } else { input_user(uid, hash) };
            // 优先用 users.getFullUser 取完整 Photo 对象（含 access_hash、file_reference、
            // 各档 sizes），不依赖 photos.getUserPhotos 的隐私/列表接口，头像更稳定。
            // 头像解析走 4 秒单次短超时，失败或超时快速跳过，避免堵住单线程 worker 让会话打开变慢。
            let full_call = obj("users.getFullUser", vec![("id", object(input.clone()))]);
            match self.call_short(&full_call, Duration::from_secs(4)) {
                Ok(res) => {
                    if let Some(full) = res.get_obj("full_user") {
                        let photo = full
                            .get_obj("profile_photo")
                            .or_else(|| full.get_obj("personal_photo"));
                        if let Some(photo) = photo {
                            if ctor_is(photo, "photo") {
                                self.register_photo_object(photo, fid);
                                if let Some(f) = self.files.get(&fid) { return Some(f.clone()); }
                            }
                        }
                    }
                }
                Err(e) if e.code == -1 => return None,
                Err(_) => {}
            }
            let call = obj("photos.getUserPhotos", vec![
                ("user_id", object(input)),
                ("offset", int(0)),
                ("max_id", long(0)),
                ("limit", int(20)),
            ]);
            if let Ok(res) = self.call_short(&call, Duration::from_secs(4)) {
                let photos = res.get_vec("photos").unwrap_or(&[]);
                let mut chosen: Option<TlObject> = None;
                for x in photos {
                    if let TlValue::Object(o) = x {
                        if o.get_i64("id") == fid {
                            chosen = Some(o.clone());
                            break;
                        }
                    }
                }
                if chosen.is_none() {
                    chosen = photos.iter().find_map(|x| match x { TlValue::Object(o) => Some(o.clone()), _ => None });
                }
                if let Some(photo) = chosen {
                    self.register_photo_object(&photo, fid);
                    if let Some(f) = self.files.get(&fid) { return Some(f.clone()); }
                }
            }
        }
        // 群组/频道头像
        let mut target_chat: Option<(i64, i32, i64)> = None;
        for rec in self.chats.values() {
            if rec.raw.get_obj("photo").map(|p| p.get_i64("photo_id")) == Some(fid) {
                target_chat = Some((rec.inner_id, rec.kind, rec.access_hash));
                break;
            }
        }
        if let Some((inner, kind, hash)) = target_chat {
            let call = if kind == 2 {
                obj("channels.getFullChannel", vec![("channel", object(input_channel(inner, hash)))])
            } else {
                obj("messages.getFullChat", vec![("chat_id", long(inner))])
            };
            if let Ok(res) = self.call_short(&call, Duration::from_secs(4)) {
                if let Some(photo) = res.get_obj("full_chat").and_then(|f| f.get_obj("chat_photo")).cloned() {
                    self.register_photo_object(&photo, fid);
                    if let Some(f) = self.files.get(&fid) { return Some(f.clone()); }
                }
            }
        }
        None
    }
}

impl NativeAccount {
    fn get_blocked_users(&mut self, req: &Json) -> Result<Json, RpcError> {
        let offset = j_i32(req, "offset").max(0);
        let limit = req.get("limit").and_then(|v| v.as_i64()).unwrap_or(100).clamp(1, 100) as i32;
        let call = obj("contacts.getBlocked", vec![
            ("offset", int(offset)),
            ("limit", int(limit)),
        ]);
        let res = self.call(call)?;
        self.handle_common_result(&res);
        let mut out = Vec::new();
        for v in res.get_vec("blocked").unwrap_or(&[]) {
            let TlValue::Object(entry) = v else { continue };
            let Some(peer) = entry.get_obj("peer_id") else { continue };
            let pid = peer_chat_id(peer);
            if pid <= 0 { continue; }
            let date = entry.get_i32("date");
            let mut user = self.users.get(&pid).map(|u| user_to_td(&u.raw, self.me_id)).unwrap_or_else(|| {
                Json::obj(vec![
                    ("@type", "user".into()),
                    ("id", pid.into()),
                    ("first_name", "已拉黑用户".into()),
                    ("last_name", "".into()),
                    ("usernames", Json::obj(vec![("@type", "usernames".into()), ("active_usernames", Json::Arr(vec![])), ("disabled_usernames", Json::Arr(vec![])), ("editable_username", "".into())])),
                ])
            });
            user.set("blocked_at", date.into());
            out.push(user);
        }
        let total = res.get_i32("count");
        Ok(Json::obj(vec![
            ("@type", "blockedUsers".into()),
            ("total_count", (if total > 0 { total } else { out.len() as i32 }).into()),
            ("users", Json::Arr(out)),
        ]))
    }

    fn block_user(&mut self, req: &Json, block: bool) -> Result<Json, RpcError> {
        let mut chat_id = j_i64(req, "chat_id");
        if chat_id == 0 { chat_id = j_i64(req, "user_id"); }
        let peer = if chat_id > 0 {
            let hash = self.users.get(&chat_id).map(|u| u.access_hash).unwrap_or(0);
            if hash != 0 {
                input_peer_user(chat_id, hash)
            } else {
                self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "用户或会话不存在"))?
            }
        } else {
            self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "用户或会话不存在"))?
        };
        let call = obj(if block { "contacts.block" } else { "contacts.unblock" }, vec![
            ("id", object(peer)),
        ]);
        let res = self.call(call)?;
        let _ = res;
        Ok(empty_ok())
    }

    fn get_password_state(&mut self) -> Result<Json, RpcError> {
        let res = self.call(obj("account.getPassword", vec![]))?;
        Ok(Json::obj(vec![
            ("@type", "passwordState".into()),
            ("has_password", res.get_bool("has_password").into()),
            ("has_recovery", res.get_bool("has_recovery").into()),
            ("has_secure_values", res.get_bool("has_secure_values").into()),
            ("hint", res.get_str("hint").into()),
            ("email_unconfirmed_pattern", res.get_str("email_unconfirmed_pattern").into()),
            ("login_email_pattern", res.get_str("login_email_pattern").into()),
            ("pending_reset_date", res.get_i32("pending_reset_date").into()),
        ]))
    }

    fn update_password(&mut self, req: &Json) -> Result<Json, RpcError> {
        let current = req.text_of("current_password");
        let new_password = req.text_of("new_password");
        let hint = req.text_of("hint");
        let res = self.call(obj("account.getPassword", vec![]))?;
        let has_password = res.get_bool("has_password");
        if has_password && current.is_empty() {
            return Err(RpcError::new(400, "请输入当前两步验证密码"));
        }
        if !has_password && new_password.is_empty() {
            return Err(RpcError::new(400, "请输入新的两步验证密码"));
        }
        let password_input = if has_password {
            let algo = res.get_obj("current_algo").cloned().ok_or_else(|| RpcError::new(400, "当前两步验证算法不可用"))?;
            let srp_b = res.get_bytes("srp_B");
            let srp_id = res.get_i64("srp_id");
            let (a_pad, m1) = crate::mtproto::srp::calc_check_password(&algo, &current, &srp_b)
                .map_err(|e| RpcError::new(400, e))?;
            obj("inputCheckPasswordSRP", vec![
                ("srp_id", long(srp_id)),
                ("A", bytes(a_pad)),
                ("M1", bytes(m1)),
            ])
        } else {
            obj("inputCheckPasswordEmpty", vec![])
        };
        let mut settings_fields: Vec<(&str, TlValue)> = Vec::new();
        if !new_password.is_empty() {
            if new_password.chars().count() < 4 {
                return Err(RpcError::new(400, "两步验证密码至少需要 4 个字符"));
            }
            let new_algo = res.get_obj("new_algo").cloned().ok_or_else(|| RpcError::new(400, "无法获取新的密码算法"))?;
            let hash = crate::mtproto::srp::calc_password_hash(&new_algo, &new_password)
                .map_err(|e| RpcError::new(400, e))?;
            settings_fields.push(("new_algo", object(new_algo)));
            settings_fields.push(("new_password_hash", bytes(hash)));
            if !hint.trim().is_empty() {
                settings_fields.push(("hint", string(hint.trim().to_string())));
            }
        }
        let settings = obj("account.passwordInputSettings", settings_fields);
        let call = obj("account.updatePasswordSettings", vec![
            ("password", object(password_input)),
            ("new_settings", object(settings)),
        ]);
        self.call(call).map_err(|e| {
            let msg = if e.message.contains("PASSWORD_HASH_INVALID") || e.message.contains("SRP_ID_INVALID") {
                "当前两步验证密码不正确".to_string()
            } else if e.message.contains("PASSWORD_TOO_FRESH") {
                "刚修改过密码，请稍后再试".to_string()
            } else if e.message.contains("PASSWORD_RECOVERY_NA") {
                "当前账号未设置找回邮箱，无法修改密码".to_string()
            } else {
                e.message
            };
            RpcError::new(e.code, msg)
        })?;
        self.password_hint = hint;
        Ok(empty_ok())
    }

    fn chat_member_json(uid: i64, status: Json, date: i32) -> Json {
        Json::obj(vec![
            ("@type", "chatMember".into()),
            ("member_id", Json::obj(vec![("@type", "messageSenderUser".into()), ("user_id", uid.into())])),
            ("inviter_user_id", 0.into()),
            ("joined_chat_date", date.into()),
            ("status", status),
            ("bot_info", Json::Null),
        ])
    }

    fn channel_participant_json(p: &TlObject) -> Option<Json> {
        let name = schema().ctor_name(p.ctor).unwrap_or("");
        let uid = match name {
            "channelParticipant" | "channelParticipantSelf" | "channelParticipantCreator" | "channelParticipantAdmin" => p.get_i64("user_id"),
            "channelParticipantBanned" | "channelParticipantLeft" => p.get_obj("peer").map(peer_chat_id).unwrap_or(0),
            _ => 0,
        };
        if uid <= 0 { return None; }
        let date = p.get_i32("date");
        let rights = p.get_obj("admin_rights");
        let anonymous = rights.map(|r| r.get_bool("anonymous")).unwrap_or(false);
        let status = match name {
            "channelParticipantCreator" => Json::obj(vec![
                ("@type", "chatMemberStatusCreator".into()),
                ("is_member", true.into()),
                ("is_anonymous", anonymous.into()),
            ]),
            "channelParticipantAdmin" => Json::obj(vec![
                ("@type", "chatMemberStatusAdministrator".into()),
                ("can_be_edited", p.get_bool("can_edit").into()),
                ("is_anonymous", anonymous.into()),
                ("can_manage_chat", true.into()),
                ("can_change_info", true.into()),
                ("can_delete_messages", true.into()),
                ("can_invite_users", true.into()),
                ("can_ban_users", true.into()),
                ("can_pin_messages", true.into()),
                ("can_manage_call", true.into()),
                ("can_add_web_page_previews", false.into()),
                ("can_edit_messages", false.into()),
                ("can_post_messages", false.into()),
                ("can_manage_topics", true.into()),
                ("can_promote_members", false.into()),
            ]),
            "channelParticipantBanned" => Json::obj(vec![("@type", "chatMemberStatusBanned".into())]),
            "channelParticipantLeft" => Json::obj(vec![("@type", "chatMemberStatusLeft".into())]),
            _ => Json::obj(vec![("@type", "chatMemberStatusMember".into())]),
        };
        Some(Self::chat_member_json(uid, status, date))
    }

    fn basic_participant_json(p: &TlObject) -> Option<Json> {
        let name = schema().ctor_name(p.ctor).unwrap_or("");
        let uid = p.get_i64("user_id");
        if uid <= 0 { return None; }
        let status = match name {
            "chatParticipantCreator" => Json::obj(vec![("@type", "chatMemberStatusCreator".into()), ("is_member", true.into()), ("is_anonymous", false.into())]),
            "chatParticipantAdmin" => Json::obj(vec![("@type", "chatMemberStatusAdministrator".into()), ("can_be_edited", true.into()), ("is_anonymous", false.into()), ("can_manage_chat", true.into())]),
            _ => Json::obj(vec![("@type", "chatMemberStatusMember".into())]),
        };
        Some(Self::chat_member_json(uid, status, p.get_i32("date")))
    }

    fn get_chat_management(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let rec = self.chats.get(&chat_id).cloned().ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        if rec.kind == 0 { return Err(RpcError::new(400, "私聊没有群组管理功能")); }
        let mut members = Vec::new();
        let mut slow_mode = 0i32;
        let mut signatures = rec.raw.get_bool("signatures");
        let mut history_ttl = 0i32;
        if rec.kind == 2 {
            let call = obj("channels.getParticipants", vec![
                ("channel", object(input_channel(rec.inner_id, rec.access_hash))),
                ("filter", object(obj("channelParticipantsRecent", vec![]))),
                ("offset", int(0)),
                ("limit", int(200)),
                ("hash", long(0)),
            ]);
            let res = self.call(call)?;
            self.handle_common_result(&res);
            for p in res.get_vec("participants").unwrap_or(&[]) {
                if let TlValue::Object(po) = p {
                    if let Some(j) = Self::channel_participant_json(po) { members.push(j); }
                }
            }
            let full_call = obj("channels.getFullChannel", vec![("channel", object(input_channel(rec.inner_id, rec.access_hash)))]);
            if let Ok(full_res) = self.call(full_call) {
                self.handle_common_result(&full_res);
                if let Some(full) = full_res.get_obj("full_chat") {
                    slow_mode = full.get_i32("slowmode_seconds");
                    history_ttl = full.get_i32("ttl_period");
                }
            }
        } else {
            let call = obj("messages.getFullChat", vec![("chat_id", long(rec.inner_id))]);
            let res = self.call(call)?;
            self.handle_common_result(&res);
            if let Some(full) = res.get_obj("full_chat") {
                if let Some(part) = full.get_obj("participants") {
                    for p in part.get_vec("participants").unwrap_or(&[]) {
                        if let TlValue::Object(po) = p {
                            if let Some(j) = Self::basic_participant_json(po) { members.push(j); }
                        }
                    }
                }
            }
        }
        Ok(Json::obj(vec![
            ("@type", "chatManagement".into()),
            ("chat_id", chat_id.into()),
            ("members", Json::Arr(members)),
            ("is_channel", rec.is_channel.into()),
            ("slow_mode_seconds", slow_mode.into()),
            ("signatures_enabled", signatures.into()),
            ("history_ttl", history_ttl.into()),
        ]))
    }

    fn set_chat_member_role(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let user_id = j_i64(req, "user_id");
        let role = req.text_of("role");
        let rec = self.chats.get(&chat_id).cloned().ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        if rec.kind == 0 { return Err(RpcError::new(400, "私聊不能设置成员角色")); }
        if user_id <= 0 { return Err(RpcError::new(400, "缺少成员编号")); }
        let hash = self.users.get(&user_id).map(|u| u.access_hash).unwrap_or(0);
        if rec.kind == 2 {
            let channel = input_channel(rec.inner_id, rec.access_hash);
            let call = match role.as_str() {
                "admin" => {
                    let rights = obj("chatAdminRights", vec![
                        ("change_info", bool_val(true)),
                        ("delete_messages", bool_val(true)),
                        ("ban_users", bool_val(true)),
                        ("invite_users", bool_val(true)),
                        ("pin_messages", bool_val(true)),
                        ("manage_call", bool_val(true)),
                        ("other", bool_val(true)),
                        ("manage_topics", bool_val(true)),
                    ]);
                    obj("channels.editAdmin", vec![
                        ("channel", object(channel)),
                        ("user_id", object(input_user(user_id, hash))),
                        ("admin_rights", object(rights)),
                        ("rank", string("")),
                    ])
                }
                "member" => {
                    let rights = obj("chatAdminRights", vec![]);
                    obj("channels.editAdmin", vec![
                        ("channel", object(channel)),
                        ("user_id", object(input_user(user_id, hash))),
                        ("admin_rights", object(rights)),
                        ("rank", string("")),
                    ])
                }
                "ban" | "kick" => {
                    let rights = obj("chatBannedRights", vec![("view_messages", bool_val(true)), ("until_date", int(0))]);
                    obj("channels.editBanned", vec![
                        ("channel", object(channel)),
                        ("participant", object(input_peer_user(user_id, hash))),
                        ("banned_rights", object(rights)),
                    ])
                }
                _ => return Err(RpcError::new(400, "未知的成员角色")),
            };
            let res = self.call(call)?;
            self.process_updates_result(&res);
            return Ok(empty_ok());
        }
        let call = match role.as_str() {
            "admin" | "member" => obj("messages.editChatAdmin", vec![
                ("chat_id", long(rec.inner_id)),
                ("user_id", object(input_user(user_id, hash))),
                ("is_admin", bool_val(role == "admin")),
            ]),
            "ban" | "kick" => obj("messages.deleteChatUser", vec![
                ("chat_id", long(rec.inner_id)),
                ("user_id", object(input_user(user_id, hash))),
                ("revoke_history", bool_val(true)),
            ]),
            _ => return Err(RpcError::new(400, "未知的成员角色")),
        };
        let res = self.call(call)?;
        self.process_updates_result(&res);
        Ok(empty_ok())
    }

    fn remove_chat_member(&mut self, req: &Json) -> Result<Json, RpcError> {
        let mut copy = req.clone();
        copy.set("role", "kick".into());
        self.set_chat_member_role(&copy)
    }

    fn invite_link_json(link: &TlObject) -> Json {
        Json::obj(vec![
            ("@type", "chatInviteLink".into()),
            ("invite_link", link.get_str("link").into()),
            ("name", link.get_str("title").into()),
            ("creator_user_id", link.get_i64("admin_id").into()),
            ("date", link.get_i32("date").into()),
            ("is_primary", false.into()),
            ("is_revoked", link.get_bool("revoked").into()),
            ("is_permanent", link.get_bool("permanent").into()),
            ("member_limit", link.get_i32("usage_limit").into()),
            ("usage", link.get_i32("usage").into()),
            ("expire_date", link.get_i32("expire_date").into()),
            ("request_needed", link.get_bool("request_needed").into()),
            ("pending_join_request_count", link.get_i32("requested").into()),
            ("subscription_period", 0.into()),
            ("subscription_price", 0.into()),
        ])
    }

    fn list_chat_invite_links(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        let call = obj("messages.getExportedChatInvites", vec![
            ("peer", object(peer)),
            ("admin_id", object(input_user_self())),
            ("limit", int(100)),
        ]);
        let res = self.call(call)?;
        self.handle_common_result(&res);
        let mut links = Vec::new();
        for v in res.get_vec("invites").unwrap_or(&[]) {
            if let TlValue::Object(link) = v {
                links.push(Self::invite_link_json(link));
            }
        }
        let count = res.get_i32("count");
        Ok(Json::obj(vec![
            ("@type", "chatInviteLinks".into()),
            ("total_count", (if count > 0 { count } else { links.len() as i32 }).into()),
            ("invite_links", Json::Arr(links)),
        ]))
    }

    fn revoke_chat_invite_link(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let link = req.text_of("invite_link");
        if link.trim().is_empty() { return Err(RpcError::new(400, "缺少邀请链接")); }
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        let call = obj("messages.editExportedChatInvite", vec![
            ("peer", object(peer)),
            ("link", string(link)),
            ("revoked", bool_val(true)),
        ]);
        let res = self.call(call)?;
        self.process_updates_result(&res);
        Ok(empty_ok())
    }

    fn set_chat_slow_mode(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let seconds = req.get("seconds").and_then(|v| v.as_i64()).unwrap_or(0).clamp(0, 86400) as i32;
        let rec = self.chats.get(&chat_id).cloned().ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        if rec.kind != 2 { return Err(RpcError::new(400, "只有超级群组或频道支持慢速模式")); }
        let call = obj("channels.toggleSlowMode", vec![
            ("channel", object(input_channel(rec.inner_id, rec.access_hash))),
            ("seconds", int(seconds)),
        ]);
        let res = self.call(call)?;
        self.process_updates_result(&res);
        Ok(empty_ok())
    }

    fn toggle_chat_signatures(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let enabled = req.get("enabled").and_then(|v| v.as_bool()).unwrap_or(false);
        let rec = self.chats.get(&chat_id).cloned().ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        if rec.kind != 2 { return Err(RpcError::new(400, "只有频道或超级群组支持签名")); }
        let mut fields: Vec<(&str, TlValue)> = vec![("channel", object(input_channel(rec.inner_id, rec.access_hash)))];
        if enabled { fields.push(("signatures_enabled", bool_val(true))); }
        let res = self.call(obj("channels.toggleSignatures", fields))?;
        self.process_updates_result(&res);
        Ok(empty_ok())
    }

    fn set_chat_history_ttl(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let period = req.get("period").and_then(|v| v.as_i64()).unwrap_or(0).clamp(0, 31_536_000) as i32;
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        let res = self.call(obj("messages.setHistoryTTL", vec![
            ("peer", object(peer)),
            ("period", int(period)),
        ]))?;
        self.process_updates_result(&res);
        Ok(empty_ok())
    }

    fn set_chat_photo(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let path = req.text_of("path");
        if path.is_empty() { return Err(RpcError::new(400, "缺少头像路径")); }
        let rec = self.chats.get(&chat_id).cloned().ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        if rec.kind == 0 { return Err(RpcError::new(400, "私聊不能修改头像")); }
        let name = PathBuf::from(&path).file_name().map(|s| s.to_string_lossy().to_string()).unwrap_or_else(|| "chat_photo.jpg".into());
        let (_, input_file) = self.upload_local_file(&path, &name)?;
        let photo = obj("inputChatUploadedPhoto", vec![("file", object(input_file))]);
        let call = if rec.kind == 2 {
            obj("channels.editPhoto", vec![
                ("channel", object(input_channel(rec.inner_id, rec.access_hash))),
                ("photo", object(photo)),
            ])
        } else {
            obj("messages.editChatPhoto", vec![
                ("chat_id", long(rec.inner_id)),
                ("photo", object(photo)),
            ])
        };
        let res = self.call(call)?;
        self.handle_common_result(&res);
        self.process_updates_result(&res);
        let _ = self.fetch_chats_tl(vec![chat_id]);
        if let Some(r) = self.chats.get(&chat_id).cloned() { self.send_chat_update(&r); }
        Ok(empty_ok())
    }

    fn resolve_gif_bot(&mut self) -> Result<(i64, i64), RpcError> {
        if let Some((id, hash)) = self.gif_bot { return Ok((id, hash)); }
        let res = self.call(obj("contacts.resolveUsername", vec![("username", string("gif"))]))?;
        self.handle_common_result(&res);
        let mut found = None;
        for v in res.get_vec("users").unwrap_or(&[]) {
            if let TlValue::Object(u) = v {
                let uid = u.get_i64("id");
                let hash = u.get_i64("access_hash");
                let uname = u.get_str("username");
                if uid > 0 && hash != 0 && (uname.eq_ignore_ascii_case("gif") || found.is_none()) {
                    found = Some((uid, hash));
                    if uname.eq_ignore_ascii_case("gif") { break; }
                }
            }
        }
        let (id, hash) = found.ok_or_else(|| RpcError::new(404, "未找到 @gif 内联机器人"))?;
        self.gif_bot = Some((id, hash));
        Ok((id, hash))
    }

    fn search_gifs(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let peer = if chat_id != 0 {
            self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在"))?
        } else {
            input_peer_self()
        };
        let (bot_id, bot_hash) = self.resolve_gif_bot()?;
        let query = req.text_of("query");
        let offset = req.text_of("offset");
        let call = obj("messages.getInlineBotResults", vec![
            ("bot", object(input_user(bot_id, bot_hash))),
            ("peer", object(peer)),
            ("query", string(query)),
            ("offset", string(offset)),
        ]);
        let res = self.call(call)?;
        self.handle_common_result(&res);
        let query_id = res.get_i64("query_id");
        let next_offset = res.get_str("next_offset");
        let mut out = Vec::new();
        for v in res.get_vec("results").unwrap_or(&[]) {
            let TlValue::Object(r) = v else { continue };
            let rid = r.get_str("id");
            if rid.is_empty() { continue; }
            let title = r.get_str("title");
            let description = r.get_str("description");
            let mut doc_json = None;
            if let Some(doc) = r.get_obj("document") {
                if !ctor_is(doc, "documentEmpty") {
                    doc_json = Some(self.sticker_json_from_doc(doc));
                }
            }
            let Some(doc_json) = doc_json else { continue };
            let mime = doc_json.text_of("mime_type");
            if !mime.is_empty() && !mime.contains("gif") && !mime.contains("video") && !mime.contains("webp") { continue; }
            let width = doc_json.get("width").and_then(|x| x.as_i64()).unwrap_or(0);
            let height = doc_json.get("height").and_then(|x| x.as_i64()).unwrap_or(0);
            out.push(Json::obj(vec![
                ("@type", "gifResult".into()),
                ("id", rid.into()),
                ("title", title.into()),
                ("description", description.into()),
                ("document", doc_json),
                ("width", width.into()),
                ("height", height.into()),
            ]));
        }
        Ok(Json::obj(vec![
            ("@type", "gifResults".into()),
            ("query_id", query_id.into()),
            ("next_offset", next_offset.into()),
            ("results", Json::Arr(out)),
        ]))
    }

    fn send_gif(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        if Self::secret_id_from_chat_id(chat_id).is_some() {
            return Err(RpcError::new(400, "加密聊天暂不支持 GIF"));
        }
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        let query_id = j_i64(req, "query_id");
        let result_id = req.text_of("result_id");
        if query_id == 0 || result_id.is_empty() {
            return Err(RpcError::new(400, "缺少 GIF 搜索结果"));
        }
        let mut fields: Vec<(&str, TlValue)> = vec![
            ("peer", object(peer)),
            ("random_id", long(random_i64())),
            ("query_id", long(query_id)),
            ("id", string(result_id)),
            ("clear_draft", bool_val(true)),
        ];
        if let Some(reply) = req.get("reply_to") {
            let rname = reply.text_of("@type");
            if rname == "inputMessageReplyToMessage" || rname == "messageReplyToMessage" {
                let mid = j_i32(reply, "message_id");
                if mid > 0 { fields.push(("reply_to", object(obj("inputReplyToMessage", vec![("reply_to_msg_id", int(mid))])))); }
            }
        }
        let res = self.call(obj("messages.sendInlineBotResult", fields))?;
        self.process_updates_result(&res);
        Ok(empty_ok())
    }

    fn stop_poll(&mut self, req: &Json) -> Result<Json, RpcError> {
        let chat_id = j_i64(req, "chat_id");
        let message_id = j_i32(req, "message_id");
        if message_id <= 0 { return Err(RpcError::new(400, "缺少投票消息编号")); }
        let peer = self.peer_for_chat(chat_id).ok_or_else(|| RpcError::new(404, "会话不存在"))?;
        let poll_id = self.message_cache.get(&(chat_id, message_id))
            .and_then(|m| m.get_obj("media"))
            .filter(|media| ctor_is(media, "messageMediaPoll"))
            .and_then(|media| media.get_obj("poll"))
            .map(|p| p.get_i64("id"))
            .unwrap_or(0);
        if poll_id == 0 { return Err(RpcError::new(400, "未找到可截止的投票")); }
        let poll = obj("poll", vec![
            ("id", long(poll_id)),
            ("closed", bool_val(true)),
            ("question", object(obj("textWithEntities", vec![("text", string("")), ("entities", vec(Vec::new()))]))),
            ("answers", vec(Vec::new())),
        ]);
        let media = obj("inputMediaPoll", vec![("poll", object(poll))]);
        let edit = obj("messages.editMessage", vec![
            ("peer", object(peer.clone())),
            ("id", int(message_id)),
            ("media", object(media)),
        ]);
        match self.call(edit) {
            Ok(res) => { self.process_updates_result(&res); }
            Err(e) if e.message.contains("MESSAGE_NOT_MODIFIED") => {}
            Err(e) => return Err(e),
        }
        let refresh = obj("messages.getPollResults", vec![
            ("peer", object(peer)),
            ("msg_id", int(message_id)),
        ]);
        if let Ok(res) = self.call(refresh) { self.process_updates_result(&res); }
        Ok(empty_ok())
    }

    fn call_dh_config(&mut self) -> Result<CallDhConfig, RpcError> {
        let call = obj("messages.getDhConfig", vec![
            ("version", int(0)),
            ("random_length", int(256)),
        ]);
        let res = self.call(call)?;
        let name = schema().ctor_name(res.ctor).unwrap_or("");
        let (g, p, random) = match name {
            "messages.dhConfig" => (
                res.get_i32("g").max(2) as u32,
                res.get_bytes("p"),
                res.get_bytes("random"),
            ),
            "messages.dhConfigNotModified" => {
                let (g, p, _) = self.ensure_dh_config()?;
                (g, p, Vec::new())
            }
            _ => return Err(RpcError::new(500, "获取通话 DH 参数失败")),
        };
        let cfg = CallDhConfig { g, p, random };
        cfg.validate().map_err(|e| RpcError::new(500, e))?;
        Ok(cfg)
    }

    fn call_json_from_session(s: &CallSession) -> Json {
        Json::obj(vec![
            ("@type", "call".into()),
            ("id", s.id.into()),
            ("access_hash", s.access_hash.into()),
            ("user_id", s.user_id.into()),
            ("video", s.video.into()),
            ("outgoing", s.outgoing.into()),
            ("state", s.state.clone().into()),
            ("key_fingerprint", s.key_fingerprint.into()),
            ("g_a_hash_hex", bytes_to_hex(&s.peer_g_a_hash).into()),
            ("g_b_hex", bytes_to_hex(&s.peer_g_b).into()),
            ("g_a_or_b_hex", bytes_to_hex(&s.peer_g_a_or_b).into()),
            ("started", s.started.into()),
            ("connections", Json::Arr(s.connections.clone())),
        ])
    }

    fn emit_call_update(&self, id: i64) {
        if let Some(s) = self.calls.get(&id) {
            emit(self.handle, Json::obj(vec![
                ("@type", "updateCall".into()),
                ("call", Self::call_json_from_session(s)),
            ]));
        }
    }

    fn other_call_user(&self, admin_id: i64, participant_id: i64) -> i64 {
        if admin_id == self.me_id { participant_id } else { admin_id }
    }

    fn call_peer(id: i64, access_hash: i64) -> TlObject {
        obj("inputPhoneCall", vec![
            ("id", long(id)),
            ("access_hash", long(access_hash)),
        ])
    }

    fn call_protocol() -> TlObject {
        let mut versions = engine::protocol_versions();
        if versions.is_empty() {
            versions = vec!["9.0.0".to_string(), "8.0.0".to_string()];
        }
        let lib_versions: Vec<TlValue> = versions.iter().map(|v| string(v)).collect();
        obj("phoneCallProtocol", vec![
            ("udp_p2p", bool_val(true)),
            ("udp_reflector", bool_val(true)),
            ("min_layer", int(65)),
            ("max_layer", int(92)),
            ("library_versions", vec(lib_versions)),
        ])
    }

    fn handle_call_object(&mut self, pc: &TlObject) {
        let ctor = schema().ctor_name(pc.ctor).unwrap_or("").to_string();
        let id = pc.get_i64("id");
        if id == 0 { return; }
        match ctor.as_str() {
            "phoneCallRequested" => {
                let admin_id = pc.get_i64("admin_id");
                let participant_id = pc.get_i64("participant_id");
                let user_id = self.other_call_user(admin_id, participant_id);
                let access_hash = pc.get_i64("access_hash");
                let g_a_hash = pc.get_bytes("g_a_hash");
                let video = pc.get_bool("video");
                let date = pc.get_i32("date");
                let session = self.calls.entry(id).or_insert_with(|| CallSession {
                    id,
                    access_hash,
                    user_id,
                    video,
                    outgoing: false,
                    state: "requested".into(),
                    peer_g_a_hash: g_a_hash,
                    peer_g_b: Vec::new(),
                    peer_g_a_or_b: Vec::new(),
                    dh: None,
                    cipher: None,
                    external: true,
                    key_fingerprint: 0,
                    started: date,
                    connections: Vec::new(),
                });
                session.access_hash = access_hash;
                session.user_id = user_id;
                session.video = video;
                session.state = "requested".into();
                session.peer_g_a_hash = pc.get_bytes("g_a_hash");
                session.external = true;
                self.emit_call_update(id);
                let _ = self.call(obj("phone.receivedCall", vec![
                    ("peer", object(Self::call_peer(id, access_hash))),
                ]));
            }
            "phoneCallAccepted" => {
                let g_b = pc.get_bytes("g_b");
                let (access_hash, user_id, video) = {
                    let Some(s) = self.calls.get_mut(&id) else { return };
                    s.state = "accepted".into();
                    s.started = pc.get_i32("date");
                    s.peer_g_b = g_b.clone();
                    (s.access_hash, s.user_id, s.video)
                };
                // 外部媒体引擎模式：主叫拿到 g_b 后自行 exchangeKeys 并 confirmCall。
                if self.calls.get(&id).map(|s| s.external).unwrap_or(false) {
                    self.emit_call_update(id);
                    return;
                }
                if let Some(access_hash) = Some(access_hash) {
                    let mut computed: Option<(Vec<u8>, i64)> = None;
                    let mut restore_dh = None;
                    if let Some(s) = self.calls.get_mut(&id) {
                        if let Some(CallDhState::Caller(dh)) = s.dh.take() {
                            match dh.compute_key(&g_b) {
                                Ok((key, fp)) => {
                                    s.cipher = SignalingCipher::new(&key, true).ok();
                                    s.key_fingerprint = fp;
                                    computed = Some((key, fp));
                                    restore_dh = Some(dh);
                                }
                                Err(_) => { restore_dh = Some(dh); }
                            }
                        }
                        if let Some(dh) = restore_dh.take() { s.dh = Some(CallDhState::Caller(dh)); }
                    }
                    if let Some((_key, fp)) = computed {
                        let g_a = {
                            let Some(s) = self.calls.get_mut(&id) else { return };
                            match s.dh.as_ref() {
                                Some(CallDhState::Caller(dh)) => dh.g_a().to_vec(),
                                _ => Vec::new(),
                            }
                        };
                        if !g_a.is_empty() {
                            let confirm = obj("phone.confirmCall", vec![
                                ("peer", object(Self::call_peer(id, access_hash))),
                                ("g_a", bytes(g_a)),
                                ("key_fingerprint", long(fp)),
                                ("protocol", object(Self::call_protocol())),
                            ]);
                            if let Ok(res) = self.call(confirm) {
                                if let Some(inner) = res.get_obj("phone_call").cloned() {
                                    self.handle_call_object(&inner);
                                }
                            }
                        }
                    }
                }
                let (_user_id, _video) = (user_id, video);
                self.emit_call_update(id);
            }
            "phoneCall" => {
                let g_a_or_b = pc.get_bytes("g_a_or_b");
                let key_fp = pc.get_i64("key_fingerprint");
                let start_date = pc.get_i32("start_date");
                let mut need_compute = false;
                if let Some(s) = self.calls.get_mut(&id) {
                    if !s.external && s.cipher.is_none() && matches!(s.dh, Some(CallDhState::Callee(_))) {
                        need_compute = true;
                    }
                }
                if need_compute {
                    let hash = self.calls.get(&id).map(|s| s.peer_g_a_hash.clone()).unwrap_or_default();
                    let mut computed = None;
                    if let Some(s) = self.calls.get_mut(&id) {
                        if let Some(CallDhState::Callee(dh)) = s.dh.take() {
                            match dh.compute_key(&g_a_or_b, &hash) {
                                Ok((key, fp)) => {
                                    s.cipher = SignalingCipher::new(&key, false).ok();
                                    s.key_fingerprint = fp;
                                    computed = Some(fp);
                                }
                                Err(_) => {}
                            }
                            if computed.is_none() { s.dh = Some(CallDhState::Callee(dh)); }
                        }
                    }
                    let _ = computed;
                }
                if let Some(s) = self.calls.get_mut(&id) {
                    s.state = "active".into();
                    if start_date > 0 { s.started = start_date; }
                    if s.key_fingerprint == 0 { s.key_fingerprint = key_fp; }
                    s.peer_g_a_or_b = g_a_or_b.clone();
                    if let Some(list) = pc.get_vec("connections") {
                        let parsed: Vec<Json> = list.iter().filter_map(|v| match v {
                            TlValue::Object(c) => Some(call_connection_json(c)),
                            _ => None,
                        }).collect();
                        if !parsed.is_empty() { s.connections = parsed; }
                    }
                }
                self.emit_call_update(id);
            }
            "phoneCallDiscarded" => {
                if let Some(s) = self.calls.get_mut(&id) {
                    s.state = "discarded".into();
                    s.cipher = None;
                }
                self.emit_call_update(id);
            }
            "phoneCallEmpty" => {
                if let Some(s) = self.calls.get_mut(&id) {
                    s.state = "discarded".into();
                    s.cipher = None;
                }
                self.emit_call_update(id);
            }
            _ => {}
        }
    }

    fn handle_call_signaling(&mut self, id: i64, data: &[u8]) {
        if self.calls.get(&id).map(|s| s.external).unwrap_or(false) {
            let data_hex = bytes_to_hex(data);
            emit(self.handle, Json::obj(vec![
                ("@type", "updateCallSignaling".into()),
                ("call_id", id.into()),
                ("payload", String::new().into()),
                ("data_hex", data_hex.into()),
            ]));
            return;
        }
        let mut payloads = Vec::new();
        let mut ack_packet = None;
        if let Some(s) = self.calls.get_mut(&id) {
            if let Some(cipher) = s.cipher.as_mut() {
                if let Ok(list) = cipher.decrypt_messages(data) {
                    payloads = list;
                }
                let acks = cipher.drain_acks();
                if let Ok(Some(packet)) = cipher.encrypt_acks(&acks) {
                    ack_packet = Some(packet);
                }
            }
        }
        if let Some(packet) = ack_packet {
            if let Some(s) = self.calls.get(&id) {
                let _ = self.call(obj("phone.sendSignalingData", vec![
                    ("peer", object(Self::call_peer(s.id, s.access_hash))),
                    ("data", bytes(packet)),
                ]));
            }
        }
        for p in payloads {
            let text = String::from_utf8_lossy(&p).to_string();
            emit(self.handle, Json::obj(vec![
                ("@type", "updateCallSignaling".into()),
                ("call_id", id.into()),
                ("payload", text.into()),
            ]));
        }
    }

    fn start_call(&mut self, req: &Json) -> Result<Json, RpcError> {
        let user_id = j_i64(req, "user_id");
        if user_id == 0 { return Err(RpcError::new(400, "缺少通话对象")); }
        let video = req.get("video").and_then(|v| v.as_bool()).unwrap_or(false);
        let access = match self.users.get(&user_id) {
            Some(u) => u.access_hash,
            None => {
                let fetched = self.fetch_user(user_id, 0)?;
                fetched.map(|u| u.get_i64("access_hash")).unwrap_or(0)
            }
        };
        let g_a_hash_req = req.get("g_a_hash").and_then(|v| v.as_str()).map(hex_to_bytes).unwrap_or_default();
        let (caller, g_a_hash): (Option<CallerDh>, Vec<u8>) = if !g_a_hash_req.is_empty() {
            if g_a_hash_req.len() != 32 {
                return Err(RpcError::new(400, "通话公钥哈希长度无效"));
            }
            (None, g_a_hash_req)
        } else {
            let cfg = self.call_dh_config()?;
            let caller = CallerDh::new(cfg).map_err(|e| RpcError::new(500, format!("生成通话密钥失败：{e}")))?;
            let hash = caller.g_a_hash().to_vec();
            (Some(caller), hash)
        };
        let external = caller.is_none();
        let random_id = random_i64() as i32;
        let mut fields: Vec<(&str, TlValue)> = vec![
            ("user_id", object(input_user(user_id, access))),
            ("random_id", int(random_id)),
            ("g_a_hash", bytes(g_a_hash)),
            ("protocol", object(Self::call_protocol())),
        ];
        if video { fields.push(("video", bool_val(true))); }
        let res = self.call(obj("phone.requestCall", fields))?;
        let inner = res.get_obj("phone_call").cloned()
            .ok_or_else(|| RpcError::new(500, "发起通话未返回通话对象"))?;
        let id = inner.get_i64("id");
        let access_hash = inner.get_i64("access_hash");
        if id == 0 { return Err(RpcError::new(500, "发起通话返回的通话编号无效")); }
        self.calls.insert(id, CallSession {
            id,
            access_hash,
            user_id,
            video,
            outgoing: true,
            state: "waiting".into(),
            peer_g_a_hash: Vec::new(),
            peer_g_b: Vec::new(),
            peer_g_a_or_b: Vec::new(),
            dh: caller.map(CallDhState::Caller),
            cipher: None,
            external,
            key_fingerprint: 0,
            started: now_secs(),
            connections: Vec::new(),
        });
        self.emit_call_update(id);
        Ok(Self::call_json_from_session(self.calls.get(&id).unwrap()))
    }

    fn accept_call(&mut self, req: &Json) -> Result<Json, RpcError> {
        let call_id = j_i64(req, "call_id");
        let session_info = self.calls.get(&call_id).map(|s| (s.user_id, s.access_hash, s.video, s.peer_g_a_hash.clone()));
        let Some((_user_id, access_hash, _video, peer_hash)) = session_info else {
            return Err(RpcError::new(404, "来电不存在"));
        };
        if !self.calls.get(&call_id).map(|s| s.state == "requested").unwrap_or(false) {
            return Err(RpcError::new(400, "通话已经接起"));
        }
        let g_b_req = req.get("g_b").and_then(|v| v.as_str()).map(hex_to_bytes).unwrap_or_default();
        let (g_b, callee): (Vec<u8>, Option<CalleeDh>) = if !g_b_req.is_empty() {
            (g_b_req, None)
        } else {
            let cfg = self.call_dh_config()?;
            let callee = CalleeDh::new(cfg, &peer_hash).map_err(|e| RpcError::new(500, format!("生成通话密钥失败：{e}")))?;
            let g_b = callee.g_b().to_vec();
            (g_b, Some(callee))
        };
        let external = callee.is_none();
        let res = self.call(obj("phone.acceptCall", vec![
            ("peer", object(Self::call_peer(call_id, access_hash))),
            ("g_b", bytes(g_b)),
            ("protocol", object(Self::call_protocol())),
        ]))?;
        if let Some(s) = self.calls.get_mut(&call_id) {
            s.dh = callee.map(CallDhState::Callee);
            s.state = "accepted".into();
            s.external = external;
        }
        if let Some(inner) = res.get_obj("phone_call").cloned() {
            self.handle_call_object(&inner);
        } else {
            self.emit_call_update(call_id);
        }
        let s = self.calls.get(&call_id).ok_or_else(|| RpcError::new(500, "接听通话后状态丢失"))?;
        Ok(Self::call_json_from_session(s))
    }

    fn confirm_call(&mut self, req: &Json) -> Result<Json, RpcError> {
        let call_id = j_i64(req, "call_id");
        let g_b = req.get("g_b").and_then(|v| v.as_str()).map(hex_to_bytes).unwrap_or_default();
        let external_g_a = req.get("g_a").and_then(|v| v.as_str()).map(hex_to_bytes).unwrap_or_default();
        let external_fp = req.get("key_fingerprint").and_then(|v| v.as_i64()).unwrap_or(0);
        let Some(s) = self.calls.get(&call_id) else { return Err(RpcError::new(404, "通话不存在")); };
        if !s.outgoing { return Err(RpcError::new(400, "只有主叫可以确认通话")); }
        let access_hash = s.access_hash;
        let (fp, g_a) = if !external_g_a.is_empty() && external_fp != 0 && g_b.is_empty() {
            if let Some(s) = self.calls.get_mut(&call_id) {
                s.external = true;
                s.key_fingerprint = external_fp;
            }
            (external_fp, external_g_a)
        } else {
            if g_b.is_empty() { return Err(RpcError::new(400, "缺少对方的通话公钥")); }
            let (key, fp, g_a) = {
                let s = self.calls.get_mut(&call_id).unwrap();
                let Some(CallDhState::Caller(dh)) = s.dh.take() else { return Err(RpcError::new(400, "通话密钥尚未生成")); };
                match dh.compute_key(&g_b) {
                    Ok((key, fp)) => {
                        let g_a = dh.g_a().to_vec();
                        s.cipher = SignalingCipher::new(&key, true).ok();
                        s.key_fingerprint = fp;
                        s.dh = Some(CallDhState::Caller(dh));
                        (key, fp, g_a)
                    }
                    Err(e) => {
                        s.dh = Some(CallDhState::Caller(dh));
                        return Err(RpcError::new(400, format!("计算通话密钥失败：{e}")));
                    }
                }
            };
            let _ = key;
            (fp, g_a)
        };
        let res = self.call(obj("phone.confirmCall", vec![
            ("peer", object(Self::call_peer(call_id, access_hash))),
            ("g_a", bytes(g_a)),
            ("key_fingerprint", long(fp)),
            ("protocol", object(Self::call_protocol())),
        ]))?;
        if let Some(s) = self.calls.get_mut(&call_id) { s.state = "active".into(); }
        if let Some(inner) = res.get_obj("phone_call").cloned() {
            self.handle_call_object(&inner);
        } else {
            self.emit_call_update(call_id);
        }
        let s = self.calls.get(&call_id).ok_or_else(|| RpcError::new(500, "确认通话后状态丢失"))?;
        Ok(Self::call_json_from_session(s))
    }

    fn discard_call(&mut self, req: &Json) -> Result<Json, RpcError> {
        let call_id = j_i64(req, "call_id");
        let reason = req.text_of("reason");
        let duration = j_i32(req, "duration").max(0);
        let video = req.get("video").and_then(|v| v.as_bool()).unwrap_or(false);
        let Some(s) = self.calls.get(&call_id) else { return Ok(empty_ok()); };
        let access_hash = s.access_hash;
        let reason_ctor = match reason.as_str() {
            "missed" => "phoneCallDiscardReasonMissed",
            "busy" => "phoneCallDiscardReasonBusy",
            "disconnect" => "phoneCallDiscardReasonDisconnect",
            _ => "phoneCallDiscardReasonHangup",
        };
        let mut fields: Vec<(&str, TlValue)> = vec![
            ("peer", object(Self::call_peer(call_id, access_hash))),
            ("duration", int(duration)),
            ("reason", object(obj(reason_ctor, vec![]))),
            ("connection_id", long(0)),
        ];
        if video { fields.insert(0, ("video", bool_val(true))); }
        match self.call(obj("phone.discardCall", fields)) {
            Ok(res) => self.process_updates_result(&res),
            Err(e) if e.message.contains("CALL_PROTOCOL_LAYER_INVALID") || e.message.contains("CALL_ALREADY_DECLINED") => {}
            Err(e) => return Err(e),
        }
        if let Some(s) = self.calls.get_mut(&call_id) {
            s.state = "discarded".into();
            s.cipher = None;
        }
        self.emit_call_update(call_id);
        Ok(empty_ok())
    }

    fn send_call_signaling(&mut self, req: &Json) -> Result<Json, RpcError> {
        let call_id = j_i64(req, "call_id");
        let payload = req.text_of("payload");
        if payload.is_empty() { return Err(RpcError::new(400, "缺少通话信令内容")); }
        let (access_hash, packet) = {
            let Some(s) = self.calls.get_mut(&call_id) else { return Err(RpcError::new(404, "通话不存在")); };
            let Some(cipher) = s.cipher.as_mut() else { return Err(RpcError::new(400, "通话密钥尚未就绪")); };
            let packet = cipher.encrypt_message(payload.as_bytes()).map_err(|e| RpcError::new(500, e))?;
            (s.access_hash, packet)
        };
        self.call(obj("phone.sendSignalingData", vec![
            ("peer", object(Self::call_peer(call_id, access_hash))),
            ("data", bytes(packet)),
        ]))?;
        Ok(empty_ok())
    }

    /// 外部媒体引擎模式：直接发送已由引擎加密的信令数据。
    fn send_call_raw_signaling(&mut self, req: &Json) -> Result<Json, RpcError> {
        let call_id = j_i64(req, "call_id");
        let data = req.text_of("data_hex");
        let packet = hex_to_bytes(&data);
        if packet.is_empty() { return Err(RpcError::new(400, "缺少通话信令数据")); }
        let Some(s) = self.calls.get(&call_id) else { return Err(RpcError::new(404, "通话不存在")); };
        let access_hash = s.access_hash;
        self.call(obj("phone.sendSignalingData", vec![
            ("peer", object(Self::call_peer(call_id, access_hash))),
            ("data", bytes(packet)),
        ]))?;
        Ok(empty_ok())
    }

    fn call_engine_status(&mut self) -> Result<Json, RpcError> {
        match engine::available() {
            Ok(()) => Ok(Json::obj(vec![
                ("@type", "callEngineStatus".into()),
                ("available", true.into()),
                ("versions", Json::Arr(engine::protocol_versions().into_iter().map(Json::Str).collect())),
            ])),
            Err(e) => Ok(Json::obj(vec![
                ("@type", "callEngineStatus".into()),
                ("available", false.into()),
                ("error", e.into()),
            ])),
        }
    }

    fn call_engine_dh_config(&mut self) -> Result<Json, RpcError> {
        let cfg = self.call_dh_config()?;
        Ok(Json::obj(vec![
            ("@type", "callEngineDhConfig".into()),
            ("g", (cfg.g as i64).into()),
            ("p_hex", bytes_to_hex(&cfg.p).into()),
            ("random_hex", bytes_to_hex(&cfg.random).into()),
        ]))
    }

    fn call_engine_create_call(&mut self, req: &Json) -> Result<Json, RpcError> {
        let user_id = j_i64(req, "user_id");
        if user_id == 0 { return Err(RpcError::new(400, "缺少通话对象")); }
        engine::create_call(self.handle, user_id).map_err(|e| RpcError::new(500, e))?;
        Ok(empty_ok())
    }

    fn call_engine_init_exchange(&mut self, req: &Json) -> Result<Json, RpcError> {
        let user_id = j_i64(req, "user_id");
        let g = j_i32(req, "g");
        let p = hex_to_bytes(&req.text_of("p_hex"));
        let random = hex_to_bytes(&req.text_of("random_hex"));
        let hash_hex = req.text_of("g_a_hash_hex");
        let hash = if hash_hex.is_empty() { None } else { Some(hex_to_bytes(&hash_hex)) };
        let out = engine::init_exchange(
            self.handle,
            user_id,
            g,
            &p,
            &random,
            hash.as_deref(),
        ).map_err(|e| RpcError::new(500, e))?;
        Ok(Json::obj(vec![
            ("@type", "callEngineExchange".into()),
            ("key_hex", bytes_to_hex(&out).into()),
        ]))
    }

    fn call_engine_exchange_keys(&mut self, req: &Json) -> Result<Json, RpcError> {
        let user_id = j_i64(req, "user_id");
        let g_a_or_b = hex_to_bytes(&req.text_of("g_a_or_b_hex"));
        if g_a_or_b.is_empty() { return Err(RpcError::new(400, "缺少通话公钥")); }
        let fingerprint = req.get("key_fingerprint").and_then(|v| v.as_i64()).unwrap_or(0);
        let (fp, key) = engine::exchange_keys(self.handle, user_id, &g_a_or_b, fingerprint)
            .map_err(|e| RpcError::new(500, e))?;
        Ok(Json::obj(vec![
            ("@type", "callEngineAuth".into()),
            ("key_fingerprint", fp.into()),
            ("g_a_or_b_hex", bytes_to_hex(&key).into()),
        ]))
    }

    fn call_engine_connect(&mut self, req: &Json) -> Result<Json, RpcError> {
        let user_id = j_i64(req, "user_id");
        let connections = req.get("connections").and_then(|v| v.as_arr()).unwrap_or(&[]);
        if connections.is_empty() { return Err(RpcError::new(400, "通话连接列表为空")); }
        let p2p_allowed = req.get("p2p_allowed").and_then(|v| v.as_bool()).unwrap_or(true);
        engine::connect(self.handle, user_id, connections, p2p_allowed)
            .map_err(|e| RpcError::new(500, e))?;
        Ok(empty_ok())
    }

    fn call_engine_set_audio(&mut self, req: &Json) -> Result<Json, RpcError> {
        let user_id = j_i64(req, "user_id");
        let video = req.get("video").and_then(|v| v.as_bool()).unwrap_or(false);
        engine::set_audio(self.handle, user_id, video).map_err(|e| RpcError::new(500, e))?;
        Ok(empty_ok())
    }

    fn call_engine_send_signaling(&mut self, req: &Json) -> Result<Json, RpcError> {
        let user_id = j_i64(req, "user_id");
        let data = hex_to_bytes(&req.text_of("data_hex"));
        if data.is_empty() { return Err(RpcError::new(400, "缺少通话信令数据")); }
        engine::send_signaling(self.handle, user_id, &data).map_err(|e| RpcError::new(500, e))?;
        Ok(empty_ok())
    }

    fn call_engine_mute(&mut self, req: &Json, mute: bool) -> Result<Json, RpcError> {
        let user_id = j_i64(req, "user_id");
        let res = if mute { engine::mute(self.handle, user_id) } else { engine::unmute(self.handle, user_id) };
        res.map_err(|e| RpcError::new(500, e))?;
        Ok(empty_ok())
    }

    fn call_engine_stop(&mut self, req: &Json) -> Result<Json, RpcError> {
        let user_id = j_i64(req, "user_id");
        let _ = engine::stop(self.handle, user_id);
        Ok(empty_ok())
    }

    fn get_call_state(&mut self, req: &Json) -> Result<Json, RpcError> {
        let call_id = j_i64(req, "call_id");
        let Some(s) = self.calls.get(&call_id) else { return Err(RpcError::new(404, "通话不存在")); };
        Ok(Self::call_json_from_session(s))
    }
}

fn hex_to_bytes(s: &str) -> Vec<u8> {
    let clean: Vec<u8> = s.bytes().filter(|b| b.is_ascii_hexdigit()).collect();
    let mut out = Vec::with_capacity(clean.len() / 2);
    let mut i = 0;
    while i + 1 < clean.len() {
        let hi = (clean[i] as char).to_digit(16).unwrap_or(0) as u8;
        let lo = (clean[i + 1] as char).to_digit(16).unwrap_or(0) as u8;
        out.push((hi << 4) | lo);
        i += 2;
    }
    out
}

fn bytes_to_hex(data: &[u8]) -> String {
    let mut out = String::with_capacity(data.len() * 2);
    for b in data {
        out.push_str(&format!("{b:02x}"));
    }
    out
}

fn call_connection_json(c: &TlObject) -> Json {
    let ctor = schema().ctor_name(c.ctor).unwrap_or("");
    if ctor == "phoneConnectionWebrtc" {
        Json::obj(vec![
            ("@type", "callConnectionWebrtc".into()),
            ("id", c.get_i64("id").into()),
            ("ip", c.get_str("ip").into()),
            ("ipv6", c.get_str("ipv6").into()),
            ("port", c.get_i32("port").into()),
            ("turn", c.get_bool("turn").into()),
            ("stun", c.get_bool("stun").into()),
            ("username", c.get_str("username").into()),
            ("password", c.get_str("password").into()),
        ])
    } else {
        Json::obj(vec![
            ("@type", "callConnection".into()),
            ("id", c.get_i64("id").into()),
            ("ip", c.get_str("ip").into()),
            ("ipv6", c.get_str("ipv6").into()),
            ("port", c.get_i32("port").into()),
            ("tcp", c.get_bool("tcp").into()),
            ("peer_tag", bytes_to_hex(&c.get_bytes("peer_tag")).into()),
        ])
    }
}


fn is_call_json(jm: &Json) -> bool {
    jm.get("content")
        .map(|c| c.text_of("@type") == "messageCall")
        .unwrap_or(false)
}

fn call_json_is_missed(jm: &Json) -> bool {
    jm.get("content")
        .and_then(|c| c.get("call"))
        .and_then(|call| call.get("discard_reason"))
        .map(|r| r.text_of("@type") == "callDiscardReasonMissed")
        .unwrap_or(false)
}
