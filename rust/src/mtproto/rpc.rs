//! 自研 MTProto RPC 连接：加密会话、initConnection 包装、rpc_result 路由与服务消息处理。

use std::collections::VecDeque;
use std::fs;
use std::net::SocketAddr;
use std::path::Path;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use super::auth::{
    auth_create_key, auth_step1, auth_step2, auth_step3, AuthFinished,
};
use super::crypto::random_bytes;
use super::mtp::{
    pack_plain_message_now, unpack_plain_message, EncryptedSession,
};
use super::schema::{
    deserialize_object, long, obj, serialize_tl, TlObject, TL_LAYER,
};
use super::tl::{TlReader, TlWriter};
use super::proxy::ProxyConfig;
use super::transport::ObfuscatedIntermediate;

const CTOR_RPC_RESULT: u32 = 0xf35c6d01;
const CTOR_RPC_ERROR: u32 = 0x2144ca19;
const CTOR_MSG_CONTAINER: u32 = 0x73f1f8dc;
const CTOR_NEW_SESSION_CREATED: u32 = 0x9ec20908;
const CTOR_BAD_SERVER_SALT: u32 = 0xedab447b;
const CTOR_BAD_MSG_NOTIFICATION: u32 = 0xa7eff811;
const CTOR_MSGS_ACK: u32 = 0x62d6b459;
const CTOR_GZIP_PACKED: u32 = 0x3072cfa1;
const CTOR_UPDATES_TOO_LONG: u32 = 0xe317af7e;
const CTOR_UPDATE_SHORT: u32 = 0x78d02420;
const CTOR_UPDATES: u32 = 0x74ae4240;
const CTOR_UPDATES_COMBINED: u32 = 0x725b04c3;
const CTOR_INVOKE_WITH_LAYER: u32 = 0xda9b0d0d;
const CTOR_INIT_CONNECTION: u32 = 0xc1cd5ea9;
const DEFAULT_RPC_TIMEOUT: Duration = Duration::from_secs(20);

#[derive(Debug, Clone)]
pub struct RpcError {
    pub code: i32,
    pub message: String,
}

impl RpcError {
    pub fn new(code: i32, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }
}

impl std::fmt::Display for RpcError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}", self.message)
    }
}

#[derive(Clone, Debug)]
pub struct ClientIdentity {
    pub device_model: String,
    pub system_version: String,
    pub app_version: String,
    pub system_lang_code: String,
    pub lang_pack: String,
    pub lang_code: String,
}

impl Default for ClientIdentity {
    fn default() -> Self {
        Self {
            device_model: "Nagigram Desktop".into(),
            system_version: "Desktop".into(),
            app_version: "0.0.0".into(),
            system_lang_code: "zh-hans".into(),
            lang_pack: "android".into(),
            lang_code: "zh".into(),
        }
    }
}

#[derive(Clone, Debug)]
pub struct SavedAuth {
    pub dc_id: i32,
    pub auth_key: [u8; 256],
    pub first_salt: i64,
    pub time_offset: i32,
}

impl SavedAuth {
    pub fn save(&self, path: &Path) -> Result<(), String> {
        let mut out = Vec::with_capacity(4 + 4 + 4 + 8 + 4 + 256);
        out.extend_from_slice(b"NGMT");
        out.extend_from_slice(&1u32.to_le_bytes());
        out.extend_from_slice(&self.dc_id.to_le_bytes());
        out.extend_from_slice(&self.first_salt.to_le_bytes());
        out.extend_from_slice(&self.time_offset.to_le_bytes());
        out.extend_from_slice(&self.auth_key);
        if let Some(parent) = path.parent() {
            let _ = fs::create_dir_all(parent);
        }
        fs::write(path, &out).map_err(|e| format!("保存授权密钥失败：{e}"))
    }

    pub fn load(path: &Path) -> Option<Self> {
        let data = fs::read(path).ok()?;
        if data.len() < 4 + 4 + 4 + 8 + 4 + 256 || &data[..4] != b"NGMT" {
            return None;
        }
        let dc_id = i32::from_le_bytes(data[8..12].try_into().ok()?);
        let first_salt = i64::from_le_bytes(data[12..20].try_into().ok()?);
        let time_offset = i32::from_le_bytes(data[20..24].try_into().ok()?);
        let mut auth_key = [0u8; 256];
        auth_key.copy_from_slice(&data[24..280]);
        Some(Self {
            dc_id,
            auth_key,
            first_salt,
            time_offset,
        })
    }
}

pub fn dc_addr(dc_id: i32) -> (&'static str, u16) {
    match dc_id {
        1 => ("149.154.175.50", 443),
        2 => ("149.154.167.50", 443),
        3 => ("149.154.175.100", 443),
        4 => ("149.154.167.91", 443),
        5 => ("91.108.56.130", 443),
        _ => ("149.154.167.50", 443),
    }
}

/// 同一 DC 的多个官方入口与端口，用于直连时并行探测最快且真正能完成 MTProto 往返的线路。
/// 只使用固定 IPv4/IPv6 地址，不依赖 DNS，也不引入任何代理节点。
pub fn dc_candidates(dc_id: i32) -> Vec<SocketAddr> {
    let (ips, v6): (&[&str], &str) = match dc_id {
        1 => (&["149.154.175.50", "149.154.175.53"], "2001:b28:f23d:f001::a"),
        2 => (&["149.154.167.50", "149.154.167.51"], "2001:67c:4e8:f002::a"),
        3 => (&["149.154.175.100"], "2001:b28:f23d:f003::a"),
        4 => (&["149.154.167.91", "149.154.167.92"], "2001:67c:4e8:f004::a"),
        5 => (&["91.108.56.130", "149.154.171.5"], "2001:b28:f23f:f005::a"),
        _ => (&["149.154.167.50", "149.154.167.51"], "2001:67c:4e8:f002::a"),
    };
    let mut out = Vec::new();
    let mut push = |host: &str, port: u16| {
        let text = if host.contains(':') {
            format!("[{host}]:{port}")
        } else {
            format!("{host}:{port}")
        };
        if let Ok(addr) = text.parse::<SocketAddr>() {
            if !out.contains(&addr) {
                out.push(addr);
            }
        }
    };
    for (i, host) in ips.iter().enumerate() {
        push(host, 443);
        // 第一个地址同时尝试 Telegram 官方备用端口，绕开运营商对 443 端口的单独限速。
        if i == 0 {
            push(host, 5222);
            push(host, 80);
        }
    }
    push(v6, 443);
    out
}

pub struct MtClient {
    transport: ObfuscatedIntermediate,
    pub session: EncryptedSession,
    pub dc_id: i32,
    pub api_id: i32,
    pub identity: ClientIdentity,
    initialized: bool,
    pending_updates: VecDeque<Vec<u8>>,
    rpc_timeout: Duration,
}

impl MtClient {
    /// 连接指定 DC 并完成 auth key 握手。
    pub fn connect(
        dc_id: i32,
        api_id: i32,
        identity: ClientIdentity,
        proxy: Option<&ProxyConfig>,
        timeout: Duration,
    ) -> Result<(Self, SavedAuth), String> {
        let (host, port) = dc_addr(dc_id);
        let mut transport = match proxy {
            Some(p) => ObfuscatedIntermediate::connect_proxied(p, dc_id, timeout),
            None => ObfuscatedIntermediate::connect(format!("{host}:{port}").as_str(), timeout),
        }
        .map_err(|e| format!("连接 DC{dc_id} 失败：{e}"))?;

        let mut nonce = [0u8; 16];
        nonce.copy_from_slice(&random_bytes(16));
        let (req1, s1) = auth_step1(nonce);
        transport
            .send_payload(&pack_plain_message_now(&req1))
            .map_err(|e| format!("发送 req_pq_multi 失败：{e}"))?;
        let res_pq_body = recv_plain_body(&mut transport)?;

        let mut new_nonce = [0u8; 32];
        new_nonce.copy_from_slice(&random_bytes(32));
        let mut rsa_random = [0u8; 224];
        rsa_random.copy_from_slice(&random_bytes(224));
        let (req2, s2) = auth_step2(&s1, &res_pq_body, new_nonce, &rsa_random)?;
        transport
            .send_payload(&pack_plain_message_now(&req2))
            .map_err(|e| format!("发送 req_DH_params 失败：{e}"))?;
        let server_dh_body = recv_plain_body(&mut transport)?;

        let mut b = [0u8; 256];
        b.copy_from_slice(&random_bytes(256));
        let mut pad = [0u8; 16];
        pad.copy_from_slice(&random_bytes(16));
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_secs() as i32)
            .unwrap_or(0);
        let (req3, s3) = auth_step3(&s2, &server_dh_body, &b, &pad, now)?;
        transport
            .send_payload(&pack_plain_message_now(&req3))
            .map_err(|e| format!("发送 set_client_DH_params 失败：{e}"))?;
        let dh_gen_body = recv_plain_body(&mut transport)?;
        let done: AuthFinished = auth_create_key(&s3, &dh_gen_body)?;

        let session_id = i64::from_le_bytes(random_bytes(8).try_into().unwrap());
        let session = EncryptedSession::new(
            done.auth_key,
            done.first_salt,
            session_id,
            done.time_offset,
        );
        let saved = SavedAuth {
            dc_id,
            auth_key: done.auth_key,
            first_salt: done.first_salt,
            time_offset: done.time_offset,
        };
        let client = Self {
            transport,
            session,
            dc_id,
            api_id,
            identity,
            initialized: false,
            pending_updates: VecDeque::new(),
            rpc_timeout: DEFAULT_RPC_TIMEOUT,
        };
        Ok((client, saved))
    }

    /// 用已保存的 auth key 重连（跳过握手）。
    pub fn reconnect(
        dc_id: i32,
        api_id: i32,
        identity: ClientIdentity,
        saved: &SavedAuth,
        proxy: Option<&ProxyConfig>,
        timeout: Duration,
    ) -> Result<Self, String> {
        if let Some(p) = proxy {
            let transport = ObfuscatedIntermediate::connect_proxied(p, dc_id, timeout)
                .map_err(|e| format!("连接 DC{dc_id} 失败：{e}"))?;
            return Ok(Self::from_saved_transport(transport, dc_id, api_id, identity, saved));
        }
        let candidates = dc_candidates(dc_id);
        if candidates.is_empty() {
            return Err(format!("连接 DC{dc_id} 失败：没有可用入口"));
        }
        let probe_timeout = timeout.max(Duration::from_millis(1200));
        let deadline = Instant::now() + timeout;
        let (tx, rx) = std::sync::mpsc::channel::<Result<Self, String>>();
        let mut spawned = 0usize;
        for addr in candidates {
            let tx_one = tx.clone();
            let identity_one = identity.clone();
            let saved_one = saved.clone();
            let spawn_res = std::thread::Builder::new()
                .name(format!("ngmt-probe-{dc_id}"))
                .spawn(move || {
                    let r = Self::probe_saved_endpoint(addr, dc_id, api_id, identity_one, &saved_one, probe_timeout);
                    let _ = tx_one.send(r);
                });
            if spawn_res.is_ok() {
                spawned += 1;
            }
        }
        drop(tx);
        if spawned == 0 {
            let transport = ObfuscatedIntermediate::connect(format!("{}:{}", dc_addr(dc_id).0, dc_addr(dc_id).1).as_str(), timeout)
                .map_err(|e| format!("连接 DC{dc_id} 失败：{e}"))?;
            return Ok(Self::from_saved_transport(transport, dc_id, api_id, identity, saved));
        }
        let mut last_err = String::from("连接超时");
        loop {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                break;
            }
            match rx.recv_timeout(remaining) {
                Ok(Ok(client)) => return Ok(client),
                Ok(Err(e)) => last_err = e,
                Err(_) => break,
            }
        }
        Err(format!("连接 DC{dc_id} 失败：{last_err}"))
    }

    fn from_saved_transport(
        transport: ObfuscatedIntermediate,
        dc_id: i32,
        api_id: i32,
        identity: ClientIdentity,
        saved: &SavedAuth,
    ) -> Self {
        let session_id = i64::from_le_bytes(random_bytes(8).try_into().unwrap());
        let session = EncryptedSession::new(
            saved.auth_key,
            saved.first_salt,
            session_id,
            saved.time_offset,
        );
        Self {
            transport,
            session,
            dc_id,
            api_id,
            identity,
            initialized: false,
            pending_updates: VecDeque::new(),
            rpc_timeout: DEFAULT_RPC_TIMEOUT,
        }
    }

    fn probe_saved_endpoint(
        addr: SocketAddr,
        dc_id: i32,
        api_id: i32,
        identity: ClientIdentity,
        saved: &SavedAuth,
        timeout: Duration,
    ) -> Result<Self, String> {
        let transport = ObfuscatedIntermediate::connect_socket(addr, timeout)
            .map_err(|e| format!("{addr} 连接失败：{e}"))?;
        let mut client = Self::from_saved_transport(transport, dc_id, api_id, identity, saved);
        // 只做一条轻量 RPC：能完成 MTProto 往返的入口才是真正可用的线路，
        // 避免运营商只放行 TCP 握手但后续数据全部丢包时误判连接成功。
        let req = obj("help.getNearestDc", vec![]);
        match client.call_raw_timeout(&req, timeout) {
            Ok(_) => Ok(client),
            Err(e) => Err(format!("{addr} {}", e.message)),
        }
    }

    pub fn auth_key_id(&self) -> [u8; 8] {
        self.session.key_id()
    }

    fn build_wrapped_call(&self, call_bytes: &[u8]) -> Vec<u8> {
        if self.initialized {
            return call_bytes.to_vec();
        }
        // initConnection#c1cd5ea9
        let mut init = TlWriter::new();
        init.write_u32(CTOR_INIT_CONNECTION);
        init.write_i32(0); // flags（不带 proxy / params）
        init.write_i32(self.api_id);
        init.write_bytes(self.identity.device_model.as_bytes());
        init.write_bytes(self.identity.system_version.as_bytes());
        init.write_bytes(self.identity.app_version.as_bytes());
        init.write_bytes(self.identity.system_lang_code.as_bytes());
        init.write_bytes(self.identity.lang_pack.as_bytes());
        init.write_bytes(self.identity.lang_code.as_bytes());
        init.write_raw(call_bytes);
        let init_bytes = init.into_bytes();

        // invokeWithLayer#da9b0d0d layer:int query:!X
        let mut w = TlWriter::new();
        w.write_u32(CTOR_INVOKE_WITH_LAYER);
        w.write_i32(TL_LAYER);
        w.write_raw(&init_bytes);
        w.into_bytes()
    }

    fn send_body(&mut self, body: &[u8], content_related: bool) -> Result<i64, RpcError> {
        let (msg_id, packet) = self.session.encrypt_message(body, content_related);
        self.transport
            .send_payload(&packet)
            .map_err(|e| RpcError::new(-1, format!("发送失败：{e}")))?;
        Ok(msg_id)
    }

    fn send_ack(&mut self, msg_id: i64) {
        let mut w = TlWriter::new();
        w.write_u32(CTOR_MSGS_ACK);
        w.write_u32(0x1cb5c415);
        w.write_i32(1);
        w.write_i64(msg_id);
        let body = w.into_bytes();
        let (_id, packet) = self.session.encrypt_message(&body, false);
        let _ = self.transport.send_payload(&packet);
    }

    /// 发起 RPC 调用，返回原始结果字节（可能是 Object / Vector / Bool）。
    pub fn call_raw(&mut self, request: &TlObject) -> Result<Vec<u8>, RpcError> {
        let timeout = self.rpc_timeout;
        self.call_raw_timeout(request, timeout)
    }

    /// 带显式超时的 RPC 调用；默认超时用于常规请求，启动校验等场景可缩短等待。
    pub fn call_raw_timeout(&mut self, request: &TlObject, timeout: Duration) -> Result<Vec<u8>, RpcError> {
        let call_bytes = serialize_tl(request)
            .map_err(|e| RpcError::new(-2, format!("TL 编码失败：{e}")))?;
        let mut wrapped = self.build_wrapped_call(&call_bytes);
        let mut attempts = 0;
        loop {
            attempts += 1;
            let msg_id = self.send_body(&wrapped, true)?;
            self.initialized = true;
            match self.wait_response(msg_id, timeout) {
                WaitOutcome::Result(bytes) => return Ok(bytes),
                WaitOutcome::BadSalt(new_salt) => {
                    self.session.salt = new_salt;
                    if attempts >= 3 {
                        return Err(RpcError::new(-3, "服务器盐值反复失效"));
                    }
                    continue;
                }
                WaitOutcome::Retry => {
                    if attempts >= 3 {
                        return Err(RpcError::new(-4, "服务器要求重发消息次数过多"));
                    }
                    wrapped = self.build_wrapped_call(&call_bytes);
                    continue;
                }
                WaitOutcome::Error(e) => return Err(e),
            }
        }
    }

    /// 发起 RPC 调用并解析为对象结果。
    pub fn call(&mut self, request: &TlObject) -> Result<TlObject, RpcError> {
        let bytes = self.call_raw(request)?;
        match deserialize_object(&bytes) {
            Ok(o) => Ok(o),
            Err(e) => Err(RpcError::new(-1, format!("解析响应失败：{e}"))),
        }
    }

    /// 按指定 TL 类型解析响应（用于 Vector<User> 等根类型不是 Object 的接口）。
    pub fn call_typed(&mut self, request: &TlObject, typ: &str) -> Result<super::schema::TlValue, RpcError> {
        let bytes = self.call_raw(request)?;
        super::schema::deserialize_typed(typ, &bytes)
            .map_err(|e| RpcError::new(-1, format!("解析响应失败：{e}")))
    }

    /// 带显式超时的 typed 调用。
    pub fn call_typed_timeout(&mut self, request: &TlObject, typ: &str, timeout: Duration) -> Result<super::schema::TlValue, RpcError> {
        let bytes = self.call_raw_timeout(request, timeout)?;
        super::schema::deserialize_typed(typ, &bytes)
            .map_err(|e| RpcError::new(-1, format!("解析响应失败：{e}")))
    }

    /// 调整后续普通 RPC 的等待上限。
    pub fn set_rpc_timeout(&mut self, timeout: Duration) {
        self.rpc_timeout = timeout;
    }

    /// 非阻塞地收一条服务端推送，处理服务消息并收集更新。返回是否有数据。
    pub fn poll_once(&mut self, timeout: Duration) -> Result<bool, RpcError> {
        let packet = match self.transport.recv_payload_timeout(Some(timeout)) {
            Ok(Some(p)) => p,
            Ok(None) => return Ok(false),
            Err(e) => return Err(RpcError::new(-1, format!("轮询失败：{e}"))),
        };
        let msg = self
            .session
            .decrypt_server_message(&packet)
            .map_err(|e| RpcError::new(-1, format!("解密失败：{e}")))?;
        if msg.msg_id % 4 == 1 {
            self.send_ack(msg.msg_id);
        }
        // 主动轮询时没有等待的请求，rpc_result 也作为更新暂存
        let _ = self.handle_incoming(&msg.body, i64::MIN);
        Ok(true)
    }

    fn wait_response(&mut self, want_msg_id: i64, timeout: Duration) -> WaitOutcome {
        let deadline = Instant::now() + timeout;
        loop {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return WaitOutcome::Error(RpcError::new(-1, "等待响应超时"));
            }
            // 分片等待而不是无限阻塞：链路丢包或移动网络切换时能及时返回并触发重连。
            let slice = remaining.min(Duration::from_millis(250));
            let packet = match self.transport.recv_payload_timeout(Some(slice)) {
                Ok(Some(p)) => p,
                Ok(None) => continue,
                Err(e) => {
                    return WaitOutcome::Error(RpcError::new(-1, format!("读取失败：{e}")))
                }
            };
            let msg = match self.session.decrypt_server_message(&packet) {
                Ok(m) => m,
                Err(e) => {
                    return WaitOutcome::Error(RpcError::new(-1, format!("解密失败：{e}")))
                }
            };
            if msg.msg_id % 4 == 1 {
                // 服务端响应/更新消息需要确认
                self.send_ack(msg.msg_id);
            }
            match self.handle_incoming(&msg.body, want_msg_id) {
                Incoming::Pending => continue,
                Incoming::Result(bytes) => return WaitOutcome::Result(bytes),
                Incoming::Error(e) => return WaitOutcome::Error(e),
                Incoming::BadSalt(salt) => return WaitOutcome::BadSalt(salt),
                Incoming::Retry => return WaitOutcome::Retry,
            }
        }
    }

    fn handle_incoming(&mut self, body: &[u8], want_msg_id: i64) -> Incoming {
        let mut r = TlReader::new(body);
        let ctor = match r.read_u32() {
            Ok(v) => v,
            Err(e) => return Incoming::Error(RpcError::new(-1, e)),
        };
        match ctor {
            CTOR_RPC_RESULT => {
                let req_msg_id = match r.read_i64() {
                    Ok(v) => v,
                    Err(e) => return Incoming::Error(RpcError::new(-1, e)),
                };
                let rest = r.remaining().to_vec();
                if req_msg_id != want_msg_id {
                    self.pending_updates.push_back(body.to_vec());
                    return Incoming::Pending;
                }
                return decode_rpc_result(&rest);
            }
            CTOR_GZIP_PACKED => {
                let packed = match r.read_bytes() {
                    Ok(b) => b,
                    Err(e) => return Incoming::Error(RpcError::new(-1, e)),
                };
                match gunzip(&packed) {
                    Ok(inner) => self.handle_incoming(&inner, want_msg_id),
                    Err(e) => Incoming::Error(RpcError::new(-1, format!("GZIP 数据解压失败：{e}"))),
                }
            }
            CTOR_MSG_CONTAINER => {
                let count = r.read_i32().unwrap_or(0);
                let mut terminal: Option<Incoming> = None;
                for _ in 0..count.clamp(0, 10000) {
                    let _inner_msg_id = r.read_i64().unwrap_or(0);
                    let _seq = r.read_i32().unwrap_or(0);
                    let len = r.read_i32().unwrap_or(0);
                    if len <= 0 {
                        break;
                    }
                    let inner = match r.read_exact(len as usize) {
                        Ok(b) => b.to_vec(),
                        Err(_) => break,
                    };
                    match self.handle_incoming(&inner, want_msg_id) {
                        Incoming::Pending => continue,
                        other => {
                            // 同一个 msg_container 里可能先放 rpc_result 再跟 update/updates；
                            // 不能拿到响应就立刻返回，否则会丢掉后面的推送更新。
                            if terminal.is_none() {
                                terminal = Some(other);
                            }
                        }
                    }
                }
                terminal.unwrap_or(Incoming::Pending)
            }
            CTOR_NEW_SESSION_CREATED => {
                let _first = r.read_i64();
                let _unique = r.read_i64();
                if let Ok(salt) = r.read_i64() {
                    self.session.salt = salt;
                }
                Incoming::Pending
            }
            CTOR_BAD_SERVER_SALT => {
                let _bad_msg_id = r.read_i64();
                let _bad_seq = r.read_i32();
                let _code = r.read_i32();
                let new_salt = r.read_i64().unwrap_or(self.session.salt);
                Incoming::BadSalt(new_salt)
            }
            CTOR_BAD_MSG_NOTIFICATION => {
                let _bad_msg_id = r.read_i64();
                let _bad_seq = r.read_i32();
                let code = r.read_i32().unwrap_or(0);
                match code {
                    16 | 17 => Incoming::Retry, // msg_id 偏低/偏高，重新生成
                    18 | 19 => {
                        let _ = r.read_i32();
                        Incoming::Retry
                    }
                    32 | 33 | 34 => Incoming::Error(RpcError::new(400, "SESSION_REVOKED")),
                    48 => Incoming::Error(RpcError::new(400, "AUTH_KEY_REVOKED")),
                    _ => Incoming::Error(RpcError::new(400, format!("BAD_MSG {code}"))),
                }
            }
            CTOR_MSGS_ACK | 0x347773c5 /* pong */ | 0xae500895 /* future_salts */ => {
                Incoming::Pending
            }
            CTOR_UPDATES_TOO_LONG | CTOR_UPDATE_SHORT | CTOR_UPDATES | CTOR_UPDATES_COMBINED => {
                self.pending_updates.push_back(body.to_vec());
                Incoming::Pending
            }
            _ => {
                // 其他更新 / 推送（如 updateShortMessage 等）统一收集
                self.pending_updates.push_back(body.to_vec());
                if self.pending_updates.len() > 2000 {
                    self.pending_updates.pop_front();
                }
                Incoming::Pending
            }
        }
    }

    pub fn take_pending_updates(&mut self) -> Vec<Vec<u8>> {
        self.pending_updates.drain(..).collect()
    }
}

enum Incoming {
    Pending,
    Result(Vec<u8>),
    Error(RpcError),
    BadSalt(i64),
    Retry,
}

enum WaitOutcome {
    Result(Vec<u8>),
    Error(RpcError),
    BadSalt(i64),
    Retry,
}

/// 解压 Telegram 的 gzip_packed 响应体，校验 GZIP 头与 ISIZE。
fn gunzip(input: &[u8]) -> Result<Vec<u8>, String> {
    if input.len() < 18 || input[0] != 0x1f || input[1] != 0x8b || input[2] != 8 {
        return Err("不是有效的 GZIP 数据".into());
    }
    let flags = input[3];
    let mut pos = 10usize;
    if flags & 0x04 != 0 {
        if pos + 2 > input.len() {
            return Err("GZIP 扩展头被截断".into());
        }
        let xlen = u16::from_le_bytes([input[pos], input[pos + 1]]) as usize;
        pos += 2 + xlen;
    }
    if flags & 0x08 != 0 {
        while pos < input.len() && input[pos] != 0 {
            pos += 1;
        }
        pos += 1;
    }
    if flags & 0x10 != 0 {
        while pos < input.len() && input[pos] != 0 {
            pos += 1;
        }
        pos += 1;
    }
    if flags & 0x02 != 0 {
        pos += 2;
    }
    if pos + 8 > input.len() {
        return Err("GZIP 数据被截断".into());
    }
    let deflate = &input[pos..input.len() - 8];
    let out = miniz_oxide::inflate::decompress_to_vec(deflate)
        .map_err(|e| format!("DEFLATE 解压失败：{e:?}"))?;
    let expected = u32::from_le_bytes(input[input.len() - 4..].try_into().unwrap()) as usize;
    if out.len() != expected {
        return Err(format!("GZIP 长度校验失败：{} != {}", out.len(), expected));
    }
    Ok(out)
}

fn decode_rpc_result(result: &[u8]) -> Incoming {
    decode_rpc_result_depth(result, 0)
}

fn decode_rpc_result_depth(result: &[u8], depth: u8) -> Incoming {
    let mut r = TlReader::new(result);
    let ctor = match r.read_u32() {
        Ok(v) => v,
        Err(e) => return Incoming::Error(RpcError::new(-1, e)),
    };
    match ctor {
        CTOR_RPC_ERROR => {
            let code = r.read_i32().unwrap_or(400);
            let text = r
                .read_bytes()
                .map(|b| String::from_utf8_lossy(&b).into_owned())
                .unwrap_or_else(|_| "RPC_ERROR".into());
            Incoming::Error(RpcError::new(code, text))
        }
        CTOR_GZIP_PACKED => {
            if depth >= 3 {
                return Incoming::Error(RpcError::new(-1, "GZIP 嵌套层数过多"));
            }
            let packed = match r.read_bytes() {
                Ok(b) => b,
                Err(e) => return Incoming::Error(RpcError::new(-1, format!("读取 GZIP 响应失败：{e}"))),
            };
            match gunzip(&packed) {
                Ok(inner) => decode_rpc_result_depth(&inner, depth + 1),
                Err(e) => Incoming::Error(RpcError::new(-1, format!("GZIP 响应解压失败：{e}"))),
            }
        }
        _ => Incoming::Result(result.to_vec()),
    }
}

fn recv_plain_body(transport: &mut ObfuscatedIntermediate) -> Result<Vec<u8>, String> {
    for _ in 0..4 {
        let payload = transport
            .recv_payload()
            .map_err(|e| format!("读取握手响应失败：{e}"))?;
        if payload.is_empty() {
            continue;
        }
        match unpack_plain_message(&payload) {
            Ok(body) => return Ok(body),
            Err(e) => {
                // 握手阶段服务端可能先发回错误 / 容器，忽略后继续等
                if payload.len() < 20 {
                    return Err(e);
                }
                // 尝试把 payload 当作未加密消息，检查 auth_key_id
                if payload[..8] != [0u8; 8] {
                    return Err(e);
                }
                return Err(e);
            }
        }
    }
    Err("握手阶段没有收到有效响应".into())
}

// 便捷构造：InputPeer / InputUser 等
pub fn input_peer_user(user_id: i64, access_hash: i64) -> TlObject {
    obj(
        "inputPeerUser",
        vec![("user_id", long(user_id)), ("access_hash", long(access_hash))],
    )
}

pub fn input_peer_chat(chat_id: i64) -> TlObject {
    obj("inputPeerChat", vec![("chat_id", long(chat_id))])
}

pub fn input_peer_channel(channel_id: i64, access_hash: i64) -> TlObject {
    obj(
        "inputPeerChannel",
        vec![
            ("channel_id", long(channel_id)),
            ("access_hash", long(access_hash)),
        ],
    )
}

pub fn input_peer_self() -> TlObject {
    obj("inputPeerSelf", vec![])
}

pub fn input_peer_empty() -> TlObject {
    obj("inputPeerEmpty", vec![])
}

pub fn input_user(user_id: i64, access_hash: i64) -> TlObject {
    obj(
        "inputUser",
        vec![("user_id", long(user_id)), ("access_hash", long(access_hash))],
    )
}

pub fn input_user_self() -> TlObject {
    obj("inputUserSelf", vec![])
}

pub fn input_channel(channel_id: i64, access_hash: i64) -> TlObject {
    obj(
        "inputChannel",
        vec![
            ("channel_id", long(channel_id)),
            ("access_hash", long(access_hash)),
        ],
    )
}

pub fn input_channel_from_chat(chat_id: i64, access_hash: i64) -> TlObject {
    let channel_id = chat_id
        .checked_neg()
        .and_then(|v| v.checked_sub(1_000_000_000_000))
        .unwrap_or(chat_id);
    obj(
        "inputChannel",
        vec![
            ("channel_id", long(channel_id)),
            ("access_hash", long(access_hash)),
        ],
    )
}


#[cfg(test)]
mod gzip_tests {
    use super::*;

    fn sample_gzip() -> Vec<u8> {
        let hex = "1f8b0800000000000203cb48cdc9c957c84b4ccf4c2f4acc05003c927a7f0e000000";
        (0..hex.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap())
            .collect()
    }

    #[test]
    fn gunzip_standard_vector() {
        assert_eq!(gunzip(&sample_gzip()).unwrap(), b"hello nagigram");
    }

    #[test]
    fn decode_rpc_result_unwraps_gzip_packed() {
        let packed = sample_gzip();
        let mut w = TlWriter::new();
        w.write_u32(CTOR_GZIP_PACKED);
        w.write_bytes(&packed);
        match decode_rpc_result(&w.into_bytes()) {
            Incoming::Result(bytes) => assert_eq!(bytes, b"hello nagigram"),
            _ => panic!("gzip_packed 应解包为 Result"),
        }
    }
}

#[cfg(test)]
mod live_rpc_tests {
    use super::*;
    use crate::mtproto::schema::TlValue;

    #[test]
    #[ignore = "需要访问 Telegram 服务器的真实网络 RPC"]
    fn live_help_nearest_dc() {
        let identity = ClientIdentity {
            device_model: "Nagigram Test".into(),
            system_version: "Windows".into(),
            app_version: "test".into(),
            system_lang_code: "zh-hans".into(),
            lang_pack: "android".into(),
            lang_code: "zh".into(),
        };
        let (mut client, _saved) = MtClient::connect(2, 94575, identity, None, Duration::from_secs(15)).unwrap();
        let req = obj("help.getNearestDc", vec![]);
        let res = client.call(&req).unwrap();
        println!("LIVE_RPC_OK ctor={:#x} fields={}", res.ctor, res.fields.len());
        let req = obj("auth.sendCode", vec![
            ("phone_number", crate::mtproto::schema::string("+100000000000000")),
            ("api_id", crate::mtproto::schema::int(94575)),
            ("api_hash", crate::mtproto::schema::string("a3406de8d171bb422bb6ddf3bbd800e2")),
            ("settings", crate::mtproto::schema::object(obj("codeSettings", vec![]))),
        ]);
        match client.call(&req) {
            Ok(o) => println!("SEND_CODE_OK ctor={:#x}", o.ctor),
            Err(e) => println!("SEND_CODE_ERR code={} msg={}", e.code, e.message),
        }
    }
}
