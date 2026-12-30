//! MTProto 2.0 私密聊天（Secret Chat）协议与加密原语。
//!
//! 仅依赖本项目的密码学与 TL 读写实现：DH 交换、AES-256-IGE 消息加解密、
//! 内部 TL（DecryptedMessageLayer）序列化与解析。

use crate::mtproto::crypto::{
    aes_ige_decrypt, aes_ige_encrypt, random_bytes, sha1, sha256_many, BigUint,
};
use crate::mtproto::tl::{TlReader, TlWriter};

pub const DEFAULT_LAYER: i32 = 101;

const MIN_PADDING: usize = 12;
const MAX_PADDING: usize = 1024;

const ID_DECRYPTED_MESSAGE: u32 = 0x91cc4674;
const ID_DECRYPTED_MESSAGE_OLD: u32 = 0x36b091de;
const ID_DECRYPTED_MESSAGE_SERVICE: u32 = 0x73164160;
const ID_DECRYPTED_MESSAGE_SERVICE8: u32 = 0xaa48327d;
const ID_DECRYPTED_MESSAGE_LAYER: u32 = 0x1be31789;

const ID_ACTION_NOTIFY_LAYER: u32 = 0xf3048883;
const ID_ACTION_NOOP: u32 = 0xa82fdd63;
const ID_ACTION_SET_TTL: u32 = 0xa1733aec;
const ID_ACTION_RESEND: u32 = 0x511110b0;

/// 一次 DH 密钥交换的本地状态（私钥与协商出的公开值）。
#[derive(Clone)]
pub struct DhContext {
    pub private: [u8; 256],
    pub p: Vec<u8>,
    pub g: u32,
    pub public_value: Vec<u8>,
}

impl DhContext {
    pub fn generate(g: u32, p: &[u8]) -> Result<Self, String> {
        let p_big = BigUint::from_be_bytes(p);
        let mut private = [0u8; 256];
        for _ in 0..16 {
            private.copy_from_slice(&random_bytes(256));
            let g_big = BigUint::from_u64(g as u64);
            let public = g_big.pow_mod(&private, &p_big);
            let pub_bytes = public.to_be_bytes_padded(p.len());
            if validate_dh_value(&pub_bytes, p).is_ok() {
                return Ok(Self {
                    private,
                    p: p.to_vec(),
                    g,
                    public_value: pub_bytes,
                });
            }
        }
        Err("无法生成有效的 DH 密钥对".into())
    }

    pub fn shared_with(&self, remote: &[u8]) -> Result<[u8; 256], String> {
        validate_dh_value(remote, &self.p)?;
        let p_big = BigUint::from_be_bytes(&self.p);
        let remote_big = BigUint::from_be_bytes(remote);
        let shared = remote_big.pow_mod(&self.private, &p_big);
        let bytes = shared.to_be_bytes_padded(256);
        let mut out = [0u8; 256];
        out.copy_from_slice(&bytes);
        Ok(out)
    }
}

fn dh_upper_bound(p_len: usize) -> BigUint {
    // 2^1984，按 p 的长度构造
    let mut bytes = vec![0u8; 249];
    bytes[0] = 1;
    let _ = p_len;
    BigUint::from_be_bytes(&bytes)
}

fn validate_dh_value(value: &[u8], p: &[u8]) -> Result<(), String> {
    let one = BigUint::one();
    let v = BigUint::from_be_bytes(value);
    if v.cmp_big(&one) != std::cmp::Ordering::Greater {
        return Err("DH 公钥值无效".into());
    }
    let p_big = BigUint::from_be_bytes(p);
    let bound = dh_upper_bound(p.len());
    if v.cmp_big(&bound) == std::cmp::Ordering::Less {
        return Err("DH 公钥值过小".into());
    }
    let p_minus_one = p_big.sub(&one);
    if v.cmp_big(&p_minus_one) != std::cmp::Ordering::Less {
        return Err("DH 公钥值过大".into());
    }
    let p_minus_bound = p_big.sub(&bound);
    if v.cmp_big(&p_minus_bound) == std::cmp::Ordering::Greater {
        return Err("DH 公钥值过大".into());
    }
    Ok(())
}

/// 64 位密钥指纹：SHA1(auth_key) 最后 8 字节按小端解释。
pub fn key_fingerprint(auth_key: &[u8; 256]) -> i64 {
    let hash = sha1(auth_key);
    let mut b = [0u8; 8];
    b.copy_from_slice(&hash[12..20]);
    i64::from_le_bytes(b)
}

fn padding_len(msg_len: usize) -> usize {
    let rem = (msg_len + MIN_PADDING) % 16;
    if rem == 0 {
        MIN_PADDING
    } else {
        MIN_PADDING + (16 - rem)
    }
}

fn derive_key_iv(auth_key: &[u8; 256], msg_key: &[u8; 16], x: usize) -> ([u8; 32], [u8; 32]) {
    let sha_a = sha256_many(&[msg_key, &auth_key[x..x + 36]]);
    let sha_b = sha256_many(&[&auth_key[40 + x..40 + x + 36], msg_key]);

    let mut aes_key = [0u8; 32];
    aes_key[..8].copy_from_slice(&sha_a[..8]);
    aes_key[8..24].copy_from_slice(&sha_b[8..24]);
    aes_key[24..].copy_from_slice(&sha_a[24..]);

    let mut aes_iv = [0u8; 32];
    aes_iv[..8].copy_from_slice(&sha_b[..8]);
    aes_iv[8..24].copy_from_slice(&sha_a[8..24]);
    aes_iv[24..].copy_from_slice(&sha_b[24..]);

    (aes_key, aes_iv)
}

pub fn encrypt_message(auth_key: &[u8; 256], plaintext: &[u8], admin: bool) -> Result<Vec<u8>, String> {
    let x = if admin { 0 } else { 8 };
    let current_len = 4 + plaintext.len();
    let pad_len = padding_len(current_len);

    let mut buf = Vec::with_capacity(current_len + pad_len);
    buf.extend_from_slice(&(plaintext.len() as u32).to_le_bytes());
    buf.extend_from_slice(plaintext);
    buf.extend_from_slice(&random_bytes(pad_len));

    let msg_key_large = sha256_many(&[&auth_key[88 + x..88 + x + 32], &buf]);
    let mut msg_key = [0u8; 16];
    msg_key.copy_from_slice(&msg_key_large[8..24]);

    let (aes_key, aes_iv) = derive_key_iv(auth_key, &msg_key, x);
    aes_ige_encrypt(&mut buf, &aes_key, &aes_iv);

    let fp = key_fingerprint(auth_key);
    let mut out = Vec::with_capacity(8 + 16 + buf.len());
    out.extend_from_slice(&fp.to_le_bytes());
    out.extend_from_slice(&msg_key);
    out.extend_from_slice(&buf);
    Ok(out)
}

pub fn decrypt_message(auth_key: &[u8; 256], data: &[u8], admin: bool) -> Result<Vec<u8>, String> {
    if data.len() < 24 {
        return Err("密文长度不足".into());
    }
    let x = if admin { 8 } else { 0 };
    let mut fp_bytes = [0u8; 8];
    fp_bytes.copy_from_slice(&data[0..8]);
    if i64::from_le_bytes(fp_bytes) != key_fingerprint(auth_key) {
        return Err("密钥指纹不匹配".into());
    }
    let mut msg_key = [0u8; 16];
    msg_key.copy_from_slice(&data[8..24]);
    let ciphertext = &data[24..];
    if ciphertext.is_empty() || ciphertext.len() % 16 != 0 {
        return Err("密文长度无效".into());
    }
    let (aes_key, aes_iv) = derive_key_iv(auth_key, &msg_key, x);
    let mut decrypted = ciphertext.to_vec();
    aes_ige_decrypt(&mut decrypted, &aes_key, &aes_iv);

    let expected_large = sha256_many(&[&auth_key[88 + x..88 + x + 32], &decrypted]);
    if msg_key != expected_large[8..24] {
        return Err("消息校验失败".into());
    }
    if decrypted.len() < 4 {
        return Err("解密结果过短".into());
    }
    let msg_len = u32::from_le_bytes([decrypted[0], decrypted[1], decrypted[2], decrypted[3]]) as usize;
    if msg_len % 4 != 0 || 4 + msg_len > decrypted.len() {
        return Err("消息长度无效".into());
    }
    let padding = decrypted.len() - 4 - msg_len;
    if !(MIN_PADDING..=MAX_PADDING).contains(&padding) {
        return Err("消息填充长度无效".into());
    }
    Ok(decrypted[4..4 + msg_len].to_vec())
}

fn make_random_bytes() -> Vec<u8> {
    let extra = (random_bytes(1)[0] % 3) as usize * 4;
    random_bytes(15 + extra)
}

/// 文本消息内部 TL（DecryptedMessageLayer 包装）。
pub fn serialize_layer_text(in_seq_no: i32, out_seq_no: i32, random_id: i64, ttl: i32, text: &str) -> Vec<u8> {
    let mut w = TlWriter::new();
    write_layer_head(&mut w, in_seq_no, out_seq_no);
    w.write_u32(ID_DECRYPTED_MESSAGE);
    w.write_u32(0);
    w.write_i64(random_id);
    w.write_i32(ttl);
    w.write_bytes(text.as_bytes());
    w.into_bytes()
}

/// 服务消息内部 TL（DecryptedMessageLayer 包装）。
pub fn serialize_layer_service(in_seq_no: i32, out_seq_no: i32, random_id: i64, action: SecretAction) -> Vec<u8> {
    let mut w = TlWriter::new();
    write_layer_head(&mut w, in_seq_no, out_seq_no);
    w.write_u32(ID_DECRYPTED_MESSAGE_SERVICE);
    w.write_i64(random_id);
    write_action(&mut w, &action);
    w.into_bytes()
}

/// 第 8 层服务消息（无 DecryptedMessageLayer 包装，用于建立会话后的 notifyLayer）。
pub fn serialize_layer8_service(random_id: i64, action: SecretAction) -> Vec<u8> {
    let mut w = TlWriter::new();
    w.write_u32(ID_DECRYPTED_MESSAGE_SERVICE8);
    w.write_i64(random_id);
    w.write_bytes(&random_bytes(15));
    write_action(&mut w, &action);
    w.into_bytes()
}

fn write_layer_head(w: &mut TlWriter, in_seq_no: i32, out_seq_no: i32) {
    w.write_u32(ID_DECRYPTED_MESSAGE_LAYER);
    w.write_bytes(&make_random_bytes());
    w.write_i32(DEFAULT_LAYER);
    w.write_i32(in_seq_no);
    w.write_i32(out_seq_no);
}

#[derive(Clone, Debug)]
pub enum SecretAction {
    NotifyLayer(i32),
    SetTtl(i32),
    Resend(i32, i32),
    Noop,
}

fn write_action(w: &mut TlWriter, action: &SecretAction) {
    match action {
        SecretAction::NotifyLayer(layer) => {
            w.write_u32(ID_ACTION_NOTIFY_LAYER);
            w.write_i32(*layer);
        }
        SecretAction::SetTtl(ttl) => {
            w.write_u32(ID_ACTION_SET_TTL);
            w.write_i32(*ttl);
        }
        SecretAction::Resend(start, end) => {
            w.write_u32(ID_ACTION_RESEND);
            w.write_i32(*start);
            w.write_i32(*end);
        }
        SecretAction::Noop => w.write_u32(ID_ACTION_NOOP),
    }
}

#[derive(Debug)]
pub struct ParsedSecret {
    pub layer: i32,
    pub out_seq_no: i32,
    pub text: Option<String>,
    pub action: Option<SecretAction>,
    pub random_id: i64,
}

fn read_action(r: &mut TlReader) -> Result<Option<SecretAction>, String> {
    let ctor = r.read_u32()?;
    match ctor {
        ID_ACTION_NOTIFY_LAYER => Ok(Some(SecretAction::NotifyLayer(r.read_i32()?))),
        ID_ACTION_SET_TTL => Ok(Some(SecretAction::SetTtl(r.read_i32()?))),
        ID_ACTION_RESEND => {
            let start = r.read_i32()?;
            let end = r.read_i32()?;
            Ok(Some(SecretAction::Resend(start, end)))
        }
        ID_ACTION_NOOP => Ok(Some(SecretAction::Noop)),
        // 未知或暂不处理的动作：结束解析
        _ => Ok(None),
    }
}

pub fn parse_secret_plaintext(data: &[u8]) -> Result<ParsedSecret, String> {
    let mut r = TlReader::new(data);
    let first = r.read_u32()?;
    if first == ID_DECRYPTED_MESSAGE_LAYER {
        let _random = r.read_bytes()?;
        let layer = r.read_i32()?;
        let _in_seq = r.read_i32()?;
        let out_seq = r.read_i32()?;
        let ctor = r.read_u32()?;
        parse_message_body(&mut r, ctor, layer, out_seq)
    } else if first == ID_DECRYPTED_MESSAGE_SERVICE8 {
        let random_id = r.read_i64()?;
        let _random = r.read_bytes()?;
        let action = read_action(&mut r)?;
        // 第 8 层服务消息没有序号，也不能推进 in_seq_no
        Ok(ParsedSecret { layer: 0, out_seq_no: 0, text: None, action, random_id })
    } else {
        parse_message_body(&mut r, first, 0, 0)
    }
}

fn parse_message_body(r: &mut TlReader, ctor: u32, layer: i32, out_seq: i32) -> Result<ParsedSecret, String> {
    match ctor {
        ID_DECRYPTED_MESSAGE | ID_DECRYPTED_MESSAGE_OLD => {
            let flags = r.read_u32()?;
            let random_id = r.read_i64()?;
            let _ttl = r.read_i32()?;
            let message = String::from_utf8_lossy(&r.read_bytes()?).to_string();
            let has_media = flags & (1 << 9) != 0;
            let text = if message.is_empty() && has_media {
                "【加密媒体消息】".to_string()
            } else if has_media {
                format!("{message} 【含加密媒体】")
            } else {
                message
            };
            Ok(ParsedSecret { layer, out_seq_no: out_seq, text: Some(text), action: None, random_id })
        }
        // layer 8 文本：random_id:long random_bytes:bytes message:string media
        0x1f814f1f => {
            let random_id = r.read_i64()?;
            let _random = r.read_bytes()?;
            let text = String::from_utf8_lossy(&r.read_bytes()?).to_string();
            Ok(ParsedSecret { layer, out_seq_no: out_seq, text: Some(text), action: None, random_id })
        }
        // layer 17 文本：random_id:long ttl:int message:string media
        0x204d3878 => {
            let random_id = r.read_i64()?;
            let _ttl = r.read_i32()?;
            let text = String::from_utf8_lossy(&r.read_bytes()?).to_string();
            Ok(ParsedSecret { layer, out_seq_no: out_seq, text: Some(text), action: None, random_id })
        }
        ID_DECRYPTED_MESSAGE_SERVICE => {
            let random_id = r.read_i64()?;
            let action = read_action(r)?;
            Ok(ParsedSecret { layer, out_seq_no: out_seq, text: None, action, random_id })
        }
        ID_DECRYPTED_MESSAGE_SERVICE8 => {
            let random_id = r.read_i64()?;
            let _random = r.read_bytes()?;
            let action = read_action(r)?;
            Ok(ParsedSecret { layer, out_seq_no: out_seq, text: None, action, random_id })
        }
        other => Err(format!("未知私密消息类型 {other:#010x}")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn secret_message_roundtrip() {
        let mut key = [0u8; 256];
        for (i, b) in key.iter_mut().enumerate() {
            *b = (i * 7 + 3) as u8;
        }
        let plain = serialize_layer_text(3, 4, 123456789, 0, "你好，私密聊天");
        let blob = encrypt_message(&key, &plain, true).unwrap();
        // 对方视角 admin=false，解密使用发送方向相反的密钥切片
        let out = decrypt_message(&key, &blob, false).unwrap();
        assert_eq!(out, plain);
        let parsed = parse_secret_plaintext(&out).unwrap();
        assert_eq!(parsed.text.as_deref(), Some("你好，私密聊天"));
        assert_eq!(parsed.out_seq_no, 4);
    }

    #[test]
    fn secret_dh_shared_key_matches() {
        let p = dh_test_prime();
        let a = DhContext::generate(3, &p).unwrap();
        let b = DhContext::generate(3, &p).unwrap();
        let sa = a.shared_with(&b.public_value).unwrap();
        let sb = b.shared_with(&a.public_value).unwrap();
        assert_eq!(sa, sb);
        assert_eq!(key_fingerprint(&sa), key_fingerprint(&sb));
    }

    fn dh_test_prime() -> Vec<u8> {
        // 256 字节素数，仅用于单测校验 DH 数学一致性
        let mut p = vec![0xffu8; 256];
        p[0] = 0xff;
        p[255] = 0xfb;
        p
    }
}
