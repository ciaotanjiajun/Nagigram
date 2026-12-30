//! 自研 MTProto 2.0 所需的基础密码学原语（零第三方 crate）。
//!
//! 仅实现 Telegram 协议用到的算法：
//! - SHA-1 / SHA-256（标准实现）
//! - AES-256 与 IGE 模式
//! - 大整数模幂（Montgomery 乘法），用于 RSA 与 DH
//! - RSA 填充加密（MTProto auth key 交换专用）
//! - Pollard-Brent 因数分解（分解服务器下发的 64 位 pq）

use std::sync::atomic::{AtomicU64, Ordering};

// ---------------------------------------------------------------------------
// SHA-1
// ---------------------------------------------------------------------------

pub struct Sha1 {
    h: [u32; 5],
    buf: [u8; 64],
    len: usize,
    total: u64,
}

impl Sha1 {
    pub fn new() -> Self {
        Self {
            h: [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0],
            buf: [0; 64],
            len: 0,
            total: 0,
        }
    }

    pub fn update(&mut self, mut data: &[u8]) {
        self.total += data.len() as u64;
        if self.len > 0 {
            let take = (64 - self.len).min(data.len());
            self.buf[self.len..self.len + take].copy_from_slice(&data[..take]);
            self.len += take;
            data = &data[take..];
            if self.len == 64 {
                let block = self.buf;
                self.compress(&block);
                self.len = 0;
            }
        }
        while data.len() >= 64 {
            let mut block = [0u8; 64];
            block.copy_from_slice(&data[..64]);
            self.compress(&block);
            data = &data[64..];
        }
        if !data.is_empty() {
            self.buf[..data.len()].copy_from_slice(data);
            self.len = data.len();
        }
    }

    fn compress(&mut self, block: &[u8; 64]) {
        let mut w = [0u32; 80];
        for i in 0..16 {
            w[i] = u32::from_be_bytes([
                block[i * 4],
                block[i * 4 + 1],
                block[i * 4 + 2],
                block[i * 4 + 3],
            ]);
        }
        for i in 16..80 {
            w[i] = (w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]).rotate_left(1);
        }
        let (mut a, mut b, mut c, mut d, mut e) =
            (self.h[0], self.h[1], self.h[2], self.h[3], self.h[4]);
        for i in 0..80 {
            let (f, k) = if i < 20 {
                ((b & c) | ((!b) & d), 0x5A827999u32)
            } else if i < 40 {
                (b ^ c ^ d, 0x6ED9EBA1u32)
            } else if i < 60 {
                ((b & c) | (b & d) | (c & d), 0x8F1BBCDCu32)
            } else {
                (b ^ c ^ d, 0xCA62C1D6u32)
            };
            let temp = a
                .rotate_left(5)
                .wrapping_add(f)
                .wrapping_add(e)
                .wrapping_add(k)
                .wrapping_add(w[i]);
            e = d;
            d = c;
            c = b.rotate_left(30);
            b = a;
            a = temp;
        }
        self.h[0] = self.h[0].wrapping_add(a);
        self.h[1] = self.h[1].wrapping_add(b);
        self.h[2] = self.h[2].wrapping_add(c);
        self.h[3] = self.h[3].wrapping_add(d);
        self.h[4] = self.h[4].wrapping_add(e);
    }

    pub fn finalize(mut self) -> [u8; 20] {
        let bit_len = self.total * 8;
        self.update(&[0x80]);
        let zeros = if self.len <= 56 { 56 - self.len } else { 120 - self.len };
        let zeros_buf = [0u8; 120];
        self.update(&zeros_buf[..zeros]);
        // update() 会修改 total，直接压缩最后一块
        self.buf[56..64].copy_from_slice(&bit_len.to_be_bytes());
        let block = self.buf;
        self.compress(&block);
        let mut out = [0u8; 20];
        for (i, word) in self.h.iter().enumerate() {
            out[i * 4..i * 4 + 4].copy_from_slice(&word.to_be_bytes());
        }
        out
    }
}

pub fn sha1(data: &[u8]) -> [u8; 20] {
    let mut h = Sha1::new();
    h.update(data);
    h.finalize()
}

pub fn sha1_many(parts: &[&[u8]]) -> [u8; 20] {
    let mut h = Sha1::new();
    for p in parts {
        h.update(p);
    }
    h.finalize()
}

// ---------------------------------------------------------------------------
// SHA-256
// ---------------------------------------------------------------------------

const K256: [u32; 64] = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4,
    0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe,
    0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f,
    0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
    0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc,
    0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
    0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116,
    0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7,
    0xc67178f2,
];

pub struct Sha256 {
    h: [u32; 8],
    buf: [u8; 64],
    len: usize,
    total: u64,
}

impl Sha256 {
    pub fn new() -> Self {
        Self {
            h: [
                0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c,
                0x1f83d9ab, 0x5be0cd19,
            ],
            buf: [0; 64],
            len: 0,
            total: 0,
        }
    }

    pub fn update(&mut self, mut data: &[u8]) {
        self.total += data.len() as u64;
        if self.len > 0 {
            let take = (64 - self.len).min(data.len());
            self.buf[self.len..self.len + take].copy_from_slice(&data[..take]);
            self.len += take;
            data = &data[take..];
            if self.len == 64 {
                let block = self.buf;
                self.compress(&block);
                self.len = 0;
            }
        }
        while data.len() >= 64 {
            let mut block = [0u8; 64];
            block.copy_from_slice(&data[..64]);
            self.compress(&block);
            data = &data[64..];
        }
        if !data.is_empty() {
            self.buf[..data.len()].copy_from_slice(data);
            self.len = data.len();
        }
    }

    fn compress(&mut self, block: &[u8; 64]) {
        let mut w = [0u32; 64];
        for i in 0..16 {
            w[i] = u32::from_be_bytes([
                block[i * 4],
                block[i * 4 + 1],
                block[i * 4 + 2],
                block[i * 4 + 3],
            ]);
        }
        for i in 16..64 {
            let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
            let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16]
                .wrapping_add(s0)
                .wrapping_add(w[i - 7])
                .wrapping_add(s1);
        }
        let [mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut h] = self.h;
        for i in 0..64 {
            let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
            let ch = (e & f) ^ ((!e) & g);
            let t1 = h
                .wrapping_add(s1)
                .wrapping_add(ch)
                .wrapping_add(K256[i])
                .wrapping_add(w[i]);
            let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
            let maj = (a & b) ^ (a & c) ^ (b & c);
            let t2 = s0.wrapping_add(maj);
            h = g;
            g = f;
            f = e;
            e = d.wrapping_add(t1);
            d = c;
            c = b;
            b = a;
            a = t1.wrapping_add(t2);
        }
        self.h[0] = self.h[0].wrapping_add(a);
        self.h[1] = self.h[1].wrapping_add(b);
        self.h[2] = self.h[2].wrapping_add(c);
        self.h[3] = self.h[3].wrapping_add(d);
        self.h[4] = self.h[4].wrapping_add(e);
        self.h[5] = self.h[5].wrapping_add(f);
        self.h[6] = self.h[6].wrapping_add(g);
        self.h[7] = self.h[7].wrapping_add(h);
    }

    pub fn finalize(mut self) -> [u8; 32] {
        let bit_len = self.total * 8;
        self.update(&[0x80]);
        let zeros = if self.len <= 56 { 56 - self.len } else { 120 - self.len };
        let zeros_buf = [0u8; 120];
        self.update(&zeros_buf[..zeros]);
        self.buf[56..64].copy_from_slice(&bit_len.to_be_bytes());
        let block = self.buf;
        self.compress(&block);
        let mut out = [0u8; 32];
        for (i, word) in self.h.iter().enumerate() {
            out[i * 4..i * 4 + 4].copy_from_slice(&word.to_be_bytes());
        }
        out
    }
}

pub fn sha256(data: &[u8]) -> [u8; 32] {
    let mut h = Sha256::new();
    h.update(data);
    h.finalize()
}

pub fn sha256_many(parts: &[&[u8]]) -> [u8; 32] {
    let mut h = Sha256::new();
    for p in parts {
        h.update(p);
    }
    h.finalize()
}

// ---------------------------------------------------------------------------
// AES-256 + IGE
// ---------------------------------------------------------------------------

const fn gf_mul(mut a: u8, mut b: u8) -> u8 {
    let mut out = 0u8;
    let mut i = 0;
    while i < 8 {
        if b & 1 != 0 {
            out ^= a;
        }
        let hi = a & 0x80;
        a <<= 1;
        if hi != 0 {
            a ^= 0x1b;
        }
        b >>= 1;
        i += 1;
    }
    out
}

const fn gf_pow(mut a: u8, mut e: u8) -> u8 {
    let mut out = 1u8;
    while e > 0 {
        if e & 1 != 0 {
            out = gf_mul(out, a);
        }
        a = gf_mul(a, a);
        e >>= 1;
    }
    out
}

const fn rotl8(x: u8, n: u32) -> u8 {
    (x << n) | (x >> (8 - n))
}

const fn make_sbox() -> [u8; 256] {
    let mut out = [0u8; 256];
    let mut i = 0usize;
    while i < 256 {
        let inv = if i == 0 { 0 } else { gf_pow(i as u8, 254) };
        out[i] = inv
            ^ rotl8(inv, 1)
            ^ rotl8(inv, 2)
            ^ rotl8(inv, 3)
            ^ rotl8(inv, 4)
            ^ 0x63;
        i += 1;
    }
    out
}

const fn make_inv_sbox(sbox: &[u8; 256]) -> [u8; 256] {
    let mut out = [0u8; 256];
    let mut i = 0usize;
    while i < 256 {
        out[sbox[i] as usize] = i as u8;
        i += 1;
    }
    out
}

const SBOX: [u8; 256] = make_sbox();
const INV_SBOX: [u8; 256] = make_inv_sbox(&SBOX);

#[derive(Clone)]
pub struct Aes256 {
    rk: [[u8; 16]; 15],
}

impl Aes256 {
    pub fn new(key: &[u8; 32]) -> Self {
        let mut w = [0u32; 60];
        for i in 0..8 {
            w[i] = u32::from_be_bytes([
                key[i * 4],
                key[i * 4 + 1],
                key[i * 4 + 2],
                key[i * 4 + 3],
            ]);
        }
        let mut rcon = 1u8;
        for i in 8..60 {
            let mut t = w[i - 1];
            if i % 8 == 0 {
                t = t.rotate_left(8);
                t = sub_word(t) ^ ((rcon as u32) << 24);
                rcon = gf_mul(rcon, 2);
            } else if i % 8 == 4 {
                t = sub_word(t);
            }
            w[i] = w[i - 8] ^ t;
        }
        let mut rk = [[0u8; 16]; 15];
        for r in 0..15 {
            for c in 0..4 {
                rk[r][c * 4..c * 4 + 4].copy_from_slice(&w[r * 4 + c].to_be_bytes());
            }
        }
        Self { rk }
    }

    pub fn encrypt_block(&self, block: &mut [u8; 16]) {
        add_round_key(block, &self.rk[0]);
        for round in 1..15 {
            sub_bytes(block);
            shift_rows(block);
            if round != 14 {
                mix_columns(block);
            }
            add_round_key(block, &self.rk[round]);
        }
    }

    pub fn decrypt_block(&self, block: &mut [u8; 16]) {
        add_round_key(block, &self.rk[14]);
        for round in (1..14).rev() {
            inv_shift_rows(block);
            inv_sub_bytes(block);
            add_round_key(block, &self.rk[round]);
            inv_mix_columns(block);
        }
        inv_shift_rows(block);
        inv_sub_bytes(block);
        add_round_key(block, &self.rk[0]);
    }
}

fn sub_word(w: u32) -> u32 {
    let b = w.to_be_bytes();
    u32::from_be_bytes([
        SBOX[b[0] as usize],
        SBOX[b[1] as usize],
        SBOX[b[2] as usize],
        SBOX[b[3] as usize],
    ])
}

fn add_round_key(state: &mut [u8; 16], key: &[u8; 16]) {
    for i in 0..16 {
        state[i] ^= key[i];
    }
}

fn sub_bytes(state: &mut [u8; 16]) {
    for b in state.iter_mut() {
        *b = SBOX[*b as usize];
    }
}

fn inv_sub_bytes(state: &mut [u8; 16]) {
    for b in state.iter_mut() {
        *b = INV_SBOX[*b as usize];
    }
}

fn shift_rows(state: &mut [u8; 16]) {
    let old = *state;
    for r in 1..4 {
        for c in 0..4 {
            state[r + 4 * c] = old[r + 4 * ((c + r) % 4)];
        }
    }
}

fn inv_shift_rows(state: &mut [u8; 16]) {
    let old = *state;
    for r in 1..4 {
        for c in 0..4 {
            state[r + 4 * c] = old[r + 4 * ((c + 4 - r) % 4)];
        }
    }
}

fn mix_columns(state: &mut [u8; 16]) {
    for c in 0..4 {
        let i = c * 4;
        let (a0, a1, a2, a3) = (state[i], state[i + 1], state[i + 2], state[i + 3]);
        state[i] = gf_mul(a0, 2) ^ gf_mul(a1, 3) ^ a2 ^ a3;
        state[i + 1] = a0 ^ gf_mul(a1, 2) ^ gf_mul(a2, 3) ^ a3;
        state[i + 2] = a0 ^ a1 ^ gf_mul(a2, 2) ^ gf_mul(a3, 3);
        state[i + 3] = gf_mul(a0, 3) ^ a1 ^ a2 ^ gf_mul(a3, 2);
    }
}

fn inv_mix_columns(state: &mut [u8; 16]) {
    for c in 0..4 {
        let i = c * 4;
        let (a0, a1, a2, a3) = (state[i], state[i + 1], state[i + 2], state[i + 3]);
        state[i] = gf_mul(a0, 14) ^ gf_mul(a1, 11) ^ gf_mul(a2, 13) ^ gf_mul(a3, 9);
        state[i + 1] = gf_mul(a0, 9) ^ gf_mul(a1, 14) ^ gf_mul(a2, 11) ^ gf_mul(a3, 13);
        state[i + 2] = gf_mul(a0, 13) ^ gf_mul(a1, 9) ^ gf_mul(a2, 14) ^ gf_mul(a3, 11);
        state[i + 3] = gf_mul(a0, 11) ^ gf_mul(a1, 13) ^ gf_mul(a2, 9) ^ gf_mul(a3, 14);
    }
}

pub fn aes_ige_encrypt(buffer: &mut [u8], key: &[u8; 32], iv: &[u8; 32]) {
    assert_eq!(buffer.len() % 16, 0);
    let aes = Aes256::new(key);
    let mut iv1 = [0u8; 16];
    let mut iv2 = [0u8; 16];
    iv1.copy_from_slice(&iv[..16]);
    iv2.copy_from_slice(&iv[16..]);
    for block in buffer.chunks_exact_mut(16) {
        let plain = {
            let mut p = [0u8; 16];
            p.copy_from_slice(block);
            p
        };
        let mut x = [0u8; 16];
        for i in 0..16 {
            x[i] = plain[i] ^ iv1[i];
        }
        aes.encrypt_block(&mut x);
        for i in 0..16 {
            block[i] = x[i] ^ iv2[i];
        }
        iv1.copy_from_slice(block);
        iv2 = plain;
    }
}

pub fn aes_ige_decrypt(buffer: &mut [u8], key: &[u8; 32], iv: &[u8; 32]) {
    assert_eq!(buffer.len() % 16, 0);
    let aes = Aes256::new(key);
    let mut iv1 = [0u8; 16];
    let mut iv2 = [0u8; 16];
    iv1.copy_from_slice(&iv[..16]);
    iv2.copy_from_slice(&iv[16..]);
    for block in buffer.chunks_exact_mut(16) {
        let cipher = {
            let mut c = [0u8; 16];
            c.copy_from_slice(block);
            c
        };
        let mut x = [0u8; 16];
        for i in 0..16 {
            x[i] = cipher[i] ^ iv2[i];
        }
        aes.decrypt_block(&mut x);
        for i in 0..16 {
            block[i] = x[i] ^ iv1[i];
        }
        iv1 = cipher;
        iv2.copy_from_slice(block);
    }
}

// ---------------------------------------------------------------------------
// 大整数
// ---------------------------------------------------------------------------

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct BigUint {
    limbs: Vec<u64>,
}

impl BigUint {
    pub fn zero() -> Self {
        Self { limbs: Vec::new() }
    }

    pub fn one() -> Self {
        Self { limbs: vec![1] }
    }

    pub fn from_u64(v: u64) -> Self {
        let mut limbs = Vec::new();
        if v != 0 {
            limbs.push(v);
        }
        Self { limbs }
    }

    pub fn from_be_bytes(bytes: &[u8]) -> Self {
        let mut start = 0;
        while start < bytes.len() && bytes[start] == 0 {
            start += 1;
        }
        let bytes = &bytes[start..];
        let mut limbs = Vec::new();
        let mut end = bytes.len();
        while end > 0 {
            let begin = end.saturating_sub(8);
            let mut chunk = [0u8; 8];
            chunk[8 - (end - begin)..].copy_from_slice(&bytes[begin..end]);
            limbs.push(u64::from_be_bytes(chunk));
            end = begin;
        }
        Self { limbs }
    }

    pub fn to_be_bytes(&self) -> Vec<u8> {
        if self.limbs.is_empty() {
            return vec![0];
        }
        let mut out = Vec::with_capacity(self.limbs.len() * 8);
        let last = self.limbs.len() - 1;
        let start = if self.limbs[last] == 0 {
            0
        } else {
            (self.limbs[last].leading_zeros() / 8) as usize
        };
        out.extend_from_slice(&self.limbs[last].to_be_bytes()[start..]);
        for limb in self.limbs[..last].iter().rev() {
            out.extend_from_slice(&limb.to_be_bytes());
        }
        out
    }

    pub fn to_be_bytes_padded(&self, len: usize) -> Vec<u8> {
        let raw = self.to_be_bytes();
        let mut out = vec![0u8; len];
        if raw.len() > len {
            out.copy_from_slice(&raw[raw.len() - len..]);
        } else {
            out[len - raw.len()..].copy_from_slice(&raw);
        }
        out
    }

    pub fn bit_len(&self) -> usize {
        match self.limbs.last() {
            Some(&top) if top != 0 => (self.limbs.len() - 1) * 64 + (64 - top.leading_zeros() as usize),
            _ => 0,
        }
    }

    pub fn is_zero(&self) -> bool {
        self.limbs.is_empty()
    }

    pub fn is_even(&self) -> bool {
        self.limbs.first().map_or(true, |v| v & 1 == 0)
    }

    fn normalize(&mut self) {
        while self.limbs.last() == Some(&0) {
            self.limbs.pop();
        }
    }

    fn limb(&self, i: usize) -> u64 {
        self.limbs.get(i).copied().unwrap_or(0)
    }

    pub fn cmp_big(&self, other: &Self) -> std::cmp::Ordering {
        if self.limbs.len() != other.limbs.len() {
            return self.limbs.len().cmp(&other.limbs.len());
        }
        for i in (0..self.limbs.len()).rev() {
            match self.limbs[i].cmp(&other.limbs[i]) {
                std::cmp::Ordering::Equal => continue,
                ord => return ord,
            }
        }
        std::cmp::Ordering::Equal
    }

    pub fn add(&self, other: &Self) -> Self {
        let n = self.limbs.len().max(other.limbs.len());
        let mut out = Vec::with_capacity(n + 1);
        let mut carry = 0u128;
        for i in 0..n {
            let s = self.limb(i) as u128 + other.limb(i) as u128 + carry;
            out.push(s as u64);
            carry = s >> 64;
        }
        if carry != 0 {
            out.push(carry as u64);
        }
        Self { limbs: out }
    }

    /// self - other，要求 self >= other
    pub fn sub(&self, other: &Self) -> Self {
        let n = self.limbs.len();
        let mut out = Vec::with_capacity(n);
        let mut borrow = 0i128;
        for i in 0..n {
            let a = self.limb(i) as i128;
            let b = other.limb(i) as i128 + borrow;
            if a >= b {
                out.push((a - b) as u64);
                borrow = 0;
            } else {
                out.push((a + (1i128 << 64) - b) as u64);
                borrow = 1;
            }
        }
        debug_assert_eq!(borrow, 0);
        let mut r = Self { limbs: out };
        r.normalize();
        r
    }

    pub fn mul(&self, other: &Self) -> Self {
        if self.is_zero() || other.is_zero() {
            return Self::zero();
        }
        let mut out = vec![0u64; self.limbs.len() + other.limbs.len()];
        for i in 0..self.limbs.len() {
            let mut carry = 0u128;
            let ai = self.limbs[i] as u128;
            for j in 0..other.limbs.len() {
                let cur = out[i + j] as u128 + ai * other.limbs[j] as u128 + carry;
                out[i + j] = cur as u64;
                carry = cur >> 64;
            }
            let mut k = i + other.limbs.len();
            while carry != 0 {
                let cur = out[k] as u128 + carry;
                out[k] = cur as u64;
                carry = cur >> 64;
                k += 1;
            }
        }
        let mut r = Self { limbs: out };
        r.normalize();
        r
    }

    /// 二进制长除法求余（非热点路径）
    pub fn rem(&self, modulus: &Self) -> Self {
        assert!(!modulus.is_zero());
        if self.cmp_big(modulus) == std::cmp::Ordering::Less {
            return self.clone();
        }
        let mut r = Self::zero();
        for bit in (0..self.bit_len()).rev() {
            r = r.add(&r);
            let limb = (bit / 64) as usize;
            let b = (self.limb(limb) >> (bit % 64)) & 1;
            if b != 0 {
                let one = Self::one();
                r = r.add(&one);
            }
            if r.cmp_big(modulus) != std::cmp::Ordering::Less {
                r = r.sub(modulus);
            }
        }
        r
    }

    pub fn pow_mod(&self, exp_be: &[u8], modulus: &Self) -> Self {
        mont_pow_mod(self, exp_be, modulus)
    }
}

fn power_of_two_mod(bits: usize, modulus: &BigUint) -> BigUint {
    let mut r = BigUint::one();
    if r.cmp_big(modulus) != std::cmp::Ordering::Less {
        r = BigUint::zero();
    }
    for _ in 0..bits {
        r = r.add(&r);
        if r.cmp_big(modulus) != std::cmp::Ordering::Less {
            r = r.sub(modulus);
        }
    }
    r
}

fn mont_mul(a: &BigUint, b: &BigUint, n: &BigUint, n0inv: u64, k: usize) -> BigUint {
    let mut t = vec![0u64; 2 * k + 2];
    // T = a * b
    for i in 0..k {
        let ai = a.limb(i);
        if ai == 0 {
            continue;
        }
        let mut carry = 0u128;
        for j in 0..k {
            let cur = t[i + j] as u128 + (ai as u128) * (b.limb(j) as u128) + carry;
            t[i + j] = cur as u64;
            carry = cur >> 64;
        }
        let mut idx = i + k;
        while carry != 0 {
            let cur = t[idx] as u128 + carry;
            t[idx] = cur as u64;
            carry = cur >> 64;
            idx += 1;
        }
    }
    // Montgomery reduction：逐 limb 消除低 k 个 limb
    for i in 0..k {
        let m = t[i].wrapping_mul(n0inv);
        if m == 0 {
            continue;
        }
        let mut carry = 0u128;
        for j in 0..k {
            let cur = t[i + j] as u128 + (m as u128) * (n.limb(j) as u128) + carry;
            t[i + j] = cur as u64;
            carry = cur >> 64;
        }
        let mut idx = i + k;
        while carry != 0 {
            let cur = t[idx] as u128 + carry;
            t[idx] = cur as u64;
            carry = cur >> 64;
            idx += 1;
        }
    }
    let mut res = BigUint {
        limbs: t[k..].to_vec(),
    };
    res.normalize();
    if res.cmp_big(n) != std::cmp::Ordering::Less {
        res = res.sub(n);
    }
    res
}

fn mont_pow_mod(base: &BigUint, exp_be: &[u8], modulus: &BigUint) -> BigUint {
    assert!(!modulus.is_zero());
    if modulus == &BigUint::one() {
        return BigUint::zero();
    }
    assert!(!modulus.is_even(), "Montgomery 仅支持奇数模数");
    let k = modulus.limbs.len();
    let n0 = modulus.limb(0);
    let mut inv = 1u64;
    for _ in 0..6 {
        inv = inv.wrapping_mul(2u64.wrapping_sub(n0.wrapping_mul(inv)));
    }
    let n0inv = inv.wrapping_neg();
    let mut base_red = base.clone();
    if base_red.cmp_big(modulus) != std::cmp::Ordering::Less {
        base_red = base_red.rem(modulus);
    }
    let r_mod = power_of_two_mod(64 * k, modulus);
    let r2 = power_of_two_mod(128 * k, modulus);
    let base_m = mont_mul(&base_red, &r2, modulus, n0inv, k);
    let mut result = r_mod;
    let mut started = false;
    for &byte in exp_be {
        for bit in (0..8).rev() {
            if started || ((byte >> bit) & 1) != 0 {
                started = true;
                result = mont_mul(&result, &result, modulus, n0inv, k);
                if ((byte >> bit) & 1) != 0 {
                    result = mont_mul(&result, &base_m, modulus, n0inv, k);
                }
            }
        }
    }
    mont_mul(&result, &BigUint::one(), modulus, n0inv, k)
}

// ---------------------------------------------------------------------------
// 因数分解：Pollard-Brent，用于 8 字节 pq
// ---------------------------------------------------------------------------

fn modpow_u128(mut n: u128, mut e: u128, m: u128) -> u128 {
    if m == 1 {
        return 0;
    }
    let mut result = 1u128;
    n %= m;
    while e > 0 {
        if e & 1 == 1 {
            result = result * n % m;
        }
        e >>= 1;
        n = n * n % m;
    }
    result
}

fn gcd_u128(mut a: u128, mut b: u128) -> u128 {
    while b != 0 {
        let r = a % b;
        a = b;
        b = r;
    }
    a
}

fn pollard_brent(pq: u64, c: u64) -> (u64, u64) {
    if pq % 2 == 0 {
        return (2, pq / 2);
    }
    let n = pq as u128;
    let c = c as u128;
    let mut y = 3 * (n / 7);
    let m = 7 * (n / 13);
    let mut g = 1u128;
    let mut r = 1u128;
    let mut q = 1u128;
    let mut x = 0u128;
    let mut ys = 0u128;
    while g == 1 {
        x = y;
        for _ in 0..r {
            y = (modpow_u128(y, 2, n) + c) % n;
        }
        let mut k = 0u128;
        while k < r && g == 1 {
            ys = y;
            let lim = m.min(r - k);
            for _ in 0..lim {
                y = (modpow_u128(y, 2, n) + c) % n;
                let diff = x.max(y) - x.min(y);
                q = (q * diff) % n;
            }
            g = gcd_u128(q, n);
            k += m;
        }
        r *= 2;
    }
    if g == n {
        loop {
            ys = (modpow_u128(ys, 2, n) + c) % n;
            let diff = x.max(ys) - x.min(ys);
            g = gcd_u128(diff, n);
            if g > 1 {
                break;
            }
        }
    }
    let (p, q2) = (g as u64, pq / g as u64);
    (p.min(q2), p.max(q2))
}

pub fn factorize_pq(pq: u64) -> (u64, u64) {
    for attempt in [43u64, 47, 53, 59, 61] {
        let c = attempt.wrapping_mul(pq / 103);
        let (p, q) = pollard_brent(pq, c);
        if p != 1 && p != pq {
            return (p, q);
        }
    }
    (0, 0)
}

// ---------------------------------------------------------------------------
// 随机数与 RSA
// ---------------------------------------------------------------------------

static RNG_COUNTER: AtomicU64 = AtomicU64::new(1);

#[cfg(unix)]
pub fn random_bytes(len: usize) -> Vec<u8> {
    use std::fs::File;
    use std::io::Read;
    let mut buf = vec![0u8; len];
    if let Ok(mut f) = File::open("/dev/urandom") {
        if f.read_exact(&mut buf).is_ok() {
            return buf;
        }
    }
    fallback_random(&mut buf);
    buf
}

#[cfg(target_os = "windows")]
pub fn random_bytes(len: usize) -> Vec<u8> {
    #[link(name = "bcrypt")]
    extern "system" {
        fn BCryptGenRandom(
            h_algorithm: *mut std::ffi::c_void,
            pb_buffer: *mut u8,
            cb_buffer: u32,
            dw_flags: u32,
        ) -> i32;
    }
    const BCRYPT_USE_SYSTEM_PREFERRED_RNG: u32 = 0x0000_0002;
    let mut buf = vec![0u8; len];
    let ok = unsafe {
        BCryptGenRandom(
            std::ptr::null_mut(),
            buf.as_mut_ptr(),
            len as u32,
            BCRYPT_USE_SYSTEM_PREFERRED_RNG,
        ) == 0
    };
    if !ok {
        fallback_random(&mut buf);
    }
    buf
}

#[cfg(not(any(unix, target_os = "windows")))]
pub fn random_bytes(len: usize) -> Vec<u8> {
    let mut buf = vec![0u8; len];
    fallback_random(&mut buf);
    buf
}

fn fallback_random(buf: &mut [u8]) {
    use std::time::{SystemTime, UNIX_EPOCH};
    let t = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos() as u64)
        .unwrap_or(0);
    let c = RNG_COUNTER.fetch_add(1, Ordering::Relaxed);
    let mut seed = t ^ (c.wrapping_mul(0x9E3779B97F4A7C15));
    for chunk in buf.chunks_mut(8) {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        let bytes = seed.to_le_bytes();
        let n = chunk.len();
        chunk.copy_from_slice(&bytes[..n]);
    }
}

fn hex_decode(s: &str) -> Vec<u8> {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len() / 2);
    let mut i = 0;
    while i + 1 < b.len() {
        let hi = (b[i] as char).to_digit(16).expect("hex") as u8;
        let lo = (b[i + 1] as char).to_digit(16).expect("hex") as u8;
        out.push((hi << 4) | lo);
        i += 2;
    }
    out
}

/// 当前 Telegram 正式环境 RSA 公钥指纹（配合 sha1+data+随机填充方案）。
pub const RSA_FINGERPRINT_PROD: i64 = 847625836280919973;
/// 历史旧版 RSA 公钥指纹（保留仅用于兼容旧响应顺序）。
pub const RSA_FINGERPRINT_PROD_OLD: i64 = -3414540481677951611;
pub const RSA_FINGERPRINT_TEST: i64 = -5595554452916591101;

const RSA_PROD_N_HEX: &str = "aeec36c8ffc109cb099624685b97815415657bd76d8c9c3e398103d7ad16c9bba6f525ed0412d7ae2c2de2b44e77d72cbf4b7438709a4e646a05c43427c7f184debf72947519680e651500890c6832796dd11f772c25ff8f576755afe055b0a3752c696eb7d8da0d8be1faf38c9bdd97ce0a77d3916230c4032167100edd0f9e7a3a9b602d04367b689536af0d64b613ccba7962939d3b57682beb6dae5b608130b2e52aca78ba023cf6ce806b1dc49c72cf928a7199d22e3d7ac84e47bc9427d0236945d10dbd15177bab413fbf0edfda09f014c7a7da088dde9759702ca760af2b8e4e97cc055c617bd74c3d97008635b98dc4d621b4891da9fb0473047927";
const RSA_PROD_OLD_N_HEX: &str = "e8bb3305c0b52c6cf2afdf7637313489e63e05268e5badb601af417786472e5f93b85438968e20e6729a301c0afc121bf7151f834436f7fda680847a66bf64accec78ee21c0b316f0edafe2f41908da7bd1f4a5107638eeb67040ace472a14f90d9f7c2b7def99688ba3073adb5750bb02964902a359fe745d8170e36876d4fd8a5d41b2a76cbff9a13267eb9580b2d06d10357448d20d9da2191cb5d8c93982961cdfdeda629e37f1fb09a0722027696032fe61ed663db7a37f6f263d370f69db53a0dc0a1748bdaaff6209d5645485e6e001d1953255757e4b8e42813347b11da6ab500fd0ace7e6dfa3736199ccaf9397ed0745a427dcfa6cd67bcb1acff3";
const RSA_TEST_N_HEX: &str = "c8c11d635691fac091dd9489aedced2932aa8a0bcefef05fa800892d9b52ed03200865c9e97211cb2ee6c7ae96d3fb0e15aeffd66019b44a08a240cfdd2868a85e1f54d6fa5deaa041f6941ddf302690d61dc476385c2fa655142353cb4e4b59f6e5b6584db76fe8b1370263246c010c93d011014113ebdf987d093f9d37c2be48352d69a1683f8f6e6c2167983c761e3ab169fde5daaa12123fa1beab621e4da5935e9c198f82f35eae583a99386d8110ea6bd1abb0f568759f62694419ea5f69847c43462abef858b4cb5edc84e7b9226cd7bd7e183aa974a712c079dde85b9dc063b8a5c08e8f859c0ee5dcd824c7807f20153361a7f63cfd2a433a1be7f5";

fn rsa_key_for_fingerprint(fingerprint: i64) -> Option<BigUint> {
    let hex = match fingerprint {
        RSA_FINGERPRINT_PROD => RSA_PROD_N_HEX,
        RSA_FINGERPRINT_PROD_OLD => RSA_PROD_OLD_N_HEX,
        RSA_FINGERPRINT_TEST => RSA_TEST_N_HEX,
        _ => return None,
    };
    Some(BigUint::from_be_bytes(&hex_decode(hex)))
}

fn increment_be(bytes: &mut [u8]) {
    for b in bytes.iter_mut().rev() {
        let (v, overflow) = b.overflowing_add(1);
        *b = v;
        if !overflow {
            return;
        }
    }
}

/// MTProto auth key 交换专用 RSA 加密。
/// 现行公钥配合 `sha1(data) || data || 随机填充` 方案；旧公钥保留旧版
/// AES-IGE 方案仅用于离线向量和兼容。
pub fn rsa_encrypt_hashed(
    data: &[u8],
    fingerprint: i64,
    random_224: &[u8; 224],
) -> Option<Vec<u8>> {
    let n = rsa_key_for_fingerprint(fingerprint)?;
    if fingerprint == RSA_FINGERPRINT_PROD {
        if data.len() > 235 {
            return None;
        }
        let mut pad_src = Vec::with_capacity(235);
        pad_src.extend_from_slice(random_224);
        pad_src.extend_from_slice(&sha256(random_224)[..11]);
        let mut to_encrypt = Vec::with_capacity(255);
        to_encrypt.extend_from_slice(&sha1(data));
        to_encrypt.extend_from_slice(data);
        to_encrypt.extend_from_slice(&pad_src[..235 - data.len()]);
        let payload = BigUint::from_be_bytes(&to_encrypt);
        let encrypted = payload.pow_mod(&[0x01, 0x00, 0x01], &n);
        return Some(encrypted.to_be_bytes_padded(256));
    }
    if data.len() > 144 {
        return None;
    }
    let mut data_with_padding = Vec::with_capacity(192);
    data_with_padding.extend_from_slice(data);
    data_with_padding.extend_from_slice(&random_224[..192 - data.len()]);
    let data_pad_reversed: Vec<u8> = data_with_padding.iter().copied().rev().collect();
    let mut temp_key = [0u8; 32];
    temp_key.copy_from_slice(&random_224[192..224]);
    let encrypted = loop {
        let hash = sha256_many(&[&temp_key, &data_with_padding]);
        let mut data_with_hash = Vec::with_capacity(224);
        data_with_hash.extend_from_slice(&data_pad_reversed);
        data_with_hash.extend_from_slice(&hash);
        aes_ige_encrypt(&mut data_with_hash, &temp_key, &[0u8; 32]);
        let hash2 = sha256(&data_with_hash);
        let mut temp_key_xor = [0u8; 32];
        for i in 0..32 {
            temp_key_xor[i] = temp_key[i] ^ hash2[i];
        }
        let mut key_aes_encrypted = Vec::with_capacity(256);
        key_aes_encrypted.extend_from_slice(&temp_key_xor);
        key_aes_encrypted.extend_from_slice(&data_with_hash);
        let payload = BigUint::from_be_bytes(&key_aes_encrypted);
        if payload.cmp_big(&n) != std::cmp::Ordering::Less {
            increment_be(&mut temp_key);
            continue;
        }
        break payload.pow_mod(&[0x01, 0x00, 0x01], &n);
    };
    Some(encrypted.to_be_bytes_padded(256))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hex(s: &str) -> Vec<u8> {
        hex_decode(s)
    }

    #[test]
    fn sha_vectors() {
        assert_eq!(
            sha1(b"abc"),
            [0xa9, 0x99, 0x3e, 0x36, 0x47, 0x06, 0x81, 0x6a, 0xba, 0x3e, 0x25, 0x71, 0x78, 0x50, 0xc2, 0x6c, 0x9c, 0xd0, 0xd8, 0x9d]
        );
        assert_eq!(
            sha256(b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
            [
                0x24, 0x8d, 0x6a, 0x61, 0xd2, 0x06, 0x38, 0xb8, 0xe5, 0xc0, 0x26, 0x93, 0x0c,
                0x3e, 0x60, 0x39, 0xa3, 0x3c, 0xe4, 0x59, 0x64, 0xff, 0x21, 0x67, 0xf6, 0xec,
                0xed, 0xd4, 0x19, 0xdb, 0x06, 0xc1
            ]
        );
        assert_eq!(
            sha256(b"abc"),
            [
                0xba, 0x78, 0x16, 0xbf, 0x8f, 0x01, 0xcf, 0xea, 0x41, 0x41, 0x40, 0xde, 0x5d,
                0xae, 0x22, 0x23, 0xb0, 0x03, 0x61, 0xa3, 0x96, 0x17, 0x7a, 0x9c, 0xb4, 0x10,
                0xff, 0x61, 0xf2, 0x00, 0x15, 0xad
            ]
        );
    }

    #[test]
    fn aes256_ecb_vector() {
        let key: [u8; 32] = hex("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
            .try_into()
            .unwrap();
        let mut block: [u8; 16] = hex("00112233445566778899aabbccddeeff").try_into().unwrap();
        let aes = Aes256::new(&key);
        aes.encrypt_block(&mut block);
        assert_eq!(block.to_vec(), hex("8ea2b7ca516745bfeafc49904b496089"));
        aes.decrypt_block(&mut block);
        assert_eq!(block.to_vec(), hex("00112233445566778899aabbccddeeff"));
    }

    #[test]
    fn aes_ige_roundtrip_and_vector() {
        let key: [u8; 32] = hex("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f").try_into().unwrap();
        let iv: [u8; 32] = hex("202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f").try_into().unwrap();
        let mut data = (0u8..48).collect::<Vec<u8>>();
        let expect = hex("42e66e1a756cccf5b27acc47523ad074ee39bf54e3db37bbdf415df6b400fca977f708327c9e9341cc3dc8efd31e7646");
        aes_ige_encrypt(&mut data, &key, &iv);
        assert_eq!(data, expect);
        aes_ige_decrypt(&mut data, &key, &iv);
        assert_eq!(data, (0u8..48).collect::<Vec<u8>>());
    }

    #[test]
    fn bigint_modpow_basics() {
        let n = BigUint::from_be_bytes(&hex("ffeeddccbbaa99887766554433221101"));
        let base = BigUint::from_be_bytes(&hex("1234567890abcdef"));
        let exp = [0x01, 0x00, 0x01]; // 65537
        let r = base.pow_mod(&exp, &n);
        // 与逐位 mul+rem 交叉验证
        let mut expect = BigUint::one();
        let b = base.rem(&n);
        for bit in (0..exp.len() * 8).rev() {
            expect = expect.mul(&expect).rem(&n);
            if (exp[bit / 8] >> (bit % 8)) & 1 != 0 {
                expect = expect.mul(&b).rem(&n);
            }
        }
        assert_eq!(r, expect);
    }

    #[test]
    fn factorize_vectors() {
        assert_eq!(factorize_pq(1470626929934143021), (1206429347, 1218991343));
        assert_eq!(factorize_pq(2363612107535801713), (1518968219, 1556064227));
        assert_eq!(factorize_pq(2804275833720261793), (1555252417, 1803100129));
    }

    #[test]
    fn rsa_encrypt_vector() {
        let data = hex("955ff5a9081a8e635f5743de9b00000004453dc27100000004622f1fcb000000f7a81627bbf511fa4afef71e94a0937474586c1add9198dda81a5df8393871c8293623c5fb968894af1be7dfe9c7be813f9307789242fd0cb0c16a5cb39a8d3e");
        let random: [u8; 224] = hex("12270000635593b03fee033d0672f9afddf9124de9e77df6251806cba93482e4c9e6e06e7d44e4c4baae821aff91af44789689faaee9bdfc7b2df8c08709afe57396c4638ceaa0dc30114f82447e81d3b53edc423b32660c43a5b8ad057b64500000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000007dada0920c4973913229e0f881aec7b9db0c392d34f52fb0995ea493ecb4c09d").try_into().unwrap();
        let got = rsa_encrypt_hashed(&data, RSA_FINGERPRINT_TEST, &random).unwrap();
        let expect = hex("b610642a828b4a61fe32931815cae318d311660580f1e0df768f3140f4d37dfcfcac0c2870318de4ff2d2e0e9669bcfdc0bad06cadb1b59d9726b427368a9c7b4fc0d5e7b2e99fc571968705c03acf5341fd7021bef653fa77b3776ae430e366fc46d232459ebe128b08d80e049ae579a48b56ca93b520709468587c81af96666046e9ea85091d729e921e8d8a36f57b27644052dae7387c7f4131701d59cda75251dac66c94276280ef950d3c44c21e5a2454f7da7a6818cf23ae9c490b72b2170d7cbc24f8a93db739d76f2d241c78b80123faaff3e664f074d6375d794dbf2800a0b5bb48d54eceafedfb355bfbebd287d9023264e3b53627888250787a9e");
        assert_eq!(got, expect);
        let got_new = rsa_encrypt_hashed(&data, RSA_FINGERPRINT_PROD, &random).unwrap();
        let expect_new = hex("a1de1a607be0fbc2f2df0d7dbfd11bdcf9ddbf1b4c50f707d24f0e4b9acc20facf06b27329f5da7f8ebd54056c09d461584928dbb8a068b95d4fe8c4447887f68de5685c2a5e390f58799d73e861e08393f9b18d2e1624d30d66e5dee5281bef607fce12c1532f5c3dff302332d59fe71e90367ea5fc8c377c3a3154d27b18b997bf429b6a28e5939fd09a3242697258cc0ee2a658691de05b16ebd29c15691a8e4d0990249de18f9ecea67fae600db7aa9d4728f5033f2f9e00431dd12e26afb7d563db3ef19277d8614633f9896d15481fccb0b5b392efdbab3d73f3710298757207f210e764f9362f10cb8bfc462d145f8b5a1d286339a0557a9621e2b987");
        assert_eq!(got_new, expect_new);
    }
}
