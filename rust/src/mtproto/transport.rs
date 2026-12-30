//! MTProto TCP Full 传输层。
//!
//! 帧格式：4 字节长度（含自身 4 字节 + seq 4 字节 + payload + crc 4 字节）
//! + 4 字节发送序号 + payload + 4 字节 CRC32。

use std::io::{self, Read, Write};
use std::net::{SocketAddr, TcpStream, ToSocketAddrs};
use std::time::Duration;

pub fn crc32(data: &[u8]) -> u32 {
    let mut crc = 0xffff_ffffu32;
    for &b in data {
        crc ^= b as u32;
        for _ in 0..8 {
            let mask = (crc & 1).wrapping_neg();
            crc = (crc >> 1) ^ (0xedb8_8320 & mask);
        }
    }
    !crc
}

pub fn pack_full(payload: &[u8], seq: i32) -> Vec<u8> {
    assert_eq!(payload.len() % 4, 0, "MTProto payload 必须 4 字节对齐");
    let len = payload.len() + 12;
    let mut out = Vec::with_capacity(len);
    out.extend_from_slice(&(len as i32).to_le_bytes());
    out.extend_from_slice(&seq.to_le_bytes());
    out.extend_from_slice(payload);
    let crc = crc32(&out);
    out.extend_from_slice(&crc.to_le_bytes());
    out
}

/// 解包一个完整 Full 传输帧，返回 payload。`data` 必须正好是一帧。
pub fn unpack_full(data: &[u8], expected_seq: i32) -> Result<Vec<u8>, String> {
    if data.len() < 12 {
        return Err("Full 传输帧过短".into());
    }
    let len = i32::from_le_bytes([data[0], data[1], data[2], data[3]]);
    if len < 12 || len as usize != data.len() {
        return Err(format!("Full 传输帧长度非法：{len}，实际 {}", data.len()));
    }
    let seq = i32::from_le_bytes([data[4], data[5], data[6], data[7]]);
    if seq != expected_seq {
        return Err(format!("Full 传输序号不匹配：期望 {expected_seq}，实际 {seq}"));
    }
    let body_end = data.len() - 4;
    let got_crc = u32::from_le_bytes([
        data[body_end],
        data[body_end + 1],
        data[body_end + 2],
        data[body_end + 3],
    ]);
    let want_crc = crc32(&data[..body_end]);
    if got_crc != want_crc {
        return Err(format!("Full 传输 CRC 不匹配：期望 {want_crc:#010x}，实际 {got_crc:#010x}"));
    }
    Ok(data[8..body_end].to_vec())
}

pub struct FullTransport {
    stream: TcpStream,
    send_seq: i32,
    recv_seq: i32,
}

impl FullTransport {
    pub fn connect<A: ToSocketAddrs>(addr: A, timeout: Duration) -> io::Result<Self> {
        let stream = TcpStream::connect_timeout(&addr.to_socket_addrs()?.next().ok_or_else(|| {
            io::Error::new(io::ErrorKind::InvalidInput, "无法解析地址")
        })?, timeout)?;
        stream.set_nodelay(true)?;
        stream.set_read_timeout(Some(timeout))?;
        stream.set_write_timeout(Some(timeout))?;
        Ok(Self {
            stream,
            send_seq: 0,
            recv_seq: 0,
        })
    }

    pub fn send_payload(&mut self, payload: &[u8]) -> io::Result<()> {
        let packet = pack_full(payload, self.send_seq);
        self.stream.write_all(&packet)?;
        self.stream.flush()?;
        self.send_seq = self.send_seq.wrapping_add(1);
        Ok(())
    }

    pub fn recv_payload(&mut self) -> io::Result<Vec<u8>> {
        let mut len_buf = [0u8; 4];
        self.stream.read_exact(&mut len_buf)?;
        let len = i32::from_le_bytes(len_buf);
        if len < 12 || len > 16 * 1024 * 1024 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                format!("Full 传输帧长度非法：{len}"),
            ));
        }
        let mut frame = vec![0u8; len as usize];
        frame[..4].copy_from_slice(&len_buf);
        self.stream.read_exact(&mut frame[4..])?;
        let payload = unpack_full(&frame, self.recv_seq)
            .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
        self.recv_seq = self.recv_seq.wrapping_add(1);
        Ok(payload)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn full_transport_vectors_match_reference() {
        let empty = pack_full(&[], 0);
        assert_eq!(
            empty,
            vec![12, 0, 0, 0, 0, 0, 0, 0, 38, 202, 141, 50]
        );
        let payload: Vec<u8> = (0..128).map(|x| x as u8).collect();
        let packed = pack_full(&payload, 0);
        assert_eq!(&packed[..4], &[140, 0, 0, 0]);
        assert_eq!(&packed[4..8], &[0, 0, 0, 0]);
        assert_eq!(&packed[8..136], &payload[..]);
        assert_eq!(&packed[136..], &[134, 115, 149, 55]);
        assert_eq!(unpack_full(&packed, 0).unwrap(), payload);

        let packed2 = pack_full(&payload, 1);
        assert_eq!(&packed2[4..8], &[1, 0, 0, 0]);
        assert_eq!(&packed2[136..], &[150, 9, 240, 74]);
    }

    #[test]
    fn crc32_standard_vector() {
        assert_eq!(crc32(b"123456789"), 0xcbf43926);
    }
}

// ── Obfuscated Intermediate 传输（穿透运营商对明文 MTProto 的阻断） ──

struct AesCtr {
    aes: super::crypto::Aes256,
    counter: [u8; 16],
    stream: [u8; 16],
    pos: usize,
}

impl AesCtr {
    fn new(key: &[u8], iv: &[u8]) -> Self {
        let mut k = [0u8; 32];
        k.copy_from_slice(key);
        let mut c = [0u8; 16];
        c.copy_from_slice(iv);
        Self {
            aes: super::crypto::Aes256::new(&k),
            counter: c,
            stream: [0u8; 16],
            pos: 16,
        }
    }

    fn apply(&mut self, data: &mut [u8]) {
        for b in data.iter_mut() {
            if self.pos == 16 {
                self.stream = self.counter;
                self.aes.encrypt_block(&mut self.stream);
                // 128 位大端计数器加一
                for i in (0..16).rev() {
                    let (v, carry) = self.counter[i].overflowing_add(1);
                    self.counter[i] = v;
                    if !carry {
                        break;
                    }
                }
                self.pos = 0;
            }
            *b ^= self.stream[self.pos];
            self.pos += 1;
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Framing {
    Intermediate,
    Padded,
    Abridged,
}

/// 生成 obfuscated2 初始化头并返回推进过 64 字节的加/解密器。
/// `secret` 存在时会按 MTProxy 规则把原始 key 与 secret 做 SHA-256；`dc_id`
/// 会写入偏移 60..62（仅 MTProxy 需要）。
fn build_obfuscated_init(
    tag: u8,
    dc_id: Option<i32>,
    secret: Option<&[u8; 16]>,
) -> ([u8; 64], AesCtr, AesCtr) {
    let mut init = [0u8; 64];
    loop {
        init.copy_from_slice(&super::crypto::random_bytes(64));
        let first = u32::from_le_bytes([init[0], init[1], init[2], init[3]]);
        let second = u32::from_le_bytes([init[4], init[5], init[6], init[7]]);
        let forbidden = matches!(
            first,
            0x44414548 | 0x54534f50 | 0x20544547 | 0x4954504f | 0xdddddddd | 0xeeeeeeee | 0x02010316
        ) || init[0] == 0xef
            || second == 0;
        if !forbidden {
            break;
        }
    }
    init[56..60].copy_from_slice(&[tag; 4]);
    if let Some(dc) = dc_id {
        let b = (dc as i16).to_le_bytes();
        init[60] = b[0];
        init[61] = b[1];
    }
    let tx_raw: [u8; 32] = init[8..40].try_into().unwrap();
    let tx_iv: [u8; 16] = init[40..56].try_into().unwrap();
    let mut rev48 = init[8..56].to_vec();
    rev48.reverse();
    let rx_raw: [u8; 32] = rev48[0..32].try_into().unwrap();
    let rx_iv: [u8; 16] = rev48[32..48].try_into().unwrap();
    let (tx_key, rx_key) = if let Some(s) = secret {
        (
            super::crypto::sha256_many(&[&tx_raw, &s[..]]),
            super::crypto::sha256_many(&[&rx_raw, &s[..]]),
        )
    } else {
        (tx_raw, rx_raw)
    };
    let mut tx = AesCtr::new(&tx_key, &tx_iv);
    let rx = AesCtr::new(&rx_key, &rx_iv);
    // 仅发送前 56 字节明文，末尾 8 字节（协议标签 + DC ID）用已推进 64 字节的
    // 密钥流加密；同时让 tx 状态与线上字节数对齐。
    let mut encrypted_head = init;
    tx.apply(&mut encrypted_head);
    let mut head = init;
    head[56..64].copy_from_slice(&encrypted_head[56..64]);
    (head, tx, rx)
}

fn wrap_tls_application(data: &[u8], out: &mut Vec<u8>) {
    for chunk in data.chunks(16384) {
        out.push(0x17);
        out.extend_from_slice(&[0x03, 0x03]);
        out.extend_from_slice(&(chunk.len() as u16).to_be_bytes());
        out.extend_from_slice(chunk);
    }
}

/// 去掉 Padded Intermediate 的 0..15 字节尾部随机填充。
/// MTProto 2.0 加密消息线上长度总是 16k + 8（24 字节头 + 16 字节对齐明文），
/// 因此可由 `(len % 16 + 8) % 16` 还原填充长度；明文 DH 帧（auth_key_id=0）
/// 不做剥离，交给上层按内部长度字段解析。
fn strip_proxy_padding(frame: Vec<u8>) -> Vec<u8> {
    if frame.len() >= 24 && frame[..8] != [0u8; 8] {
        let pad = (frame.len() % 16 + 8) % 16;
        if pad > 0 && frame.len() > pad {
            return frame[..frame.len() - pad].to_vec();
        }
    }
    frame
}

pub struct ObfuscatedIntermediate {
    stream: TcpStream,
    tx: AesCtr,
    rx: AesCtr,
    framing: Framing,
    is_tls: bool,
    /// FakeTLS 下尚未凑齐整条 TLS 记录的原始字节。
    rx_wire: Vec<u8>,
    /// 已解密、尚未被拆成 MTProto 帧的字节流。
    rx_plain: Vec<u8>,
}

impl ObfuscatedIntermediate {
    fn connect_tcp<A: ToSocketAddrs>(addr: A, timeout: Duration) -> io::Result<TcpStream> {
        let stream = TcpStream::connect_timeout(
            &addr.to_socket_addrs()?.next().ok_or_else(|| {
                io::Error::new(io::ErrorKind::InvalidInput, "无法解析地址")
            })?,
            timeout,
        )?;
        stream.set_nodelay(true)?;
        stream.set_read_timeout(Some(timeout))?;
        stream.set_write_timeout(Some(timeout))?;
        Ok(stream)
    }

    pub fn connect<A: ToSocketAddrs>(addr: A, timeout: Duration) -> io::Result<Self> {
        let mut stream = Self::connect_tcp(addr, timeout)?;
        let (head, tx, rx) = build_obfuscated_init(0xee, None, None);
        stream.write_all(&head)?;
        stream.flush()?;
        Ok(Self {
            stream,
            tx,
            rx,
            framing: Framing::Intermediate,
            is_tls: false,
            rx_wire: Vec::new(),
            rx_plain: Vec::new(),
        })
    }

    /// 直接连接一个已经解析好的 SocketAddr，避免在连接竞争路径里反复做 DNS 解析。
    pub fn connect_socket(addr: SocketAddr, timeout: Duration) -> io::Result<Self> {
        let mut stream = TcpStream::connect_timeout(&addr, timeout)?;
        stream.set_nodelay(true)?;
        stream.set_read_timeout(Some(timeout))?;
        stream.set_write_timeout(Some(timeout))?;
        let (head, tx, rx) = build_obfuscated_init(0xee, None, None);
        stream.write_all(&head)?;
        stream.flush()?;
        Ok(Self {
            stream,
            tx,
            rx,
            framing: Framing::Intermediate,
            is_tls: false,
            rx_wire: Vec::new(),
            rx_plain: Vec::new(),
        })
    }

    /// 通过 MTProxy 连接目标 DC，支持普通密钥、`dd` 密钥与 `ee` FakeTLS 密钥。
    pub fn connect_proxied(cfg: &super::proxy::ProxyConfig, dc_id: i32, timeout: Duration) -> io::Result<Self> {
        use super::proxy::ProxyKind;
        let mut stream = Self::connect_tcp((cfg.host.as_str(), cfg.port), timeout)?;
        let (head, tx, rx, framing, is_tls) = match &cfg.kind {
            ProxyKind::Plain(key) => {
                let (head, tx, rx) = build_obfuscated_init(0xef, Some(dc_id), Some(key));
                (head, tx, rx, Framing::Abridged, false)
            }
            ProxyKind::Padded(key) => {
                let (head, tx, rx) = build_obfuscated_init(0xdd, Some(dc_id), Some(key));
                (head, tx, rx, Framing::Padded, false)
            }
            ProxyKind::FakeTls { secret, domain } => {
                super::proxy::fake_tls_handshake(&mut stream, secret, domain, timeout)?;
                let (head, tx, rx) = build_obfuscated_init(0xdd, Some(dc_id), Some(secret));
                let mut first = Vec::with_capacity(6 + 5 + head.len());
                // 真实 MTProxy FakeTLS 服务端要求首个应用数据前有一次一次性 CCS 伪装。
                first.extend_from_slice(&[0x14, 0x03, 0x03, 0x00, 0x01, 0x01]);
                wrap_tls_application(&head, &mut first);
                stream.write_all(&first)?;
                stream.flush()?;
                (head, tx, rx, Framing::Padded, true)
            }
        };
        if !is_tls {
            stream.write_all(&head)?;
            stream.flush()?;
        }
        Ok(Self {
            stream,
            tx,
            rx,
            framing,
            is_tls,
            rx_wire: Vec::new(),
            rx_plain: Vec::new(),
        })
    }

    pub fn send_payload(&mut self, payload: &[u8]) -> io::Result<()> {
        if payload.len() % 4 != 0 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "MTProto payload 必须 4 字节对齐",
            ));
        }
        let mut frame = match self.framing {
            Framing::Intermediate => {
                let mut v = Vec::with_capacity(4 + payload.len());
                v.extend_from_slice(&(payload.len() as i32).to_le_bytes());
                v.extend_from_slice(payload);
                v
            }
            Framing::Padded => {
                let pad_len = (super::crypto::random_bytes(1)[0] & 0x0f) as usize;
                let total = payload.len() + pad_len;
                let mut v = Vec::with_capacity(4 + total);
                v.extend_from_slice(&(total as i32).to_le_bytes());
                v.extend_from_slice(payload);
                v.extend_from_slice(&super::crypto::random_bytes(pad_len));
                v
            }
            Framing::Abridged => {
                let words = payload.len() / 4;
                let mut v = Vec::with_capacity(4 + payload.len());
                if words < 0x7f {
                    v.push(words as u8);
                } else {
                    v.push(0x7f);
                    v.push((words & 0xff) as u8);
                    v.push(((words >> 8) & 0xff) as u8);
                    v.push(((words >> 16) & 0xff) as u8);
                }
                v.extend_from_slice(payload);
                v
            }
        };
        self.tx.apply(&mut frame);
        if self.is_tls {
            let mut wire = Vec::with_capacity(frame.len() + 64);
            wrap_tls_application(&frame, &mut wire);
            self.stream.write_all(&wire)?;
        } else {
            self.stream.write_all(&frame)?;
        }
        self.stream.flush()?;
        Ok(())
    }

    fn try_take_frame(&mut self) -> io::Result<Option<Vec<u8>>> {
        match self.framing {
            Framing::Intermediate | Framing::Padded => {
                if self.rx_plain.len() < 4 {
                    return Ok(None);
                }
                let len = i32::from_le_bytes([
                    self.rx_plain[0],
                    self.rx_plain[1],
                    self.rx_plain[2],
                    self.rx_plain[3],
                ]);
                if len < 0 || len as usize > 16 * 1024 * 1024 {
                    return Err(io::Error::new(
                        io::ErrorKind::InvalidData,
                        format!("Intermediate 帧长度非法：{len}"),
                    ));
                }
                let total = 4 + len as usize;
                if self.rx_plain.len() < total {
                    return Ok(None);
                }
                let payload = self.rx_plain[4..total].to_vec();
                self.rx_plain.drain(..total);
                let payload = if self.framing == Framing::Padded {
                    strip_proxy_padding(payload)
                } else {
                    payload
                };
                Ok(Some(payload))
            }
            Framing::Abridged => {
                if self.rx_plain.is_empty() {
                    return Ok(None);
                }
                let h = self.rx_plain[0];
                let (words, header_len) = if h < 0x7f {
                    (h as usize, 1usize)
                } else {
                    if self.rx_plain.len() < 4 {
                        return Ok(None);
                    }
                    (
                        self.rx_plain[1] as usize
                            | (self.rx_plain[2] as usize) << 8
                            | (self.rx_plain[3] as usize) << 16,
                        4usize,
                    )
                };
                let len = words * 4;
                if len > 16 * 1024 * 1024 {
                    return Err(io::Error::new(io::ErrorKind::InvalidData, "Abridged 帧长度非法"));
                }
                let total = header_len + len;
                if self.rx_plain.len() < total {
                    return Ok(None);
                }
                let payload = self.rx_plain[header_len..total].to_vec();
                self.rx_plain.drain(..total);
                Ok(Some(payload))
            }
        }
    }

    fn drain_tls_records(&mut self) -> io::Result<()> {
        loop {
            if self.rx_wire.len() < 5 {
                return Ok(());
            }
            let rec_type = self.rx_wire[0];
            let len = u16::from_be_bytes([self.rx_wire[3], self.rx_wire[4]]) as usize;
            if len > 16384 + 2048 {
                return Err(io::Error::new(io::ErrorKind::InvalidData, format!("FakeTLS 记录长度非法：{len}")));
            }
            if self.rx_wire.len() < 5 + len {
                return Ok(());
            }
            if rec_type != 0x17 && rec_type != 0x14 {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidData,
                    format!("FakeTLS：数据流中出现意外的 TLS 记录类型 0x{rec_type:02x}"),
                ));
            }
            let mut payload = self.rx_wire[5..5 + len].to_vec();
            self.rx_wire.drain(..5 + len);
            self.rx.apply(&mut payload);
            self.rx_plain.extend_from_slice(&payload);
        }
    }

    pub fn recv_payload(&mut self) -> io::Result<Vec<u8>> {
        self.recv_payload_timeout(None)?
            .ok_or_else(|| io::Error::new(io::ErrorKind::UnexpectedEof, "连接已关闭"))
    }

    /// 读取一条帧；超时返回 Ok(None)。使用持久缓冲区保存半截帧与半截 TLS 记录，
    /// 因此超时不会破坏后续流状态。
    pub fn recv_payload_timeout(&mut self, timeout: Option<Duration>) -> io::Result<Option<Vec<u8>>> {
        self.stream.set_read_timeout(timeout)?;
        loop {
            if let Some(p) = self.try_take_frame()? {
                return Ok(Some(p));
            }
            if self.is_tls {
                self.drain_tls_records()?;
                if let Some(p) = self.try_take_frame()? {
                    return Ok(Some(p));
                }
            }
            let mut tmp = [0u8; 16384];
            match self.stream.read(&mut tmp) {
                Ok(0) => {
                    return Err(io::Error::new(io::ErrorKind::UnexpectedEof, "连接已关闭"));
                }
                Ok(n) => {
                    if self.is_tls {
                        self.rx_wire.extend_from_slice(&tmp[..n]);
                    } else {
                        let mut chunk = tmp[..n].to_vec();
                        self.rx.apply(&mut chunk);
                        self.rx_plain.extend_from_slice(&chunk);
                    }
                }
                Err(e) if matches!(e.kind(), io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut) => {
                    return Ok(None);
                }
                Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
                Err(e) => return Err(e),
            }
        }
    }
}

#[cfg(test)]
mod ctr_tests {
    use super::*;

    #[test]
    fn aes_ctr_roundtrip() {
        let key = [7u8; 32];
        let iv = [9u8; 16];
        let mut a = AesCtr::new(&key, &iv);
        let mut b = AesCtr::new(&key, &iv);
        let orig: Vec<u8> = (0..100).map(|i| i as u8).collect();
        let mut data = orig.clone();
        a.apply(&mut data);
        assert_ne!(data, orig);
        b.apply(&mut data);
        assert_eq!(data, orig);
    }

    #[test]
    fn aes_ctr_stream_survives_partial_chunk_boundaries() {
        let key = [7u8; 32];
        let iv = [9u8; 16];
        let orig: Vec<u8> = (0..44).map(|i| i as u8).collect();
        let mut one_shot = orig.clone();
        AesCtr::new(&key, &iv).apply(&mut one_shot);
        let mut chunked = orig.clone();
        let mut c = AesCtr::new(&key, &iv);
        let mut off = 0;
        for len in [4usize, 40, 4, 16, 28] {
            let end = (off + len).min(chunked.len());
            c.apply(&mut chunked[off..end]);
            off = end;
            if off == chunked.len() {
                break;
            }
        }
        assert_eq!(chunked, one_shot);
    }
}
