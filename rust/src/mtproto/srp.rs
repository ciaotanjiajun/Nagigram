//! Telegram 2FA SRP：SHA-512 / HMAC-SHA512 / PBKDF2 与 SRP-6a 计算。

use super::crypto::{sha256_many, BigUint};
use super::schema::{schema, TlObject};
use std::cmp::Ordering;

const K512: [u64; 80] = [
    0x428a2f98d728ae22,0x7137449123ef65cd,0xb5c0fbcfec4d3b2f,0xe9b5dba58189dbbc,0x3956c25bf348b538,0x59f111f1b605d019,0x923f82a4af194f9b,0xab1c5ed5da6d8118,
    0xd807aa98a3030242,0x12835b0145706fbe,0x243185be4ee4b28c,0x550c7dc3d5ffb4e2,0x72be5d74f27b896f,0x80deb1fe3b1696b1,0x9bdc06a725c71235,0xc19bf174cf692694,
    0xe49b69c19ef14ad2,0xefbe4786384f25e3,0x0fc19dc68b8cd5b5,0x240ca1cc77ac9c65,0x2de92c6f592b0275,0x4a7484aa6ea6e483,0x5cb0a9dcbd41fbd4,0x76f988da831153b5,
    0x983e5152ee66dfab,0xa831c66d2db43210,0xb00327c898fb213f,0xbf597fc7beef0ee4,0xc6e00bf33da88fc2,0xd5a79147930aa725,0x06ca6351e003826f,0x142929670a0e6e70,
    0x27b70a8546d22ffc,0x2e1b21385c26c926,0x4d2c6dfc5ac42aed,0x53380d139d95b3df,0x650a73548baf63de,0x766a0abb3c77b2a8,0x81c2c92e47edaee6,0x92722c851482353b,
    0xa2bfe8a14cf10364,0xa81a664bbc423001,0xc24b8b70d0f89791,0xc76c51a30654be30,0xd192e819d6ef5218,0xd69906245565a910,0xf40e35855771202a,0x106aa07032bbd1b8,
    0x19a4c116b8d2d0c8,0x1e376c085141ab53,0x2748774cdf8eeb99,0x34b0bcb5e19b48a8,0x391c0cb3c5c95a63,0x4ed8aa4ae3418acb,0x5b9cca4f7763e373,0x682e6ff3d6b2b8a3,
    0x748f82ee5defb2fc,0x78a5636f43172f60,0x84c87814a1f0ab72,0x8cc702081a6439ec,0x90befffa23631e28,0xa4506cebde82bde9,0xbef9a3f7b2c67915,0xc67178f2e372532b,
    0xca273eceea26619c,0xd186b8c721c0c207,0xeada7dd6cde0eb1e,0xf57d4f7fee6ed178,0x06f067aa72176fba,0x0a637dc5a2c898a6,0x113f9804bef90dae,0x1b710b35131c471b,
    0x28db77f523047d84,0x32caab7b40c72493,0x3c9ebe0a15c9bebc,0x431d67c49c100d4c,0x4cc5d4becb3e42b6,0x597f299cfc657e2a,0x5fcb6fab3ad6faec,0x6c44198c4a475817,
];

fn compress(state: &mut [u64; 8], block: &[u8; 128]) {
    let mut w = [0u64; 80];
    for i in 0..16 {
        w[i] = u64::from_be_bytes(block[i * 8..i * 8 + 8].try_into().unwrap());
    }
    for i in 16..80 {
        let s0 = w[i - 15].rotate_right(1) ^ w[i - 15].rotate_right(8) ^ (w[i - 15] >> 7);
        let s1 = w[i - 2].rotate_right(19) ^ w[i - 2].rotate_right(61) ^ (w[i - 2] >> 6);
        w[i] = w[i - 16].wrapping_add(s0).wrapping_add(w[i - 7]).wrapping_add(s1);
    }
    let [mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut h] = *state;
    for i in 0..80 {
        let s1 = e.rotate_right(14) ^ e.rotate_right(18) ^ e.rotate_right(41);
        let ch = (e & f) ^ ((!e) & g);
        let t1 = h.wrapping_add(s1).wrapping_add(ch).wrapping_add(K512[i]).wrapping_add(w[i]);
        let s0 = a.rotate_right(28) ^ a.rotate_right(34) ^ a.rotate_right(39);
        let maj = (a & b) ^ (a & c) ^ (b & c);
        let t2 = s0.wrapping_add(maj);
        h = g; g = f; f = e; e = d.wrapping_add(t1);
        d = c; c = b; b = a; a = t1.wrapping_add(t2);
    }
    state[0] = state[0].wrapping_add(a); state[1] = state[1].wrapping_add(b);
    state[2] = state[2].wrapping_add(c); state[3] = state[3].wrapping_add(d);
    state[4] = state[4].wrapping_add(e); state[5] = state[5].wrapping_add(f);
    state[6] = state[6].wrapping_add(g); state[7] = state[7].wrapping_add(h);
}

pub fn sha512(data: &[u8]) -> [u8; 64] {
    let mut state: [u64; 8] = [
        0x6a09e667f3bcc908,0xbb67ae8584caa73b,0x3c6ef372fe94f82b,0xa54ff53a5f1d36f1,
        0x510e527fade682d1,0x9b05688c2b3e6c1f,0x1f83d9abfb41bd6b,0x5be0cd19137e2179,
    ];
    let bit_len = (data.len() as u128) * 8;
    let mut msg = data.to_vec();
    msg.push(0x80);
    while msg.len() % 128 != 112 { msg.push(0); }
    msg.extend_from_slice(&bit_len.to_be_bytes());
    for chunk in msg.chunks(128) {
        let block: [u8; 128] = chunk.try_into().unwrap();
        compress(&mut state, &block);
    }
    let mut out = [0u8; 64];
    for i in 0..8 { out[i * 8..i * 8 + 8].copy_from_slice(&state[i].to_be_bytes()); }
    out
}

pub fn hmac_sha512(key: &[u8], data: &[u8]) -> [u8; 64] {
    let mut k = [0u8; 128];
    if key.len() > 128 { k[..64].copy_from_slice(&sha512(key)); } else { k[..key.len()].copy_from_slice(key); }
    let mut inner = Vec::with_capacity(128 + data.len());
    let mut outer = Vec::with_capacity(128 + 64);
    for b in k.iter() { inner.push(b ^ 0x36); outer.push(b ^ 0x5c); }
    inner.extend_from_slice(data);
    let ih = sha512(&inner);
    outer.extend_from_slice(&ih);
    sha512(&outer)
}

pub fn pbkdf2_sha512(password: &[u8], salt: &[u8], iterations: u32) -> [u8; 64] {
    let mut msg = Vec::with_capacity(salt.len() + 4);
    msg.extend_from_slice(salt);
    msg.extend_from_slice(&1u32.to_be_bytes());
    let mut u = hmac_sha512(password, &msg);
    let mut out = u;
    for _ in 1..iterations {
        u = hmac_sha512(password, &u);
        for i in 0..64 { out[i] ^= u[i]; }
    }
    out
}

fn pad256(v: &BigUint) -> Vec<u8> {
    let mut b = v.to_be_bytes();
    if b.len() > 256 { b = b[b.len() - 256..].to_vec(); }
    let mut out = vec![0u8; 256 - b.len()];
    out.extend_from_slice(&b);
    out
}

fn xor32(a: &[u8], b: &[u8]) -> Vec<u8> {
    a.iter().zip(b.iter()).map(|(x, y)| x ^ y).collect()
}

/// 计算 Telegram 客户端保存的 `new_password_hash`，用于设置或修改两步验证密码。
pub fn calc_password_hash(algo: &TlObject, password: &str) -> Result<Vec<u8>, String> {
    if schema().ctor_name(algo.ctor) != Some("passwordKdfAlgoSHA256SHA256PBKDF2HMACSHA512iter100000SHA256ModPow") {
        return Err("不支持的 2FA 密码 KDF 算法".into());
    }
    let salt1 = algo.get_bytes("salt1");
    let salt2 = algo.get_bytes("salt2");
    let mut salt = salt1.clone();
    salt.extend_from_slice(&salt2);
    let ph = pbkdf2_sha512(password.as_bytes(), &salt, 100_000);
    Ok(sha256_many(&[&salt1, &ph, &salt2]).to_vec())
}

/// 计算 `inputCheckPasswordSRP` 所需的 A 与 M1。
pub fn calc_check_password(algo: &TlObject, password: &str, srp_b: &[u8]) -> Result<(Vec<u8>, Vec<u8>), String> {
    if schema().ctor_name(algo.ctor) != Some("passwordKdfAlgoSHA256SHA256PBKDF2HMACSHA512iter100000SHA256ModPow") {
        return Err("不支持的 2FA 密码 KDF 算法".into());
    }
    let salt1 = algo.get_bytes("salt1");
    let salt2 = algo.get_bytes("salt2");
    let g = BigUint::from_u64(algo.get_i32("g") as u64);
    let p_bytes = algo.get_bytes("p");
    let p = BigUint::from_be_bytes(&p_bytes);
    let mut salt = salt1.clone();
    salt.extend_from_slice(&salt2);
    let ph = pbkdf2_sha512(password.as_bytes(), &salt, 100_000);
    let x_bytes = sha256_many(&[&salt1, &ph, &salt2]);
    let x = BigUint::from_be_bytes(&x_bytes);
    let b_num = BigUint::from_be_bytes(srp_b);
    let zero = BigUint::zero();
    if b_num.cmp_big(&p) != Ordering::Less || b_num.cmp_big(&zero) == Ordering::Equal {
        return Err("服务器 SRP B 非法".into());
    }
    let mut a_bytes = super::crypto::random_bytes(32);
    a_bytes[0] |= 1;
    let a = BigUint::from_be_bytes(&a_bytes);
    let big_a = g.pow_mod(&a_bytes, &p);
    let p_pad = pad256(&p);
    let g_pad = pad256(&g);
    let k = BigUint::from_be_bytes(&sha256_many(&[&p_pad, &g_pad]));
    let gx = g.pow_mod(&x.to_be_bytes(), &p);
    let kgx = k.mul(&gx).rem(&p);
    let mut b_mod = b_num.rem(&p);
    if b_mod.cmp_big(&kgx) == Ordering::Less {
        b_mod = b_mod.add(&p);
    }
    let diff = b_mod.sub(&kgx);
    let a_pad = pad256(&big_a);
    let b_pad = pad256(&b_num);
    let u = BigUint::from_be_bytes(&sha256_many(&[&a_pad, &b_pad]));
    let exp = u.mul(&x).add(&a);
    let s = diff.pow_mod(&exp.to_be_bytes(), &p);
    let s_pad = pad256(&s);
    let kk = sha256_many(&[&s_pad]);
    let h_p = sha256_many(&[&p_pad]);
    let h_g = sha256_many(&[&g_pad]);
    let h_b = sha256_many(&[&b_pad]);
    let h_a = sha256_many(&[&a_pad]);
    let mut m1_parts = xor32(&h_p, &h_g);
    m1_parts.extend_from_slice(&h_b);
    m1_parts.extend_from_slice(&h_a);
    m1_parts.extend_from_slice(&kk);
    let m1 = sha256_many(&[&m1_parts]);
    Ok((a_pad, m1.to_vec()))
}

#[cfg(test)]
mod tests {
    use super::*;
    fn hex(b: &[u8]) -> String { b.iter().map(|x| format!("{x:02x}")).collect() }
    #[test]
    fn sha512_abc_vector() {
        assert_eq!(
            hex(&sha512(b"abc")),
            "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"
        );
    }
    #[test]
    fn hmac_pbkdf2_self_consistent() {
        let k = hmac_sha512(b"key", b"The quick brown fox jumps over the lazy dog");
        assert_eq!(hex(&k), "b42af09057bac1e2d41708e48a902e09b5ff7f12ab428a4fe86653c73dd248fb82f948a549f7b791a5b41915ee4d1ec3935357e4e2317250d0372afa2ebeeb3a");
        let dk = pbkdf2_sha512(b"password", b"salt", 1);
        assert_eq!(hex(&dk), "867f70cf1ade02cff3752599a3a53dc4af34c7a669815ae5d513554e1c8cf252c02d470a285a0501bad999bfe943c08f050235d7d68b1da55e63f73b60a57fce");
    }
}
