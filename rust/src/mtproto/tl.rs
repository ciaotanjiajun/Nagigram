//! 轻量 TL 编解码器，仅覆盖自研 MTProto 当前需要的对象与原始字节。

#[derive(Default)]
pub struct TlWriter {
    pub buf: Vec<u8>,
}

impl TlWriter {
    pub fn new() -> Self {
        Self { buf: Vec::new() }
    }

    pub fn write_u32(&mut self, v: u32) {
        self.buf.extend_from_slice(&v.to_le_bytes());
    }

    pub fn write_i32(&mut self, v: i32) {
        self.buf.extend_from_slice(&v.to_le_bytes());
    }

    pub fn write_i64(&mut self, v: i64) {
        self.buf.extend_from_slice(&v.to_le_bytes());
    }

    pub fn write_raw(&mut self, bytes: &[u8]) {
        self.buf.extend_from_slice(bytes);
    }

    pub fn write_int128(&mut self, bytes: &[u8; 16]) {
        self.buf.extend_from_slice(bytes);
    }

    pub fn write_int256(&mut self, bytes: &[u8; 32]) {
        self.buf.extend_from_slice(bytes);
    }

    /// TL `string` / `bytes` 序列化（1/4 字节长度 + 4 字节对齐）。
    pub fn write_bytes(&mut self, bytes: &[u8]) {
        let len = bytes.len();
        let prefix = if len <= 253 {
            1
        } else {
            4
        };
        if len <= 253 {
            self.buf.push(len as u8);
        } else {
            self.buf.push(254);
            self.buf.push((len & 0xff) as u8);
            self.buf.push(((len >> 8) & 0xff) as u8);
            self.buf.push(((len >> 16) & 0xff) as u8);
        }
        self.buf.extend_from_slice(bytes);
        let pad = (4 - ((prefix + len) % 4)) % 4;
        self.buf.extend(std::iter::repeat(0u8).take(pad));
    }

    pub fn into_bytes(self) -> Vec<u8> {
        self.buf
    }
}

pub struct TlReader<'a> {
    data: &'a [u8],
    pos: usize,
}

impl<'a> TlReader<'a> {
    pub fn new(data: &'a [u8]) -> Self {
        Self { data, pos: 0 }
    }

    pub fn position(&self) -> usize {
        self.pos
    }

    pub fn remaining(&self) -> &'a [u8] {
        &self.data[self.pos..]
    }

    pub fn read_exact(&mut self, n: usize) -> Result<&'a [u8], String> {
        if self.pos + n > self.data.len() {
            return Err(format!(
                "TL 数据不足：需要 {} 字节，当前 offset {}，总长 {}",
                n,
                self.pos,
                self.data.len()
            ));
        }
        let out = &self.data[self.pos..self.pos + n];
        self.pos += n;
        Ok(out)
    }

    pub fn read_u32(&mut self) -> Result<u32, String> {
        let b = self.read_exact(4)?;
        Ok(u32::from_le_bytes([b[0], b[1], b[2], b[3]]))
    }

    pub fn read_i32(&mut self) -> Result<i32, String> {
        let b = self.read_exact(4)?;
        Ok(i32::from_le_bytes([b[0], b[1], b[2], b[3]]))
    }

    pub fn read_i64(&mut self) -> Result<i64, String> {
        let b = self.read_exact(8)?;
        let mut arr = [0u8; 8];
        arr.copy_from_slice(b);
        Ok(i64::from_le_bytes(arr))
    }

    pub fn read_int128(&mut self) -> Result<[u8; 16], String> {
        let b = self.read_exact(16)?;
        let mut out = [0u8; 16];
        out.copy_from_slice(b);
        Ok(out)
    }

    pub fn read_int256(&mut self) -> Result<[u8; 32], String> {
        let b = self.read_exact(32)?;
        let mut out = [0u8; 32];
        out.copy_from_slice(b);
        Ok(out)
    }

    pub fn read_bytes(&mut self) -> Result<Vec<u8>, String> {
        let start = self.pos;
        let first = self.read_exact(1)?[0];
        let len = if first < 254 {
            first as usize
        } else if first == 254 {
            let b = self.read_exact(3)?;
            (b[0] as usize) | ((b[1] as usize) << 8) | ((b[2] as usize) << 16)
        } else {
            return Err("TL bytes 长度前缀非法".into());
        };
        let data = self.read_exact(len)?.to_vec();
        let used = self.pos - start;
        let pad = (4 - (used % 4)) % 4;
        if pad > 0 {
            self.read_exact(pad)?;
        }
        Ok(data)
    }

    pub fn read_vec_i64(&mut self) -> Result<Vec<i64>, String> {
        let ctor = self.read_u32()?;
        if ctor != 0x1cb5c415 {
            return Err(format!("TL vector 构造器不匹配：{ctor:#010x}"));
        }
        let count = self.read_i32()?;
        if count < 0 || count > 10000 {
            return Err("TL vector 长度非法".into());
        }
        let mut out = Vec::with_capacity(count as usize);
        for _ in 0..count {
            out.push(self.read_i64()?);
        }
        Ok(out)
    }
}
