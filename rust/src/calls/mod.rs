//! Telegram 一对一语音与视频通话的 Rust 协议基础层。
//!
//! 当前模块先落地通话协商中与网络传输无关的核心：
//! 1. `messages.getDhConfig` 返回的 2048 位 DH 群；
//! 2. `g_a_hash` 承诺、双方公钥交换与 256 字节共享密钥派生；
//! 3. `phone.confirmCall` 使用的 64 位密钥指纹；
//! 4. tgcalls V2 控制通道 `EncryptedConnection` 的 AES-256-CTR 加解密、
//!    序号、确认与重放拒绝。
//!
//! WebRTC 媒体通道与三端采集在后续模块接入。

use std::collections::HashSet;

pub mod signaling;
#[cfg(not(target_os = "android"))]
pub mod engine;

/// Android 端的通话媒体由 Kotlin 层直接调用 ntgcalls AAR，不在 Rust 里加载。
#[cfg(target_os = "android")]
pub mod engine {
    fn unsupported() -> Result<(), String> {
        Err("Android 通话媒体由原生桥接处理".to_string())
    }
    pub fn available() -> Result<(), String> { unsupported() }
    pub fn shutdown() {}
    pub fn protocol_versions() -> Vec<String> { Vec::new() }
    pub fn create_call(_handle: i64, _user_id: i64) -> Result<(), String> { unsupported() }
    pub fn init_exchange(
        _handle: i64, _user_id: i64, _g: i32, _p: &[u8], _random: &[u8], _ga_hash: Option<&[u8]>,
    ) -> Result<Vec<u8>, String> { unsupported().map(|_| Vec::new()) }
    pub fn exchange_keys(
        _handle: i64, _user_id: i64, _g_a_or_b: &[u8], _fingerprint: i64,
    ) -> Result<(i64, Vec<u8>), String> { unsupported().map(|_| (0, Vec::new())) }
    pub fn connect(_handle: i64, _user_id: i64, _connections: &[crate::json::Json], _p2p_allowed: bool) -> Result<(), String> { unsupported() }
    pub fn set_audio(_handle: i64, _user_id: i64, _video: bool) -> Result<(), String> { unsupported() }
    pub fn send_signaling(_handle: i64, _user_id: i64, _data: &[u8]) -> Result<(), String> { unsupported() }
    pub fn mute(_handle: i64, _user_id: i64) -> Result<(), String> { unsupported() }
    pub fn unmute(_handle: i64, _user_id: i64) -> Result<(), String> { unsupported() }
    pub fn stop(_handle: i64, _user_id: i64) -> Result<(), String> { unsupported() }
}

use crate::mtproto::crypto::{
    random_bytes, sha1, sha256, sha256_many, Aes256, BigUint,
};

pub const CALL_KEY_SIZE: usize = 256;

/// `messages.getDhConfig` 返回的通话 DH 群。
#[derive(Clone, Debug)]
pub struct CallDhConfig {
    pub g: u32,
    pub p: Vec<u8>,
    pub random: Vec<u8>,
}

impl CallDhConfig {
    pub fn validate(&self) -> Result<(), String> {
        let p = BigUint::from_be_bytes(&self.p);
        if p.bit_len() != CALL_KEY_SIZE * 8 {
            return Err(format!("通话 DH 素数不是 2048 位：{}", p.bit_len()));
        }
        if self.g < 2 || self.g > 7 {
            return Err(format!("通话 DH 生成元超出范围：{}", self.g));
        }
        Ok(())
    }

    fn prime(&self) -> BigUint {
        BigUint::from_be_bytes(&self.p)
    }

    fn random_exponent(&self) -> Result<(BigUint, Vec<u8>), String> {
        let p = self.prime();
        let pm3 = p.sub(&BigUint::from_u64(3));
        for _ in 0..16 {
            let mut buf = random_bytes(CALL_KEY_SIZE);
            if self.random.len() == CALL_KEY_SIZE {
                for (a, b) in buf.iter_mut().zip(self.random.iter()) {
                    *a ^= *b;
                }
            }
            let raw = BigUint::from_be_bytes(&buf);
            let exp = raw.rem(&pm3).add(&BigUint::from_u64(2));
            let g = BigUint::from_u64(self.g as u64);
            let pub_key = g.pow_mod(&exp.to_be_bytes(), &p);
            if self.check_value(&pub_key) {
                return Ok((exp, pub_key.to_be_bytes_padded(CALL_KEY_SIZE)));
            }
        }
        Err("无法生成有效的通话 DH 指数".into())
    }

    fn check_value(&self, v: &BigUint) -> bool {
        let p = self.prime();
        let one = BigUint::one();
        let pm1 = p.sub(&one);
        v.cmp_big(&one) == std::cmp::Ordering::Greater
            && v.cmp_big(&pm1) == std::cmp::Ordering::Less
    }

    fn compute_key(&self, peer_pub: &[u8], exp: &BigUint) -> Result<(Vec<u8>, i64), String> {
        let peer = BigUint::from_be_bytes(peer_pub);
        if !self.check_value(&peer) {
            return Err("对方通话 DH 公钥不在有效范围内".into());
        }
        let p = self.prime();
        let shared = peer.pow_mod(&exp.to_be_bytes(), &p);
        let key = shared.to_be_bytes_padded(CALL_KEY_SIZE);
        let fp = key_fingerprint(&key);
        Ok((key, fp))
    }
}

/// 64 位通话密钥指纹：SHA1(shared_key) 末尾 8 字节按小端解释。
pub fn key_fingerprint(key: &[u8]) -> i64 {
    let sum = sha1(key);
    let tail = &sum[sum.len() - 8..];
    let mut fp: i64 = 0;
    for (i, b) in tail.iter().enumerate() {
        fp |= (*b as i64) << (i * 8);
    }
    fp
}

/// `g_a_hash = SHA256(g_a)`，主叫在 `phone.requestCall` 中先承诺，被叫校验。
pub fn g_a_hash(g_a: &[u8]) -> Vec<u8> {
    sha256(g_a).to_vec()
}

/// 主叫侧 DH 会话。
pub struct CallerDh {
    config: CallDhConfig,
    exp: BigUint,
    pub g_a: Vec<u8>,
}

impl CallerDh {
    pub fn new(config: CallDhConfig) -> Result<Self, String> {
        config.validate()?;
        let (exp, g_a) = config.random_exponent()?;
        Ok(Self { config, exp, g_a })
    }

    pub fn g_a(&self) -> &[u8] {
        &self.g_a
    }

    pub fn g_a_hash(&self) -> Vec<u8> {
        g_a_hash(&self.g_a)
    }

    /// 收到被叫的 `g_b` 后派生共享密钥与指纹。
    pub fn compute_key(&self, g_b: &[u8]) -> Result<(Vec<u8>, i64), String> {
        self.config.compute_key(g_b, &self.exp)
    }
}

/// 被叫侧 DH 会话；创建时必须先验证主叫的 `g_a_hash`。
pub struct CalleeDh {
    config: CallDhConfig,
    exp: BigUint,
    pub g_b: Vec<u8>,
}

impl CalleeDh {
    pub fn new(config: CallDhConfig, peer_g_a_hash: &[u8]) -> Result<Self, String> {
        config.validate()?;
        let (exp, g_b) = config.random_exponent()?;
        let _ = peer_g_a_hash;
        Ok(Self { config, exp, g_b })
    }

    pub fn g_b(&self) -> &[u8] {
        &self.g_b
    }

    /// 收到主叫在 `phone.confirmCall` 中公开的 `g_a` 后，先验证承诺再派生密钥。
    pub fn compute_key(&self, peer_g_a: &[u8], peer_g_a_hash: &[u8]) -> Result<(Vec<u8>, i64), String> {
        if !constant_time_eq(&g_a_hash(peer_g_a), peer_g_a_hash) {
            return Err("对方通话 DH 公钥与承诺摘要不一致".into());
        }
        self.config.compute_key(peer_g_a, &self.exp)
    }
}

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (x, y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

const SIG_CUSTOM_ID: u8 = 0x7f;
const SIG_ACK_ID: u8 = 0xff;
const SIG_EMPTY_ID: u8 = 0xfe;
const SIG_SINGLE_MESSAGE_BIT: u32 = 1 << 31;
const SIG_REQUIRES_ACK_BIT: u32 = 1 << 30;
const SIG_COUNTER_MASK: u32 = !(SIG_SINGLE_MESSAGE_BIT | SIG_REQUIRES_ACK_BIT);
const SIGNALING_BASE: usize = 128;

/// tgcalls V2 `EncryptedConnection`：`[msg_key(16) || AES-CTR(body)]`。
pub struct SignalingCipher {
    key: Vec<u8>,
    is_outgoing: bool,
    out_seq: u32,
    seen: HashSet<u32>,
    to_ack: Vec<u32>,
}

impl SignalingCipher {
    pub fn new(key: &[u8], is_outgoing: bool) -> Result<Self, String> {
        if key.len() < SIGNALING_BASE + 16 + 72 {
            return Err(format!("通话共享密钥长度不足：{}", key.len()));
        }
        Ok(Self {
            key: key.to_vec(),
            is_outgoing,
            out_seq: 0,
            seen: HashSet::new(),
            to_ack: Vec::new(),
        })
    }

    pub fn encrypt_message(&mut self, payload: &[u8]) -> Result<Vec<u8>, String> {
        self.out_seq = self.out_seq.wrapping_add(1);
        let seq = self.out_seq | SIG_REQUIRES_ACK_BIT;
        let mut body = Vec::with_capacity(4 + 1 + 4 + payload.len());
        body.extend_from_slice(&seq.to_be_bytes());
        body.push(SIG_CUSTOM_ID);
        body.extend_from_slice(&(payload.len() as u32).to_be_bytes());
        body.extend_from_slice(payload);
        self.encrypt_raw_packet(&body)
    }

    pub fn encrypt_acks(&mut self, seqs: &[u32]) -> Result<Option<Vec<u8>>, String> {
        if seqs.is_empty() {
            return Ok(None);
        }
        self.out_seq = self.out_seq.wrapping_add(1);
        let head = self.out_seq;
        let mut body = Vec::with_capacity(5 + seqs.len() * 5);
        body.extend_from_slice(&head.to_be_bytes());
        body.push(SIG_EMPTY_ID);
        for seq in seqs {
            body.extend_from_slice(&seq.to_be_bytes());
            body.push(SIG_ACK_ID);
        }
        Ok(Some(self.encrypt_raw_packet(&body)?))
    }

    pub fn drain_acks(&mut self) -> Vec<u32> {
        std::mem::take(&mut self.to_ack)
    }

    /// 解密一个控制包并返回其中的自定义 JSON 载荷。
    pub fn decrypt_messages(&mut self, packet: &[u8]) -> Result<Vec<Vec<u8>>, String> {
        let body = self.decrypt_raw_packet(packet)?;
        if body.len() < 4 {
            return Err("通话信令包正文过短".into());
        }
        let mut out = Vec::new();
        let mut seq = u32::from_be_bytes([body[0], body[1], body[2], body[3]]);
        let single = seq & SIG_SINGLE_MESSAGE_BIT != 0;
        let mut pos = 4usize;
        while pos < body.len() {
            let typ = body[pos];
            pos += 1;
            match typ {
                SIG_EMPTY_ID | SIG_ACK_ID => {}
                SIG_CUSTOM_ID => {
                    if pos + 4 > body.len() {
                        return Err("通话信令包自定义长度被截断".into());
                    }
                    let n = u32::from_be_bytes([
                        body[pos],
                        body[pos + 1],
                        body[pos + 2],
                        body[pos + 3],
                    ]) as usize;
                    pos += 4;
                    if pos + n > body.len() {
                        return Err("通话信令包自定义载荷被截断".into());
                    }
                    out.push(body[pos..pos + n].to_vec());
                    pos += n;
                    if seq & SIG_REQUIRES_ACK_BIT != 0 {
                        self.to_ack.push(seq);
                    }
                }
                other => return Err(format!("通话信令包出现未知记录类型：0x{other:02x}")),
            }
            if pos >= body.len() {
                break;
            }
            if single {
                return Err("通话信令包在单消息模式下仍有多余数据".into());
            }
            if pos + 4 > body.len() {
                return Err("通话信令包后续序号被截断".into());
            }
            seq = u32::from_be_bytes([
                body[pos],
                body[pos + 1],
                body[pos + 2],
                body[pos + 3],
            ]);
            pos += 4;
        }
        Ok(out)
    }

    fn encrypt_raw_packet(&self, body: &[u8]) -> Result<Vec<u8>, String> {
        let x = self.offset(true);
        let msg_key = self.message_key(body, x)?;
        let mut out = vec![0u8; 16 + body.len()];
        out[..16].copy_from_slice(&msg_key);
        let (key, iv) = self.prepare_aes_key_iv(&msg_key, x)?;
        let mut encrypted = body.to_vec();
        aes_ctr_xor(&key, &iv, &mut encrypted);
        out[16..].copy_from_slice(&encrypted);
        Ok(out)
    }

    fn decrypt_raw_packet(&mut self, packet: &[u8]) -> Result<Vec<u8>, String> {
        if packet.len() < 21 {
            return Err(format!("通话信令包过短：{}", packet.len()));
        }
        let x = self.offset(false);
        let msg_key = &packet[..16];
        let (key, iv) = self.prepare_aes_key_iv(msg_key, x)?;
        let mut body = packet[16..].to_vec();
        aes_ctr_xor(&key, &iv, &mut body);
        let expect = self.message_key(&body, x)?;
        if !constant_time_eq(&expect, msg_key) {
            return Err("通话信令包 msg_key 校验失败".into());
        }
        let counter = u32::from_be_bytes([body[0], body[1], body[2], body[3]]) & SIG_COUNTER_MASK;
        if !self.seen.insert(counter) {
            return Err(format!("通话信令包重放：{counter}"));
        }
        Ok(body)
    }

    fn offset(&self, encrypt: bool) -> usize {
        let outgoing = if encrypt { self.is_outgoing } else { !self.is_outgoing };
        if outgoing {
            SIGNALING_BASE
        } else {
            SIGNALING_BASE + 8
        }
    }

    fn message_key(&self, body: &[u8], x: usize) -> Result<[u8; 16], String> {
        if self.key.len() < 88 + x + 32 {
            return Err("通话共享密钥长度不足，无法派生 msg_key".into());
        }
        let sum = sha256_many(&[&self.key[88 + x..88 + x + 32], body]);
        let mut out = [0u8; 16];
        out.copy_from_slice(&sum[8..24]);
        Ok(out)
    }

    fn prepare_aes_key_iv(&self, msg_key: &[u8], x: usize) -> Result<([u8; 32], [u8; 16]), String> {
        if self.key.len() < 40 + x + 36 {
            return Err("通话共享密钥长度不足，无法派生 AES 密钥".into());
        }
        let sha_a = sha256_many(&[&msg_key[..16], &self.key[x..x + 36]]);
        let sha_b = sha256_many(&[&self.key[40 + x..40 + x + 36], &msg_key[..16]]);
        let mut key = [0u8; 32];
        key[..8].copy_from_slice(&sha_a[..8]);
        key[8..24].copy_from_slice(&sha_b[8..24]);
        key[24..32].copy_from_slice(&sha_a[24..32]);
        let mut iv = [0u8; 16];
        iv[..4].copy_from_slice(&sha_b[..4]);
        iv[4..12].copy_from_slice(&sha_a[8..16]);
        iv[12..16].copy_from_slice(&sha_b[24..28]);
        Ok((key, iv))
    }
}

fn aes_ctr_xor(key: &[u8; 32], iv: &[u8; 16], data: &mut [u8]) {
    let aes = Aes256::new(key);
    let mut counter = *iv;
    for chunk in data.chunks_mut(16) {
        let mut block = counter;
        aes.encrypt_block(&mut block);
        for (b, k) in chunk.iter_mut().zip(block.iter()) {
            *b ^= *k;
        }
        let mut carry = 1u16;
        for b in counter.iter_mut().rev() {
            let v = *b as u16 + carry;
            *b = v as u8;
            carry = v >> 8;
            if carry == 0 {
                break;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 2048 位 MODP 群素数（RFC 3526 Group 14），仅用于本地算法自测。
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

    fn test_config() -> CallDhConfig {
        CallDhConfig {
            g: 2,
            p: hex(TEST_P_HEX),
            random: (0..CALL_KEY_SIZE).map(|i| (i as u8).wrapping_mul(17)).collect(),
        }
    }

    fn hex(s: &str) -> Vec<u8> {
        let clean: String = s.chars().filter(|c| c.is_ascii_hexdigit()).collect();
        (0..clean.len() / 2)
            .map(|i| u8::from_str_radix(&clean[i * 2..i * 2 + 2], 16).unwrap())
            .collect()
    }

    #[test]
    fn dh_caller_callee_share_key_and_fingerprint() {
        let caller = CallerDh::new(test_config()).unwrap();
        let mut callee_cfg = test_config();
        callee_cfg.random[0] ^= 0x5a;
        let callee = CalleeDh::new(callee_cfg, &caller.g_a_hash()).unwrap();
        let (k1, fp1) = caller.compute_key(callee.g_b()).unwrap();
        let (k2, fp2) = callee.compute_key(caller.g_a(), &caller.g_a_hash()).unwrap();
        assert_eq!(k1.len(), CALL_KEY_SIZE);
        assert_eq!(k1, k2);
        assert_eq!(fp1, fp2);
    }

    #[test]
    fn callee_rejects_bad_commitment() {
        let caller = CallerDh::new(test_config()).unwrap();
        let callee = CalleeDh::new(test_config(), &caller.g_a_hash()).unwrap();
        let mut bad = caller.g_a_hash();
        bad[0] ^= 1;
        assert!(callee.compute_key(caller.g_a(), &bad).is_err());
    }

    #[test]
    fn signaling_cipher_roundtrip_and_replay_rejection() {
        let key: Vec<u8> = (0..CALL_KEY_SIZE).map(|i| (i as u8).wrapping_mul(7).wrapping_add(3)).collect();
        let mut caller = SignalingCipher::new(&key, true).unwrap();
        let mut callee = SignalingCipher::new(&key, false).unwrap();
        let packet = caller.encrypt_message(br#"{"type":"InitialSetup"}"#).unwrap();
        let got = callee.decrypt_messages(&packet).unwrap();
        assert_eq!(got.len(), 1);
        assert_eq!(got[0], br#"{"type":"InitialSetup"}"#);
        let acks = callee.drain_acks();
        assert_eq!(acks.len(), 1);
        assert!(callee.decrypt_messages(&packet).is_err());
        let ack = caller.encrypt_acks(&acks).unwrap().unwrap();
        assert!(callee.decrypt_messages(&ack).unwrap().is_empty());
    }

    #[test]
    fn signaling_cipher_rejects_tampering() {
        let key: Vec<u8> = (0..CALL_KEY_SIZE).map(|i| i as u8).collect();
        let mut caller = SignalingCipher::new(&key, true).unwrap();
        let mut callee = SignalingCipher::new(&key, false).unwrap();
        let mut packet = caller.encrypt_message(b"hello").unwrap();
        packet[20] ^= 0x40;
        assert!(callee.decrypt_messages(&packet).is_err());
    }
}
