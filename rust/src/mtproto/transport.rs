//! MTProto TCP Full 传输层。
//!
//! 帧格式：4 字节长度（含自身 4 字节 + seq 4 字节 + payload + crc 4 字节）
//! + 4 字节发送序号 + payload + 4 字节 CRC32。

use std::io::{self, Read, Write};
use std::net::{TcpStream, ToSocketAddrs};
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
        }
    }

    fn apply(&mut self, data: &mut [u8]) {
        let mut off = 0;
        while off < data.len() {
            let mut block = self.counter;
            self.aes.encrypt_block(&mut block);
            let n = (data.len() - off).min(16);
            for i in 0..n {
                data[off + i] ^= block[i];
            }
            off += n;
            // 128 位大端计数器加一
            for i in (0..16).rev() {
                let (v, carry) = self.counter[i].overflowing_add(1);
                self.counter[i] = v;
                if !carry {
                    break;
                }
            }
        }
    }
}

pub struct ObfuscatedIntermediate {
    stream: TcpStream,
    tx: AesCtr,
    rx: AesCtr,
}

impl ObfuscatedIntermediate {
    pub fn connect<A: ToSocketAddrs>(addr: A, timeout: Duration) -> io::Result<Self> {
        let stream = TcpStream::connect_timeout(
            &addr.to_socket_addrs()?.next().ok_or_else(|| {
                io::Error::new(io::ErrorKind::InvalidInput, "无法解析地址")
            })?,
            timeout,
        )?;
        stream.set_nodelay(true)?;
        stream.set_read_timeout(Some(timeout))?;
        stream.set_write_timeout(Some(timeout))?;
        let mut init = [0u8; 64];
        loop {
            init.copy_from_slice(&super::crypto::random_bytes(64));
            let first = u32::from_le_bytes([init[0], init[1], init[2], init[3]]);
            let forbidden = matches!(
                first,
                0x44414548 | 0x54534f50 | 0x20544547 | 0x4954504f | 0xdddddddd | 0xeeeeeeee
            ) || init[4..8] == [0, 0, 0, 0] || init[0] == 0xef;
            if !forbidden {
                break;
            }
        }
        // Obfuscated Intermediate 标签
        init[56..60].copy_from_slice(&0xeeeeeeeeu32.to_le_bytes());
        let mut tx = AesCtr::new(&init[8..40], &init[40..56]);
        let mut init_rev = init;
        init_rev.reverse();
        let rx = AesCtr::new(&init_rev[8..40], &init_rev[40..56]);
        // 仅加密末尾 8 字节，同时把 tx 流推进 64 字节
        let mut encrypted_head = init;
        tx.apply(&mut encrypted_head);
        let mut head = [0u8; 64];
        head[..56].copy_from_slice(&init[..56]);
        head[56..].copy_from_slice(&encrypted_head[56..]);

        let mut s = Self { stream, tx, rx };
        s.stream.write_all(&head)?;
        s.stream.flush()?;
        Ok(s)
    }

    pub fn send_payload(&mut self, payload: &[u8]) -> io::Result<()> {
        if payload.len() % 4 != 0 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "MTProto payload 必须 4 字节对齐",
            ));
        }
        let mut frame = Vec::with_capacity(4 + payload.len());
        frame.extend_from_slice(&(payload.len() as i32).to_le_bytes());
        frame.extend_from_slice(payload);
        self.tx.apply(&mut frame);
        self.stream.write_all(&frame)?;
        self.stream.flush()?;
        Ok(())
    }

    pub fn recv_payload(&mut self) -> io::Result<Vec<u8>> {
        self.recv_payload_timeout(None)?
            .ok_or_else(|| io::Error::new(io::ErrorKind::UnexpectedEof, "连接已关闭"))
    }

    /// 读取一条帧；超时返回 Ok(None)。部分帧读超时可能破坏流状态，调用方应关闭重连。
    pub fn recv_payload_timeout(&mut self, timeout: Option<Duration>) -> io::Result<Option<Vec<u8>>> {
        self.stream.set_read_timeout(timeout)?;
        let mut len_buf = [0u8; 4];
        match self.stream.read_exact(&mut len_buf) {
            Ok(()) => {}
            Err(e) if matches!(e.kind(), io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut) => {
                return Ok(None);
            }
            Err(e) => return Err(e),
        }
        self.rx.apply(&mut len_buf);
        let len = i32::from_le_bytes(len_buf);
        if len < 0 || len > 16 * 1024 * 1024 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                format!("Intermediate 帧长度非法：{len}"),
            ));
        }
        let mut payload = vec![0u8; len as usize];
        self.stream.read_exact(&mut payload)?;
        self.rx.apply(&mut payload);
        Ok(Some(payload))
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
}
