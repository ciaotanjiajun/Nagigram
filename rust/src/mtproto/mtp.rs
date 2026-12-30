//! MTProto 明文/加密消息封装与解封。

use super::crypto::{aes_ige_decrypt, aes_ige_encrypt, random_bytes, sha256_many};

pub const CTOR_MSG_CONTAINER: u32 = 0x73f1f8dc;
pub const CTOR_RPC_RESULT: u32 = 0xf35c6d01;

#[derive(Debug, Clone)]
pub struct DecryptedMessage {
    pub salt: i64,
    pub session_id: i64,
    pub msg_id: i64,
    pub seq_no: i32,
    pub body: Vec<u8>,
}

/// 封装客户端未加密消息（auth_key_id = 0）。
/// 按 MTProto 惯例，明文握手请求可使用 msg_id = 0；外层 Frame 由 Full 传输加 CRC。
pub fn pack_plain_message(body: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(20 + body.len());
    out.extend_from_slice(&0i64.to_le_bytes());
    out.extend_from_slice(&0i64.to_le_bytes());
    out.extend_from_slice(&(body.len() as i32).to_le_bytes());
    out.extend_from_slice(body);
    out
}

/// 使用合法时间 msg_id 封装未加密消息（TCP Full 下部分 DC 会拒绝 msg_id=0）。
pub fn pack_plain_message_now(body: &[u8]) -> Vec<u8> {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default();
    let secs = now.as_secs();
    let frac = ((now.subsec_nanos() as u64) << 32) / 1_000_000_000;
    let msg_id = (((secs as i64) << 32) | ((frac & 0xffff_ffff) as i64)) & !3i64;
    let mut out = Vec::with_capacity(20 + body.len());
    out.extend_from_slice(&0i64.to_le_bytes());
    out.extend_from_slice(&msg_id.to_le_bytes());
    out.extend_from_slice(&(body.len() as i32).to_le_bytes());
    out.extend_from_slice(body);
    out
}

/// 解析服务端未加密消息，返回 body。
pub fn unpack_plain_message(packet: &[u8]) -> Result<Vec<u8>, String> {
    if packet.len() < 20 {
        return Err("明文消息过短".into());
    }
    let auth_key_id = i64::from_le_bytes(packet[0..8].try_into().unwrap());
    if auth_key_id != 0 {
        return Err("明文消息 auth_key_id 非 0".into());
    }
    let msg_id = i64::from_le_bytes(packet[8..16].try_into().unwrap());
    if msg_id <= 0 || msg_id % 4 != 1 {
        return Err(format!("明文响应 msg_id 非法：{msg_id}"));
    }
    let len = i32::from_le_bytes(packet[16..20].try_into().unwrap());
    if len <= 0 || 20 + len as usize > packet.len() {
        return Err("明文消息长度非法".into());
    }
    Ok(packet[20..20 + len as usize].to_vec())
}

fn calc_aes_key_iv(auth_key: &[u8; 256], msg_key: &[u8; 16], server_side: bool) -> ([u8; 32], [u8; 32]) {
    let x = if server_side { 8usize } else { 0usize };
    let sha_a = sha256_many(&[msg_key, &auth_key[x..x + 36]]);
    let sha_b = sha256_many(&[&auth_key[40 + x..40 + x + 36], msg_key]);
    let mut aes_key = [0u8; 32];
    aes_key[..8].copy_from_slice(&sha_a[..8]);
    aes_key[8..24].copy_from_slice(&sha_b[8..24]);
    aes_key[24..].copy_from_slice(&sha_a[24..32]);
    let mut aes_iv = [0u8; 32];
    aes_iv[..8].copy_from_slice(&sha_b[..8]);
    aes_iv[8..24].copy_from_slice(&sha_a[8..24]);
    aes_iv[24..].copy_from_slice(&sha_b[24..32]);
    (aes_key, aes_iv)
}

fn key_id_of(auth_key: &[u8; 256]) -> [u8; 8] {
    let sha = super::crypto::sha1(auth_key);
    let mut out = [0u8; 8];
    out.copy_from_slice(&sha[12..20]);
    out
}

fn encrypt_with_side(
    packet_plain: &[u8],
    auth_key: &[u8; 256],
    server_side: bool,
) -> Vec<u8> {
    assert_eq!(packet_plain.len() % 16, 0);
    let x = if server_side { 8usize } else { 0usize };
    let msg_key_large = sha256_many(&[&auth_key[88 + x..88 + x + 32], packet_plain]);
    let mut msg_key = [0u8; 16];
    msg_key.copy_from_slice(&msg_key_large[8..24]);
    let (aes_key, aes_iv) = calc_aes_key_iv(auth_key, &msg_key, server_side);
    let mut cipher = packet_plain.to_vec();
    aes_ige_encrypt(&mut cipher, &aes_key, &aes_iv);
    let mut out = Vec::with_capacity(24 + cipher.len());
    out.extend_from_slice(&key_id_of(auth_key));
    out.extend_from_slice(&msg_key);
    out.extend_from_slice(&cipher);
    out
}

fn decrypt_with_side(
    packet: &[u8],
    auth_key: &[u8; 256],
    server_side: bool,
) -> Result<(DecryptedMessage, usize), String> {
    if packet.len() < 24 || (packet.len() - 24) % 16 != 0 {
        return Err("加密消息长度非法".into());
    }
    let key_id = key_id_of(auth_key);
    if packet[..8] != key_id {
        return Err("auth_key_id 不匹配".into());
    }
    let mut msg_key = [0u8; 16];
    msg_key.copy_from_slice(&packet[8..24]);
    let (aes_key, aes_iv) = calc_aes_key_iv(auth_key, &msg_key, server_side);
    let mut plain = packet[24..].to_vec();
    aes_ige_decrypt(&mut plain, &aes_key, &aes_iv);
    let x = if server_side { 8usize } else { 0usize };
    let check = sha256_many(&[&auth_key[88 + x..88 + x + 32], &plain]);
    if check[8..24] != msg_key {
        return Err("msg_key 校验失败".into());
    }
    if plain.len() < 32 {
        return Err("加密明文过短".into());
    }
    let salt = i64::from_le_bytes(plain[0..8].try_into().unwrap());
    let session_id = i64::from_le_bytes(plain[8..16].try_into().unwrap());
    let msg_id = i64::from_le_bytes(plain[16..24].try_into().unwrap());
    let seq_no = i32::from_le_bytes(plain[24..28].try_into().unwrap());
    let len = i32::from_le_bytes(plain[28..32].try_into().unwrap());
    if len < 0 || 32 + len as usize > plain.len() {
        return Err("加密消息长度字段非法".into());
    }
    let body_end = 32 + len as usize;
    let padding_len = plain.len() - body_end;
    if padding_len < 12 || padding_len > 1024 {
        return Err(format!("MTProto 2.0 填充长度非法：{padding_len}"));
    }
    Ok((
        DecryptedMessage {
            salt,
            session_id,
            msg_id,
            seq_no,
            body: plain[32..body_end].to_vec(),
        },
        body_end,
    ))
}

/// 客户端侧加密会话状态。
pub struct EncryptedSession {
    auth_key: [u8; 256],
    pub salt: i64,
    pub session_id: i64,
    pub time_offset: i32,
    sequence: i32,
    last_msg_id: i64,
}

impl EncryptedSession {
    pub fn new(auth_key: [u8; 256], salt: i64, session_id: i64, time_offset: i32) -> Self {
        Self {
            auth_key,
            salt,
            session_id,
            time_offset,
            sequence: 0,
            last_msg_id: 0,
        }
    }

    pub fn key_id(&self) -> [u8; 8] {
        key_id_of(&self.auth_key)
    }

    pub fn key_bytes(&self) -> [u8; 256] {
        self.auth_key
    }

    pub fn next_msg_id(&mut self) -> i64 {
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default();
        let secs = (now.as_secs() as i64) + self.time_offset as i64;
        let nanos = now.subsec_nanos() as u64;
        let frac = (nanos << 32) / 1_000_000_000;
        let mut msg_id = ((secs as u64) << 32) | (frac & 0xffff_ffff);
        msg_id &= !3u64;
        if msg_id as i64 <= self.last_msg_id {
            msg_id = (self.last_msg_id + 4) as u64;
        }
        self.last_msg_id = msg_id as i64;
        self.last_msg_id
    }

    fn next_seq_no(&mut self, content_related: bool) -> i32 {
        if content_related {
            self.sequence += 2;
            self.sequence - 1
        } else {
            self.sequence
        }
    }

    pub fn encrypt_message(&mut self, body: &[u8], content_related: bool) -> (i64, Vec<u8>) {
        let msg_id = self.next_msg_id();
        let seq_no = self.next_seq_no(content_related);
        let mut plain = Vec::with_capacity(32 + body.len() + 32);
        plain.extend_from_slice(&self.salt.to_le_bytes());
        plain.extend_from_slice(&self.session_id.to_le_bytes());
        plain.extend_from_slice(&msg_id.to_le_bytes());
        plain.extend_from_slice(&seq_no.to_le_bytes());
        plain.extend_from_slice(&(body.len() as i32).to_le_bytes());
        plain.extend_from_slice(body);
        let pad_len = 16 + (16 - (plain.len() % 16));
        plain.extend_from_slice(&random_bytes(pad_len));
        assert_eq!(plain.len() % 16, 0);
        // 填充后的完整明文参与 msg_key 计算
        let x = 0usize;
        let msg_key_large = sha256_many(&[
            &self.auth_key[88 + x..88 + x + 32],
            &plain,
        ]);
        let mut msg_key = [0u8; 16];
        msg_key.copy_from_slice(&msg_key_large[8..24]);
        let (aes_key, aes_iv) = calc_aes_key_iv(&self.auth_key, &msg_key, false);
        aes_ige_encrypt(&mut plain, &aes_key, &aes_iv);
        let mut out = Vec::with_capacity(24 + plain.len());
        out.extend_from_slice(&self.key_id());
        out.extend_from_slice(&msg_key);
        out.extend_from_slice(&plain);
        (msg_id, out)
    }

    pub fn decrypt_server_message(&self, packet: &[u8]) -> Result<DecryptedMessage, String> {
        let (msg, _) = decrypt_with_side(packet, &self.auth_key, true)?;
        if msg.session_id != self.session_id {
            return Err("服务端消息 session_id 不匹配".into());
        }
        Ok(msg)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key() -> [u8; 256] {
        let mut k = [0u8; 256];
        for (i, b) in k.iter_mut().enumerate() {
            *b = i as u8;
        }
        k
    }

    #[test]
    fn plain_message_roundtrip() {
        let body = vec![1, 2, 3, 4, 5, 6, 7, 8];
        let packed = pack_plain_message(&body);
        assert_eq!(packed.len(), 28);
        // 模拟服务端响应：auth_key_id=0, msg_id=4k+1, len, body
        let mut resp = Vec::new();
        resp.extend_from_slice(&0i64.to_le_bytes());
        resp.extend_from_slice(&(5i64).to_le_bytes());
        resp.extend_from_slice(&(body.len() as i32).to_le_bytes());
        resp.extend_from_slice(&body);
        assert_eq!(unpack_plain_message(&resp).unwrap(), body);
    }

    #[test]
    fn client_encrypt_server_decrypt_roundtrip() {
        let auth_key = key();
        let mut client = EncryptedSession::new(auth_key, 0x1122334455667788, 0x99aabbccddeeff00u64 as i64, 0);
        let body = vec![0xde, 0xad, 0xbe, 0xef, 1, 2, 3, 4];
        let (msg_id, packet) = client.encrypt_message(&body, true);
        assert!(msg_id > 0 && msg_id % 4 == 0);
        // 服务器侧使用 x=0 解密客户端消息
        let (msg, _) = decrypt_with_side(&packet, &auth_key, false).unwrap();
        assert_eq!(msg.msg_id, msg_id);
        assert_eq!(msg.salt, client.salt);
        assert_eq!(msg.session_id, client.session_id);
        assert_eq!(msg.seq_no, 1);
        assert_eq!(msg.body, body);
    }

    #[test]
    fn server_encrypt_client_decrypt_roundtrip() {
        let auth_key = key();
        let client = EncryptedSession::new(auth_key, 0, 0x1234567890abcdef, 0);
        let salt = 0x0102030405060708i64;
        let msg_id = 0x0000067f_00000001i64; // 4k+1
        let seq = 1i32;
        let body = b"rpc-result-body".to_vec();
        let mut plain = Vec::new();
        plain.extend_from_slice(&salt.to_le_bytes());
        plain.extend_from_slice(&client.session_id.to_le_bytes());
        plain.extend_from_slice(&msg_id.to_le_bytes());
        plain.extend_from_slice(&seq.to_le_bytes());
        plain.extend_from_slice(&(body.len() as i32).to_le_bytes());
        plain.extend_from_slice(&body);
        let pad_len = 16 + (16 - (plain.len() % 16));
        plain.extend_from_slice(&vec![0x5a; pad_len]);
        let packet = encrypt_with_side(&plain, &auth_key, true);
        let got = client.decrypt_server_message(&packet).unwrap();
        assert_eq!(got.msg_id, msg_id);
        assert_eq!(got.seq_no, seq);
        assert_eq!(got.body, body);
        assert_eq!(got.salt, salt);
    }
}
