//! MTProxy 代理配置解析与 FakeTLS 伪装握手。
//!
//! 支持三种代理密钥：
//! - 32 位十六进制：16 字节密钥，使用 Abridged 帧；
//! - 34 位且以 `dd` 开头：Padded Intermediate 帧；
//! - 34 位以上且以 `ee` 开头：`0xee` + 16 字节密钥 + 域名的十六进制 ASCII，
//!   外层走 FakeTLS 记录封装，内部仍是 Padded Intermediate 帧。

use std::io::{self, Read, Write};
use std::net::TcpStream;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use super::crypto::random_bytes;

#[derive(Clone, Debug, PartialEq)]
pub enum ProxyKind {
    /// 16 字节密钥，Abridged 帧。
    Plain([u8; 16]),
    /// `dd` 前缀密钥，Padded Intermediate 帧。
    Padded([u8; 16]),
    /// `ee` 前缀密钥，FakeTLS + Padded Intermediate。
    FakeTls {
        secret: [u8; 16],
        domain: String,
    },
}

#[derive(Clone, Debug)]
pub struct ProxyConfig {
    pub host: String,
    pub port: u16,
    /// 规范化小写十六进制密钥，用于回显与去重。
    pub secret_hex: String,
    pub kind: ProxyKind,
}

fn hex_decode(s: &str) -> Result<Vec<u8>, String> {
    if s.len() % 2 != 0 {
        return Err("代理密钥十六进制长度必须是偶数".into());
    }
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len() / 2);
    for i in (0..bytes.len()).step_by(2) {
        let hi = (bytes[i] as char).to_digit(16).ok_or_else(|| "代理密钥包含非十六进制字符".to_string())?;
        let lo = (bytes[i + 1] as char).to_digit(16).ok_or_else(|| "代理密钥包含非十六进制字符".to_string())?;
        out.push(((hi << 4) | lo) as u8);
    }
    Ok(out)
}

impl ProxyConfig {
    pub fn parse(host: &str, port: u16, secret: &str) -> Result<Self, String> {
        let host = host.trim().to_string();
        if host.is_empty() || port == 0 {
            return Err("代理地址或端口无效".into());
        }
        let secret_hex = secret.trim().to_ascii_lowercase();
        if secret_hex.len() < 32 || secret_hex.len() > 256 || secret_hex.len() % 2 != 0 {
            return Err("代理密钥长度无效".into());
        }
        let raw = hex_decode(&secret_hex)?;
        let kind = if raw.len() == 16 {
            let mut key = [0u8; 16];
            key.copy_from_slice(&raw);
            ProxyKind::Plain(key)
        } else if raw.len() == 17 && raw[0] == 0xdd {
            let mut key = [0u8; 16];
            key.copy_from_slice(&raw[1..17]);
            ProxyKind::Padded(key)
        } else if raw.len() > 18 && raw[0] == 0xee {
            let mut key = [0u8; 16];
            key.copy_from_slice(&raw[1..17]);
            let domain = String::from_utf8(raw[17..].to_vec())
                .map_err(|_| "FakeTLS 代理域名不是有效 UTF-8".to_string())?;
            if domain.is_empty() || domain.len() > 253 || domain.chars().any(|c| c.is_whitespace() || c == '/') {
                return Err("FakeTLS 代理域名无效".into());
            }
            ProxyKind::FakeTls { secret: key, domain }
        } else {
            return Err("不支持的 MTProxy 密钥格式".into());
        };
        Ok(Self { host, port, secret_hex, kind })
    }

    pub fn display(&self) -> String {
        format!("{}:{}", self.host, self.port)
    }
}

/// HMAC-SHA256。
pub fn hmac_sha256(key: &[u8], data: &[u8]) -> [u8; 32] {
    let mut k0 = [0u8; 64];
    if key.len() > 64 {
        let h = super::crypto::sha256(key);
        k0[..32].copy_from_slice(&h);
    } else {
        k0[..key.len()].copy_from_slice(key);
    }
    let mut ipad = [0x36u8; 64];
    let mut opad = [0x5cu8; 64];
    for i in 0..64 {
        ipad[i] ^= k0[i];
        opad[i] ^= k0[i];
    }
    let inner = super::crypto::sha256_many(&[&ipad, data]);
    super::crypto::sha256_many(&[&opad, &inner])
}

fn unix_now() -> u32 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs() as u32).unwrap_or(0)
}

fn write_u16(out: &mut Vec<u8>, v: u16) {
    out.extend_from_slice(&v.to_be_bytes());
}

fn ext(t: u16, body: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(4 + body.len());
    write_u16(&mut out, t);
    write_u16(&mut out, body.len() as u16);
    out.extend_from_slice(body);
    out
}

/// 构造伪装 TLS 1.3 ClientHello 记录，返回 `(record, client_digest)`。
pub fn build_fake_tls_client_hello(secret: &[u8; 16], domain: &str) -> (Vec<u8>, [u8; 32]) {
    let domain_bytes = domain.as_bytes();
    let session_id = random_bytes(32);
    let grease_seed = random_bytes(4);
    let grease_u16 = |b: u8| -> u16 {
        let v = (b & 0xf0) | 0x0a;
        ((v as u16) << 8) | v as u16
    };
    let grease_cipher = grease_u16(grease_seed[0]);
    let grease_group = grease_u16(grease_seed[1]);
    let grease_version = grease_u16(grease_seed[2]);
    let grease_ext = grease_u16(grease_seed[3]);

    let mut cipher_suites = Vec::new();
    write_u16(&mut cipher_suites, grease_cipher);
    for c in [
        0x1301u16, 0x1302, 0x1303, 0xc02b, 0xc02f, 0xc02c, 0xc030, 0xcca9, 0xcca8,
        0xc013, 0xc014, 0x009c, 0x009d, 0x002f, 0x0035,
    ] {
        write_u16(&mut cipher_suites, c);
    }

    let mut ext_body = Vec::new();

    // server_name
    let mut sni = Vec::new();
    write_u16(&mut sni, (domain_bytes.len() + 3) as u16);
    sni.push(0x00);
    write_u16(&mut sni, domain_bytes.len() as u16);
    sni.extend_from_slice(domain_bytes);
    ext_body.extend_from_slice(&ext(0x0000, &sni));

    // supported_groups
    let mut sup_grp = vec![0x00, 0x06];
    write_u16(&mut sup_grp, grease_group);
    sup_grp.extend_from_slice(&[0x00, 0x1d, 0x00, 0x17]);
    ext_body.extend_from_slice(&ext(0x000a, &sup_grp));

    // ec_point_formats
    ext_body.extend_from_slice(&[0x00, 0x0b, 0x00, 0x02, 0x01, 0x00]);

    // signature_algorithms
    ext_body.extend_from_slice(&[
        0x00, 0x0d, 0x00, 0x12, 0x00, 0x10, 0x04, 0x03, 0x08, 0x04, 0x04, 0x01, 0x05,
        0x03, 0x08, 0x05, 0x05, 0x01, 0x08, 0x06, 0x06, 0x01,
    ]);

    // ALPN
    ext_body.extend_from_slice(&[
        0x00, 0x10, 0x00, 0x0e, 0x00, 0x0c, 0x02, b'h', b'2', 0x08, b'h', b't', b't',
        b'p', b'/', b'1', b'.', b'1',
    ]);

    // extended_master_secret / session_ticket
    ext_body.extend_from_slice(&[0x00, 0x17, 0x00, 0x00]);
    ext_body.extend_from_slice(&[0x00, 0x23, 0x00, 0x00]);

    // supported_versions
    let mut sup_ver = vec![0x04];
    write_u16(&mut sup_ver, grease_version);
    sup_ver.extend_from_slice(&[0x03, 0x04]);
    ext_body.extend_from_slice(&ext(0x002b, &sup_ver));

    // psk_key_exchange_modes
    ext_body.extend_from_slice(&[0x00, 0x2d, 0x00, 0x02, 0x01, 0x01]);

    // key_share
    let key_share_pub = random_bytes(32);
    let mut key_share = vec![0x00, 0x24, 0x00, 0x1d, 0x00, 0x20];
    key_share.extend_from_slice(&key_share_pub);
    ext_body.extend_from_slice(&ext(0x0033, &key_share));

    // renegotiation_info
    ext_body.extend_from_slice(&[0xff, 0x01, 0x00, 0x01, 0x00]);

    // GREASE extension
    let mut grease_ext_entry = Vec::new();
    write_u16(&mut grease_ext_entry, grease_ext);
    write_u16(&mut grease_ext_entry, 0x0002);
    write_u16(&mut grease_ext_entry, 0x0000);
    ext_body.extend_from_slice(&grease_ext_entry);

    // 整个 ClientHello 记录补齐到常见浏览器大小 517 字节。
    const TARGET_RECORD_LEN: usize = 517;
    const RECORD_HEADER: usize = 5;
    const HANDSHAKE_HEADER: usize = 4;
    let prefix_len = 2 + 32 + 1 + session_id.len() + 2 + cipher_suites.len() + 2 + 2;
    let unpadded_body = prefix_len + ext_body.len();
    if unpadded_body + RECORD_HEADER + HANDSHAKE_HEADER < TARGET_RECORD_LEN {
        let pad_needed = TARGET_RECORD_LEN - unpadded_body - RECORD_HEADER - HANDSHAKE_HEADER - 4;
        ext_body.extend_from_slice(&ext(0x0015, &vec![0u8; pad_needed]));
    }

    let mut hello_body = Vec::new();
    hello_body.extend_from_slice(&[0x03, 0x03]);
    hello_body.extend_from_slice(&[0u8; 32]);
    hello_body.push(session_id.len() as u8);
    hello_body.extend_from_slice(&session_id);
    write_u16(&mut hello_body, cipher_suites.len() as u16);
    hello_body.extend_from_slice(&cipher_suites);
    hello_body.extend_from_slice(&[0x01, 0x00]);
    write_u16(&mut hello_body, ext_body.len() as u16);
    hello_body.extend_from_slice(&ext_body);

    let hs_len = hello_body.len() as u32;
    let mut handshake = vec![
        0x01,
        ((hs_len >> 16) & 0xff) as u8,
        ((hs_len >> 8) & 0xff) as u8,
        (hs_len & 0xff) as u8,
    ];
    handshake.extend_from_slice(&hello_body);

    let mut record = Vec::with_capacity(5 + handshake.len());
    record.push(0x16);
    record.extend_from_slice(&[0x03, 0x01]);
    write_u16(&mut record, handshake.len() as u16);
    record.extend_from_slice(&handshake);

    // TLS record(5) + handshake header(4) + version(2) = 11
    const CLIENT_RANDOM_OFFSET: usize = 11;
    let mut digest = hmac_sha256(secret, &record);
    let now = unix_now();
    let last4 = u32::from_le_bytes(digest[28..32].try_into().unwrap()) ^ now;
    digest[28..32].copy_from_slice(&last4.to_le_bytes());
    record[CLIENT_RANDOM_OFFSET..CLIENT_RANDOM_OFFSET + 32].copy_from_slice(&digest);
    (record, digest)
}

pub fn read_tls_record(stream: &mut TcpStream) -> io::Result<(u8, Vec<u8>)> {
    let mut hdr = [0u8; 5];
    stream.read_exact(&mut hdr)?;
    let rec_type = hdr[0];
    let len = u16::from_be_bytes([hdr[3], hdr[4]]) as usize;
    if len > 16384 + 2048 {
        return Err(io::Error::new(io::ErrorKind::InvalidData, format!("TLS 记录长度非法：{len}")));
    }
    let mut bytes = Vec::with_capacity(5 + len);
    bytes.extend_from_slice(&hdr);
    let mut body = vec![0u8; len];
    stream.read_exact(&mut body)?;
    bytes.extend_from_slice(&body);
    Ok((rec_type, bytes))
}

fn verify_server_digest(
    secret: &[u8; 16],
    client_digest: &[u8; 32],
    packet_zeroed: &[u8],
    expected: &[u8; 32],
) -> bool {
    let mut data = Vec::with_capacity(32 + packet_zeroed.len());
    data.extend_from_slice(client_digest);
    data.extend_from_slice(packet_zeroed);
    let computed = hmac_sha256(secret, &data);
    computed == *expected
}

/// 完成 FakeTLS 伪装握手：发送 ClientHello，读取 ServerHello / CCS / ApplicationData
/// 并校验服务端摘要。成功后流上后续记录均为 TLS Application Data 封装。
pub fn fake_tls_handshake(stream: &mut TcpStream, secret: &[u8; 16], domain: &str, timeout: Duration) -> io::Result<()> {
    stream.set_read_timeout(Some(timeout))?;
    stream.set_write_timeout(Some(timeout))?;
    let (hello, client_digest) = build_fake_tls_client_hello(secret, domain);
    stream.write_all(&hello)?;
    stream.flush()?;

    let (t1, b1) = read_tls_record(stream)?;
    if t1 != 0x16 {
        return Err(io::Error::new(io::ErrorKind::InvalidData, format!("FakeTLS：期望 ServerHello 握手记录，实际 0x{t1:02x}")));
    }
    let (t2, b2) = read_tls_record(stream)?;
    if t2 != 0x14 {
        return Err(io::Error::new(io::ErrorKind::InvalidData, format!("FakeTLS：期望 ChangeCipherSpec，实际 0x{t2:02x}")));
    }
    let (t3, b3) = read_tls_record(stream)?;
    if t3 != 0x17 {
        return Err(io::Error::new(io::ErrorKind::InvalidData, format!("FakeTLS：期望 ApplicationData，实际 0x{t3:02x}")));
    }
    let mut packet = Vec::with_capacity(b1.len() + b2.len() + b3.len());
    packet.extend_from_slice(&b1);
    packet.extend_from_slice(&b2);
    packet.extend_from_slice(&b3);
    const SERVER_DIGEST_OFFSET: usize = 11;
    if packet.len() < SERVER_DIGEST_OFFSET + 32 {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "FakeTLS：ServerHello 过短"));
    }
    let mut expected = [0u8; 32];
    expected.copy_from_slice(&packet[SERVER_DIGEST_OFFSET..SERVER_DIGEST_OFFSET + 32]);
    packet[SERVER_DIGEST_OFFSET..SERVER_DIGEST_OFFSET + 32].fill(0);
    if !verify_server_digest(secret, &client_digest, &packet, &expected) {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "FakeTLS：服务端摘要校验失败，密钥或域名可能不正确"));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_proxy_secrets() {
        let plain = ProxyConfig::parse("1.2.3.4", 443, "00112233445566778899aabbccddeeff").unwrap();
        assert!(matches!(plain.kind, ProxyKind::Plain(_)));
        let dd = ProxyConfig::parse("proxy.example", 443, "dd00112233445566778899aabbccddeeff").unwrap();
        assert!(matches!(dd.kind, ProxyKind::Padded(_)));
        let dom = "example.com";
        let mut secret = String::from("ee00112233445566778899aabbccddeeff");
        for b in dom.as_bytes() { secret.push_str(&format!("{b:02x}")); }
        let ee = ProxyConfig::parse("proxy.example", 443, &secret).unwrap();
        match ee.kind { ProxyKind::FakeTls { domain, .. } => assert_eq!(domain, dom), _ => panic!("应为 FakeTls") }
        assert!(ProxyConfig::parse("x", 443, "zz").is_err());
    }

    #[test]
    fn client_hello_has_expected_shape() {
        let secret = [3u8; 16];
        let (rec, digest) = build_fake_tls_client_hello(&secret, "example.com");
        assert_eq!(rec[0], 0x16);
        assert_eq!(u16::from_be_bytes([rec[3], rec[4]]) as usize + 5, rec.len());
        assert_eq!(rec.len(), 517);
        assert_eq!(&rec[11..43], &digest[..]);
    }
}
