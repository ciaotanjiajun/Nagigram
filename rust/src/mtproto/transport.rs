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
