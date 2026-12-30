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
const ID_ACTION_REQUEST_KEY: u32 = 0xf3c9611b;
const ID_ACTION_ACCEPT_KEY: u32 = 0x6fe1735b;
const ID_ACTION_COMMIT_KEY: u32 = 0xec2e0b9b;
const ID_ACTION_ABORT_KEY: u32 = 0xdd05ec6b;

const ID_MEDIA_PHOTO: u32 = 0xf1fa8d78;
const ID_MEDIA_PHOTO_OLD: u32 = 0x32798a8c;
const ID_MEDIA_DOCUMENT: u32 = 0x6abd9782;
const ID_MEDIA_DOCUMENT_OLD: u32 = 0xb095434b;
const ID_MEDIA_EMPTY: u32 = 0x089f5c4a;
const ID_TL_VECTOR: u32 = 0x1cb5c415;
const ID_ATTR_IMAGE_SIZE: u32 = 0x6c37c15c;
const ID_ATTR_ANIMATED: u32 = 0x11b58939;
const ID_ATTR_STICKER: u32 = 0x3a556302;
const ID_ATTR_STICKER_OLD: u32 = 0xfb0a5727;
const ID_ATTR_VIDEO: u32 = 0x0ef02ce6;
const ID_ATTR_AUDIO: u32 = 0x9852f9c6;
const ID_ATTR_FILENAME: u32 = 0x15590068;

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

/// 私密聊天媒体里的文档属性（只保留客户端展示与发送需要的字段）。
#[derive(Clone, Debug)]
pub enum SecretMediaAttr {
    FileName(String),
    Video { duration: i32, w: i32, h: i32 },
    Audio { voice: bool, duration: i32, title: String, performer: String },
    ImageSize { w: i32, h: i32 },
    Other,
}

/// 解密后的私密聊天媒体描述；key/iv 用于下载后解密文件本体。
#[derive(Clone, Debug)]
pub enum SecretMedia {
    Photo { w: i32, h: i32, size: i64, key: Vec<u8>, iv: Vec<u8>, caption: String },
    Document { mime: String, size: i64, key: Vec<u8>, iv: Vec<u8>, attrs: Vec<SecretMediaAttr>, caption: String },
    Unsupported,
}

/// 私密聊天文件本体加密：随机 key/iv，AES-256-IGE，随机填充到 16 字节边界。
pub fn file_encrypt(plaintext: &[u8]) -> ([u8; 32], [u8; 32], Vec<u8>) {
    let mut key = [0u8; 32];
    let mut iv = [0u8; 32];
    key.copy_from_slice(&random_bytes(32));
    iv.copy_from_slice(&random_bytes(32));
    let mut buf = plaintext.to_vec();
    let pad = (16 - (buf.len() % 16)) % 16;
    if pad > 0 { buf.extend_from_slice(&random_bytes(pad)); }
    aes_ige_encrypt(&mut buf, &key, &iv);
    (key, iv, buf)
}

/// 解密私密聊天文件密文，并截断到明文原始长度。
pub fn file_decrypt(ciphertext: &[u8], key: &[u8], iv: &[u8], size: usize) -> Result<Vec<u8>, String> {
    if key.len() < 32 || iv.len() < 32 { return Err("文件密钥长度无效".into()); }
    if ciphertext.is_empty() || ciphertext.len() % 16 != 0 { return Err("文件密文长度无效".into()); }
    let mut k = [0u8; 32];
    let mut v = [0u8; 32];
    k.copy_from_slice(&key[..32]);
    v.copy_from_slice(&iv[..32]);
    let mut buf = ciphertext.to_vec();
    aes_ige_decrypt(&mut buf, &k, &v);
    if size > buf.len() { return Err("文件明文长度超过解密结果".into()); }
    buf.truncate(size);
    Ok(buf)
}

/// 私密文件密钥指纹：MD5(key || iv) 前两个 LE i32 异或。
pub fn file_key_fingerprint(key: &[u8; 32], iv: &[u8; 32]) -> i32 {
    let mut input = [0u8; 64];
    input[..32].copy_from_slice(key);
    input[32..].copy_from_slice(iv);
    let d = md5(&input);
    let a = i32::from_le_bytes([d[0], d[1], d[2], d[3]]);
    let b = i32::from_le_bytes([d[4], d[5], d[6], d[7]]);
    a ^ b
}

/// 内置 MD5，避免为零依赖工程引入第三方 crate。
pub fn md5(data: &[u8]) -> [u8; 16] {
    const S: [u32; 64] = [
        7,12,17,22,7,12,17,22,7,12,17,22,7,12,17,22,
        5,9,14,20,5,9,14,20,5,9,14,20,5,9,14,20,
        4,11,16,23,4,11,16,23,4,11,16,23,4,11,16,23,
        6,10,15,21,6,10,15,21,6,10,15,21,6,10,15,21,
    ];
    let mut k = [0u32; 64];
    for (i, slot) in k.iter_mut().enumerate() {
        let v = ((i as f64) + 1.0).sin().abs() * 4294967296.0;
        *slot = v as u32;
    }
    let mut a0: u32 = 0x67452301;
    let mut b0: u32 = 0xefcdab89;
    let mut c0: u32 = 0x98badcfe;
    let mut d0: u32 = 0x10325476;
    let mut msg = data.to_vec();
    let bit_len = (data.len() as u64).wrapping_mul(8);
    msg.push(0x80);
    while msg.len() % 64 != 56 { msg.push(0); }
    msg.extend_from_slice(&bit_len.to_le_bytes());
    for chunk in msg.chunks_exact(64) {
        let mut m = [0u32; 16];
        for (i, word) in m.iter_mut().enumerate() {
            *word = u32::from_le_bytes([chunk[i*4], chunk[i*4+1], chunk[i*4+2], chunk[i*4+3]]);
        }
        let (mut a, mut b, mut c, mut d) = (a0, b0, c0, d0);
        for i in 0..64 {
            let (f, g) = match i / 16 {
                0 => ((b & c) | ((!b) & d), i),
                1 => ((d & b) | ((!d) & c), (5 * i + 1) % 16),
                2 => (b ^ c ^ d, (3 * i + 5) % 16),
                _ => (c ^ (b | (!d)), (7 * i) % 16),
            };
            let tmp = d;
            d = c;
            c = b;
            let sum = a.wrapping_add(f).wrapping_add(k[i]).wrapping_add(m[g]);
            b = b.wrapping_add(sum.rotate_left(S[i]));
            a = tmp;
        }
        a0 = a0.wrapping_add(a);
        b0 = b0.wrapping_add(b);
        c0 = c0.wrapping_add(c);
        d0 = d0.wrapping_add(d);
    }
    let mut out = [0u8; 16];
    out[0..4].copy_from_slice(&a0.to_le_bytes());
    out[4..8].copy_from_slice(&b0.to_le_bytes());
    out[8..12].copy_from_slice(&c0.to_le_bytes());
    out[12..16].copy_from_slice(&d0.to_le_bytes());
    out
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

/// 带媒体的文本消息内部 TL（图片/文件/视频/语音/音频）。
pub fn serialize_layer_media(in_seq_no: i32, out_seq_no: i32, random_id: i64, ttl: i32, caption: &str, media: &SecretMedia) -> Vec<u8> {
    let mut w = TlWriter::new();
    write_layer_head(&mut w, in_seq_no, out_seq_no);
    w.write_u32(ID_DECRYPTED_MESSAGE);
    w.write_u32(1 << 9);
    w.write_i64(random_id);
    w.write_i32(ttl);
    // 私密媒体说明文字放在 media.caption 内，外层 message 留空（与官方客户端一致）
    w.write_bytes(&[]);
    let _ = caption;
    write_media(&mut w, media);
    w.into_bytes()
}

fn write_media(w: &mut TlWriter, media: &SecretMedia) {
    match media {
        SecretMedia::Photo { w: pw, h: ph, size, key, iv, caption } => {
            w.write_u32(ID_MEDIA_PHOTO);
            w.write_bytes(&[]);
            w.write_i32(0);
            w.write_i32(0);
            w.write_i32(*pw);
            w.write_i32(*ph);
            w.write_i32((*size).clamp(0, i32::MAX as i64) as i32);
            w.write_bytes(key);
            w.write_bytes(iv);
            w.write_bytes(caption.as_bytes());
        }
        SecretMedia::Document { mime, size, key, iv, attrs, caption } => {
            w.write_u32(ID_MEDIA_DOCUMENT);
            w.write_bytes(&[]);
            w.write_i32(0);
            w.write_i32(0);
            w.write_bytes(mime.as_bytes());
            w.write_i64(*size);
            w.write_bytes(key);
            w.write_bytes(iv);
            w.write_u32(ID_TL_VECTOR);
            w.write_i32(attrs.len() as i32);
            for attr in attrs { write_media_attr(w, attr); }
            w.write_bytes(caption.as_bytes());
        }
        SecretMedia::Unsupported => w.write_u32(ID_MEDIA_EMPTY),
    }
}

fn write_media_attr(w: &mut TlWriter, attr: &SecretMediaAttr) {
    match attr {
        SecretMediaAttr::FileName(name) => {
            w.write_u32(ID_ATTR_FILENAME);
            w.write_bytes(name.as_bytes());
        }
        SecretMediaAttr::Video { duration, w: vw, h: vh } => {
            w.write_u32(ID_ATTR_VIDEO);
            w.write_u32(0);
            w.write_i32(*duration);
            w.write_i32(*vw);
            w.write_i32(*vh);
        }
        SecretMediaAttr::Audio { voice, duration, title, performer } => {
            w.write_u32(ID_ATTR_AUDIO);
            let mut flags = 0u32;
            if *voice { flags |= 1 << 10; }
            if !title.is_empty() { flags |= 1; }
            if !performer.is_empty() { flags |= 1 << 1; }
            w.write_u32(flags);
            w.write_i32(*duration);
            if !title.is_empty() { w.write_bytes(title.as_bytes()); }
            if !performer.is_empty() { w.write_bytes(performer.as_bytes()); }
        }
        SecretMediaAttr::ImageSize { w: iw, h: ih } => {
            w.write_u32(ID_ATTR_IMAGE_SIZE);
            w.write_i32(*iw);
            w.write_i32(*ih);
        }
        SecretMediaAttr::Other => {
            w.write_u32(ID_ATTR_ANIMATED);
        }
    }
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
    RequestKey { exchange_id: i64, g_a: Vec<u8> },
    AcceptKey { exchange_id: i64, g_b: Vec<u8>, key_fingerprint: i64 },
    CommitKey { exchange_id: i64, key_fingerprint: i64 },
    AbortKey { exchange_id: i64 },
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
        SecretAction::RequestKey { exchange_id, g_a } => {
            w.write_u32(ID_ACTION_REQUEST_KEY);
            w.write_i64(*exchange_id);
            w.write_bytes(g_a);
        }
        SecretAction::AcceptKey { exchange_id, g_b, key_fingerprint } => {
            w.write_u32(ID_ACTION_ACCEPT_KEY);
            w.write_i64(*exchange_id);
            w.write_bytes(g_b);
            w.write_i64(*key_fingerprint);
        }
        SecretAction::CommitKey { exchange_id, key_fingerprint } => {
            w.write_u32(ID_ACTION_COMMIT_KEY);
            w.write_i64(*exchange_id);
            w.write_i64(*key_fingerprint);
        }
        SecretAction::AbortKey { exchange_id } => {
            w.write_u32(ID_ACTION_ABORT_KEY);
            w.write_i64(*exchange_id);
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
    pub media: Option<SecretMedia>,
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
        ID_ACTION_REQUEST_KEY => {
            let exchange_id = r.read_i64()?;
            let g_a = r.read_bytes()?;
            Ok(Some(SecretAction::RequestKey { exchange_id, g_a }))
        }
        ID_ACTION_ACCEPT_KEY => {
            let exchange_id = r.read_i64()?;
            let g_b = r.read_bytes()?;
            let key_fingerprint = r.read_i64()?;
            Ok(Some(SecretAction::AcceptKey { exchange_id, g_b, key_fingerprint }))
        }
        ID_ACTION_COMMIT_KEY => {
            let exchange_id = r.read_i64()?;
            let key_fingerprint = r.read_i64()?;
            Ok(Some(SecretAction::CommitKey { exchange_id, key_fingerprint }))
        }
        ID_ACTION_ABORT_KEY => {
            let exchange_id = r.read_i64()?;
            Ok(Some(SecretAction::AbortKey { exchange_id }))
        }
        ID_ACTION_NOOP => Ok(Some(SecretAction::Noop)),
        // 未知或暂不处理的动作：结束解析
        _ => Ok(None),
    }
}

fn read_media(r: &mut TlReader) -> Result<SecretMedia, String> {
    let ctor = r.read_u32()?;
    match ctor {
        ID_MEDIA_EMPTY => Ok(SecretMedia::Unsupported),
        ID_MEDIA_PHOTO | ID_MEDIA_PHOTO_OLD => {
            let _thumb = r.read_bytes()?;
            let _tw = r.read_i32()?;
            let _th = r.read_i32()?;
            let w = r.read_i32()?;
            let h = r.read_i32()?;
            let size = r.read_i32()? as i64;
            let key = r.read_bytes()?;
            let iv = r.read_bytes()?;
            let caption = r.read_bytes().map(|b| String::from_utf8_lossy(&b).to_string()).unwrap_or_default();
            Ok(SecretMedia::Photo { w, h, size, key, iv, caption })
        }
        ID_MEDIA_DOCUMENT | ID_MEDIA_DOCUMENT_OLD | 0x7afe8ae2 => {
            let _thumb = r.read_bytes()?;
            let _tw = r.read_i32()?;
            let _th = r.read_i32()?;
            let mut old_name = String::new();
            if ctor == ID_MEDIA_DOCUMENT_OLD {
                old_name = String::from_utf8_lossy(&r.read_bytes()?).to_string();
            }
            let mime = String::from_utf8_lossy(&r.read_bytes()?).to_string();
            let size = if ctor == ID_MEDIA_DOCUMENT { r.read_i64()? } else { r.read_i32()? as i64 };
            let key = r.read_bytes()?;
            let iv = r.read_bytes()?;
            let mut attrs = Vec::new();
            if ctor != ID_MEDIA_DOCUMENT_OLD && !r.remaining().is_empty() {
                let vec_ctor = r.read_u32()?;
                if vec_ctor == ID_TL_VECTOR {
                    let count = r.read_i32()?.clamp(0, 64);
                    for _ in 0..count {
                        match read_media_attr(r) {
                            Ok(a) => attrs.push(a),
                            Err(_) => break,
                        }
                    }
                }
            }
            if !old_name.is_empty() { attrs.push(SecretMediaAttr::FileName(old_name)); }
            let caption = if ctor == ID_MEDIA_DOCUMENT_OLD {
                String::new()
            } else {
                r.read_bytes().map(|b| String::from_utf8_lossy(&b).to_string()).unwrap_or_default()
            };
            Ok(SecretMedia::Document { mime, size, key, iv, attrs, caption })
        }
        _ => Ok(SecretMedia::Unsupported),
    }
}

fn read_media_attr(r: &mut TlReader) -> Result<SecretMediaAttr, String> {
    let ctor = r.read_u32()?;
    match ctor {
        ID_ATTR_FILENAME => {
            let name = String::from_utf8_lossy(&r.read_bytes()?).to_string();
            Ok(SecretMediaAttr::FileName(name))
        }
        ID_ATTR_VIDEO => {
            let _flags = r.read_u32()?;
            let duration = r.read_i32()?;
            let w = r.read_i32()?;
            let h = r.read_i32()?;
            Ok(SecretMediaAttr::Video { duration, w, h })
        }
        ID_ATTR_AUDIO => {
            let flags = r.read_u32()?;
            let duration = r.read_i32()?;
            let title = if flags & 1 != 0 { String::from_utf8_lossy(&r.read_bytes()?).to_string() } else { String::new() };
            let performer = if flags & (1 << 1) != 0 { String::from_utf8_lossy(&r.read_bytes()?).to_string() } else { String::new() };
            if flags & (1 << 2) != 0 { let _ = r.read_bytes()?; }
            Ok(SecretMediaAttr::Audio { voice: flags & (1 << 10) != 0, duration, title, performer })
        }
        ID_ATTR_IMAGE_SIZE => {
            let w = r.read_i32()?;
            let h = r.read_i32()?;
            Ok(SecretMediaAttr::ImageSize { w, h })
        }
        ID_ATTR_ANIMATED => Ok(SecretMediaAttr::Other),
        ID_ATTR_STICKER_OLD => Ok(SecretMediaAttr::Other),
        ID_ATTR_STICKER => {
            let _alt = r.read_bytes()?;
            let set_ctor = r.read_u32()?;
            if set_ctor == 0x861cc8a0 { let _ = r.read_bytes(); }
            Ok(SecretMediaAttr::Other)
        }
        other => Err(format!("未知文档属性 {other:#010x}")),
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
        Ok(ParsedSecret { layer: 0, out_seq_no: 0, text: None, action, random_id, media: None })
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
            let media = if has_media { read_media(r).ok() } else { None };
            let text = if message.is_empty() && media.is_some() {
                String::new()
            } else {
                message
            };
            Ok(ParsedSecret { layer, out_seq_no: out_seq, text: Some(text), action: None, random_id, media })
        }
        // layer 8 文本：random_id:long random_bytes:bytes message:string media
        0x1f814f1f => {
            let random_id = r.read_i64()?;
            let _random = r.read_bytes()?;
            let text = String::from_utf8_lossy(&r.read_bytes()?).to_string();
            let media = if !r.remaining().is_empty() { read_media(r).ok() } else { None };
            Ok(ParsedSecret { layer, out_seq_no: out_seq, text: Some(text), action: None, random_id, media })
        }
        // layer 17 文本：random_id:long ttl:int message:string media
        0x204d3878 => {
            let random_id = r.read_i64()?;
            let _ttl = r.read_i32()?;
            let text = String::from_utf8_lossy(&r.read_bytes()?).to_string();
            let media = if !r.remaining().is_empty() { read_media(r).ok() } else { None };
            Ok(ParsedSecret { layer, out_seq_no: out_seq, text: Some(text), action: None, random_id, media })
        }
        ID_DECRYPTED_MESSAGE_SERVICE => {
            let random_id = r.read_i64()?;
            let action = read_action(r)?;
            Ok(ParsedSecret { layer, out_seq_no: out_seq, text: None, action, random_id, media: None })
        }
        ID_DECRYPTED_MESSAGE_SERVICE8 => {
            let random_id = r.read_i64()?;
            let _random = r.read_bytes()?;
            let action = read_action(r)?;
            Ok(ParsedSecret { layer, out_seq_no: out_seq, text: None, action, random_id, media: None })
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
    fn secret_media_roundtrip_and_file_crypto() {
        let mut all = Vec::new();
        for b in md5(b"abc") { all.push(format!("{b:02x}")); }
        assert_eq!(all.join(""), "900150983cd24fb0d6963f7d28e17f72");
        let (key, iv, ct) = file_encrypt(b"hello secret file payload");
        let pt = file_decrypt(&ct, &key, &iv, 25).unwrap();
        assert_eq!(pt, b"hello secret file payload");
        let doc = SecretMedia::Document {
            mime: "text/plain".into(),
            size: 25,
            key: key.to_vec(),
            iv: iv.to_vec(),
            attrs: vec![SecretMediaAttr::FileName("hello.txt".into())],
            caption: "文件说明".into(),
        };
        let plain = serialize_layer_media(1, 2, 42, 0, "文件说明", &doc);
        let parsed = parse_secret_plaintext(&plain).unwrap();
        assert_eq!(parsed.text.as_deref(), Some(""));
        match parsed.media {
            Some(SecretMedia::Document { mime, size, attrs, caption, .. }) => {
                assert_eq!(mime, "text/plain");
                assert_eq!(size, 25);
                assert_eq!(caption, "文件说明");
                assert!(attrs.iter().any(|a| matches!(a, SecretMediaAttr::FileName(n) if n == "hello.txt")));
            }
            other => panic!("media parse failed: {other:?}"),
        }
        let fp = file_key_fingerprint(&key, &iv);
        assert_ne!(fp, 0);
    }

    #[test]
    fn secret_rekey_actions_roundtrip() {
        for action in [
            SecretAction::RequestKey { exchange_id: 42, g_a: vec![1, 2, 3, 4] },
            SecretAction::AcceptKey { exchange_id: 42, g_b: vec![5, 6, 7, 8], key_fingerprint: 99 },
            SecretAction::CommitKey { exchange_id: 42, key_fingerprint: 99 },
            SecretAction::AbortKey { exchange_id: 42 },
        ] {
            let plain = serialize_layer_service(1, 2, 7, action.clone());
            let parsed = parse_secret_plaintext(&plain).unwrap();
            match (parsed.action.unwrap(), action) {
                (SecretAction::RequestKey { exchange_id: a, g_a: x }, SecretAction::RequestKey { exchange_id: b, g_a: y }) => { assert_eq!(a, b); assert_eq!(x, y); }
                (SecretAction::AcceptKey { exchange_id: a, g_b: x, key_fingerprint: fa }, SecretAction::AcceptKey { exchange_id: b, g_b: y, key_fingerprint: fb }) => { assert_eq!(a, b); assert_eq!(x, y); assert_eq!(fa, fb); }
                (SecretAction::CommitKey { exchange_id: a, key_fingerprint: fa }, SecretAction::CommitKey { exchange_id: b, key_fingerprint: fb }) => { assert_eq!(a, b); assert_eq!(fa, fb); }
                (SecretAction::AbortKey { exchange_id: a }, SecretAction::AbortKey { exchange_id: b }) => assert_eq!(a, b),
                _ => panic!("rekey action mismatch"),
            }
        }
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
