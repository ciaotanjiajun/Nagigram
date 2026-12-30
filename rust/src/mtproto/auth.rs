//! MTProto 2.0 auth key 握手：req_pq_multi → req_DH_params → set_client_DH_params。
//!
//! 采用 Telegram 官方文档提供的 DH 流程，所有随机数由调用方注入，便于用固定向量测试。

use super::crypto::{
    aes_ige_decrypt, aes_ige_encrypt, factorize_pq, rsa_encrypt_hashed, sha1, sha1_many,
    BigUint, RSA_FINGERPRINT_PROD, RSA_FINGERPRINT_PROD_OLD, RSA_FINGERPRINT_TEST,
};
use super::tl::{TlReader, TlWriter};

const CTOR_REQ_PQ_MULTI: u32 = 0xbe7e8ef1;
const CTOR_RES_PQ: u32 = 0x05162463;
const CTOR_PQ_INNER_DATA: u32 = 0x83c95aec;
const CTOR_REQ_DH_PARAMS: u32 = 0xd712e4be;
const CTOR_SERVER_DH_PARAMS_OK: u32 = 0xd0e8075c;
const CTOR_SERVER_DH_PARAMS_FAIL: u32 = 0x79cb045d;
const CTOR_SERVER_DH_INNER_DATA: u32 = 0xb5890dba;
const CTOR_SET_CLIENT_DH_PARAMS: u32 = 0xf5045f1f;
const CTOR_CLIENT_DH_INNER_DATA: u32 = 0x6643b654;
const CTOR_DH_GEN_OK: u32 = 0x3bcbf734;
const CTOR_DH_GEN_RETRY: u32 = 0x46dc1fb9;
const CTOR_DH_GEN_FAIL: u32 = 0xa69dae02;

#[derive(Debug, Clone)]
pub struct AuthStep1 {
    pub nonce: [u8; 16],
}

#[derive(Debug, Clone)]
pub struct AuthStep2 {
    pub nonce: [u8; 16],
    pub server_nonce: [u8; 16],
    pub new_nonce: [u8; 32],
}

#[derive(Debug, Clone)]
pub struct AuthStep3 {
    pub nonce: [u8; 16],
    pub server_nonce: [u8; 16],
    pub new_nonce: [u8; 32],
    pub gab: BigUint,
    pub time_offset: i32,
}

#[derive(Debug, Clone)]
pub struct AuthFinished {
    pub auth_key: [u8; 256],
    pub key_id: [u8; 8],
    pub time_offset: i32,
    pub first_salt: i64,
}

/// `req_pq_multi`
pub fn auth_step1(nonce: [u8; 16]) -> (Vec<u8>, AuthStep1) {
    let mut w = TlWriter::new();
    w.write_u32(CTOR_REQ_PQ_MULTI);
    w.write_int128(&nonce);
    (w.into_bytes(), AuthStep1 { nonce })
}

/// 解析 `resPQ` 并生成 `req_DH_params`。
pub fn auth_step2(
    step1: &AuthStep1,
    res_pq: &[u8],
    new_nonce: [u8; 32],
    rsa_random: &[u8; 224],
) -> Result<(Vec<u8>, AuthStep2), String> {
    let mut r = TlReader::new(res_pq);
    let ctor = r.read_u32()?;
    if ctor != CTOR_RES_PQ {
        return Err(format!("resPQ 构造器不匹配：{ctor:#010x}"));
    }
    let nonce = r.read_int128()?;
    if nonce != step1.nonce {
        return Err("resPQ nonce 不匹配".into());
    }
    let server_nonce = r.read_int128()?;
    let pq = r.read_bytes()?;
    if pq.len() != 8 {
        return Err(format!("resPQ pq 长度异常：{}", pq.len()));
    }
    let mut pq_arr = [0u8; 8];
    pq_arr.copy_from_slice(&pq);
    let pq_u64 = u64::from_be_bytes(pq_arr);
    let (p, q) = factorize_pq(pq_u64);
    if p == 0 || q == 0 {
        return Err("无法分解 pq".into());
    }
    let fingerprints = r.read_vec_i64()?;
    let fingerprint = fingerprints
        .iter()
        .copied()
        .find(|fp| *fp == RSA_FINGERPRINT_PROD)
        .or_else(|| {
            fingerprints
                .iter()
                .copied()
                .find(|fp| *fp == RSA_FINGERPRINT_PROD_OLD || *fp == RSA_FINGERPRINT_TEST)
        })
        .ok_or_else(|| format!("没有匹配的服务器 RSA 公钥：{fingerprints:?}"))?;

    let p_bytes = BigUint::from_u64(p).to_be_bytes();
    let q_bytes = BigUint::from_u64(q).to_be_bytes();

    // p_q_inner_data#83c95aec pq:bytes p:bytes q:bytes nonce:int128 server_nonce:int128 new_nonce:int256
    let mut inner = TlWriter::new();
    inner.write_u32(CTOR_PQ_INNER_DATA);
    inner.write_bytes(&pq);
    inner.write_bytes(&p_bytes);
    inner.write_bytes(&q_bytes);
    inner.write_int128(&nonce);
    inner.write_int128(&server_nonce);
    inner.write_int256(&new_nonce);

    let encrypted = rsa_encrypt_hashed(&inner.into_bytes(), fingerprint, rsa_random)
        .ok_or_else(|| "RSA 加密失败".to_string())?;

    let mut out = TlWriter::new();
    out.write_u32(CTOR_REQ_DH_PARAMS);
    out.write_int128(&nonce);
    out.write_int128(&server_nonce);
    out.write_bytes(&p_bytes);
    out.write_bytes(&q_bytes);
    out.write_i64(fingerprint);
    out.write_bytes(&encrypted);

    Ok((
        out.into_bytes(),
        AuthStep2 {
            nonce,
            server_nonce,
            new_nonce,
        },
    ))
}

/// 由 server_nonce 与 new_nonce 派生 DH 阶段 AES key/iv。
pub fn key_data_from_nonce(server_nonce: &[u8; 16], new_nonce: &[u8; 32]) -> ([u8; 32], [u8; 32]) {
    let hash1 = sha1_many(&[new_nonce, server_nonce]);
    let hash2 = sha1_many(&[server_nonce, new_nonce]);
    let hash3 = sha1_many(&[new_nonce, new_nonce]);
    let mut key = [0u8; 32];
    key[..20].copy_from_slice(&hash1);
    key[20..].copy_from_slice(&hash2[..12]);
    let mut iv = [0u8; 32];
    iv[..8].copy_from_slice(&hash2[12..20]);
    iv[8..28].copy_from_slice(&hash3);
    iv[28..32].copy_from_slice(&new_nonce[..4]);
    (key, iv)
}

fn check_nonce(got: &[u8; 16], expected: &[u8; 16]) -> Result<(), String> {
    if got == expected {
        Ok(())
    } else {
        Err("nonce 不匹配".into())
    }
}

fn check_server_nonce(got: &[u8; 16], expected: &[u8; 16]) -> Result<(), String> {
    if got == expected {
        Ok(())
    } else {
        Err("server_nonce 不匹配".into())
    }
}

fn check_g_range(value: &BigUint, low: &BigUint, high: &BigUint) -> Result<(), String> {
    if value.cmp_big(low) == std::cmp::Ordering::Greater
        && value.cmp_big(high) == std::cmp::Ordering::Less
    {
        Ok(())
    } else {
        Err("DH 参数 g/g_a/g_b 超出安全范围".into())
    }
}

/// 解析 `server_DH_params`，完成 DH 计算并生成 `set_client_DH_params`。
///
/// `b` 是 256 字节客户端 DH 私钥；`pad` 用于加密数据的 16 字节填充随机源。
pub fn auth_step3(
    step2: &AuthStep2,
    server_dh_params: &[u8],
    b: &[u8; 256],
    pad: &[u8; 16],
    now: i32,
) -> Result<(Vec<u8>, AuthStep3), String> {
    let mut r = TlReader::new(server_dh_params);
    let ctor = r.read_u32()?;
    if ctor == CTOR_SERVER_DH_PARAMS_FAIL {
        let nonce = r.read_int128()?;
        let server_nonce = r.read_int128()?;
        let hash = r.read_int128()?;
        check_nonce(&nonce, &step2.nonce)?;
        check_server_nonce(&server_nonce, &step2.server_nonce)?;
        let expect_sha = sha1(&step2.new_nonce);
        if hash != expect_sha[4..20] {
            return Err("server_DH_params_fail 的 new_nonce_hash 不匹配".into());
        }
        return Err("服务器返回 server_DH_params_fail".into());
    }
    if ctor != CTOR_SERVER_DH_PARAMS_OK {
        return Err(format!("server_DH_params 构造器不匹配：{ctor:#010x}"));
    }
    let nonce = r.read_int128()?;
    let server_nonce = r.read_int128()?;
    check_nonce(&nonce, &step2.nonce)?;
    check_server_nonce(&server_nonce, &step2.server_nonce)?;
    let mut encrypted_answer = r.read_bytes()?;
    if encrypted_answer.is_empty() || encrypted_answer.len() % 16 != 0 {
        return Err("server_DH_params_ok encrypted_answer 长度非法".into());
    }
    let (key, iv) = key_data_from_nonce(&server_nonce, &step2.new_nonce);
    aes_ige_decrypt(&mut encrypted_answer, &key, &iv);
    if encrypted_answer.len() < 20 {
        return Err("server_DH_inner_data 太短".into());
    }
    let got_hash = &encrypted_answer[..20];
    let mut inner_reader = TlReader::new(&encrypted_answer[20..]);
    let inner_ctor = inner_reader.read_u32()?;
    if inner_ctor != CTOR_SERVER_DH_INNER_DATA {
        return Err(format!("server_DH_inner_data 构造器不匹配：{inner_ctor:#010x}"));
    }
    let inner_nonce = inner_reader.read_int128()?;
    let inner_server_nonce = inner_reader.read_int128()?;
    check_nonce(&inner_nonce, &step2.nonce)?;
    check_server_nonce(&inner_server_nonce, &step2.server_nonce)?;
    let g = inner_reader.read_i32()?;
    let dh_prime_bytes = inner_reader.read_bytes()?;
    let g_a_bytes = inner_reader.read_bytes()?;
    let server_time = inner_reader.read_i32()?;
    let consumed = inner_reader.position();
    let expect_hash = sha1(&encrypted_answer[20..20 + consumed]);
    if got_hash != expect_hash {
        return Err("server_DH_inner_data 校验哈希不匹配".into());
    }
    if dh_prime_bytes.len() != 256 {
        return Err("dh_prime 必须为 256 字节".into());
    }
    let dh_prime = BigUint::from_be_bytes(&dh_prime_bytes);
    if dh_prime.bit_len() != 2048 || dh_prime.is_even() {
        return Err("dh_prime 非法".into());
    }
    if g < 2 {
        return Err("DH g 非法".into());
    }
    let g_big = BigUint::from_u64(g as u64);
    let g_a = BigUint::from_be_bytes(&g_a_bytes);
    let one = BigUint::one();
    let p_minus_one = dh_prime.sub(&one);
    check_g_range(&g_big, &one, &p_minus_one)?;
    check_g_range(&g_a, &one, &p_minus_one)?;
    let safety = BigUint::from_be_bytes(&{
        let mut v = vec![0u8; 248];
        v[0] = 0x01;
        v
    });
    let p_minus_safety = dh_prime.sub(&safety);
    check_g_range(&g_a, &safety, &p_minus_safety)?;

    let g_b = g_big.pow_mod(&b_big_exp(b), &dh_prime);
    let gab = g_a.pow_mod(&b_big_exp(b), &dh_prime);
    check_g_range(&g_b, &safety, &dh_prime.sub(&safety))?;

    // client_DH_inner_data#6643b654 nonce server_nonce retry_id:long g_b:bytes
    let mut client_inner = TlWriter::new();
    client_inner.write_u32(CTOR_CLIENT_DH_INNER_DATA);
    client_inner.write_int128(&step2.nonce);
    client_inner.write_int128(&step2.server_nonce);
    client_inner.write_i64(0);
    client_inner.write_bytes(&g_b.to_be_bytes());
    let client_inner = client_inner.into_bytes();
    let client_hash = sha1(&client_inner);
    let mut encrypted = Vec::with_capacity(20 + client_inner.len() + 16);
    encrypted.extend_from_slice(&client_hash);
    encrypted.extend_from_slice(&client_inner);
    let rem = encrypted.len() % 16;
    if rem != 0 {
        let pad_len = 16 - rem;
        encrypted.extend_from_slice(&pad[..pad_len]);
    }
    aes_ige_encrypt(&mut encrypted, &key, &iv);

    let mut out = TlWriter::new();
    out.write_u32(CTOR_SET_CLIENT_DH_PARAMS);
    out.write_int128(&step2.nonce);
    out.write_int128(&step2.server_nonce);
    out.write_bytes(&encrypted);
    Ok((
        out.into_bytes(),
        AuthStep3 {
            nonce: step2.nonce,
            server_nonce: step2.server_nonce,
            new_nonce: step2.new_nonce,
            gab,
            time_offset: server_time - now,
        },
    ))
}

fn b_big_exp(b: &[u8; 256]) -> Vec<u8> {
    let mut v = b.to_vec();
    while v.len() > 1 && v[0] == 0 {
        v.remove(0);
    }
    v
}

/// 校验 `dh_gen_ok/retry/fail` 并导出 auth_key。
pub fn auth_create_key(
    step3: &AuthStep3,
    dh_gen: &[u8],
) -> Result<AuthFinished, String> {
    let mut r = TlReader::new(dh_gen);
    let ctor = r.read_u32()?;
    let (number, expected_hash) = match ctor {
        CTOR_DH_GEN_OK => (1u8, (r.read_int128()?, r.read_int128()?, r.read_int128()?)),
        CTOR_DH_GEN_RETRY => (2u8, (r.read_int128()?, r.read_int128()?, r.read_int128()?)),
        CTOR_DH_GEN_FAIL => (3u8, (r.read_int128()?, r.read_int128()?, r.read_int128()?)),
        _ => return Err(format!("set_client_DH_params 应答构造器未知：{ctor:#010x}")),
    };
    let (nonce, server_nonce, hash) = expected_hash;
    check_nonce(&nonce, &step3.nonce)?;
    check_server_nonce(&server_nonce, &step3.server_nonce)?;

    let gab_bytes = step3.gab.to_be_bytes_padded(256);
    let mut auth_key = [0u8; 256];
    auth_key.copy_from_slice(&gab_bytes);
    let key_sha = sha1(&auth_key);
    let expect_hash = sha1_many(&[&step3.new_nonce, &[number], &key_sha[..8]]);
    if hash != expect_hash[4..20] {
        return Err(format!("dh_gen 的 new_nonce_hash{number} 不匹配"));
    }
    if number != 1 {
        return Err(format!("服务器 DH 生成失败（dh_gen_{}）", if number == 2 { "retry" } else { "fail" }));
    }
    let mut key_id = [0u8; 8];
    key_id.copy_from_slice(&key_sha[12..20]);
    let mut salt_bytes = [0u8; 8];
    for i in 0..8 {
        salt_bytes[i] = step3.new_nonce[i] ^ step3.server_nonce[i];
    }
    Ok(AuthFinished {
        auth_key,
        key_id,
        time_offset: step3.time_offset,
        first_salt: i64::from_le_bytes(salt_bytes),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hex(s: &str) -> Vec<u8> {
        let b = s.as_bytes();
        let mut out = Vec::with_capacity(b.len() / 2);
        let mut i = 0;
        while i + 1 < b.len() {
            let hi = (b[i] as char).to_digit(16).unwrap() as u8;
            let lo = (b[i + 1] as char).to_digit(16).unwrap() as u8;
            out.push((hi << 4) | lo);
            i += 2;
        }
        out
    }

    #[test]
    fn auth_key_exchange_vector_matches_reference() {
        let step1_random: [u8; 16] = hex("4e44b426241e8b839153122d44585ac6").try_into().unwrap();
        let step1_request = hex("f18e7ebe4e44b426241e8b839153122d44585ac6");
        let step1_response = hex(
            "632416054e44b426241e8b839153122d44585ac665ba0b393e1094329eda2c42d62833030819546f942a11278d00000015c4b51c0300000003268d20df9858b2029f4ba16d109296216be86c022bb4c3",
        );
        let step2_random: [u8; 256] = hex("b9dce68b05ef760fa7edfefeff45aaa8afbac11dc3d333bc3132fd16ab816d63ed93c5bef9d0452add8164a2d5df5804277ee5a06fd4523372707ddbd8106d03766d76fb8bec672bdcddcd225f7766b83663b32a0fda1055175c5582edd10430937666be4fd15510ba5f19aa645973b6e4e9270efac25b58741635fe84dd0af07a4686f750bf34de1073f1e7fa24e9b01a76e537504bd52b8195e5b78c9af2baa982454e1a99eeae0f35944089ad12726d2433a2c18c9698a725364f9c4e939ce4f1aee3891e58b85de90c88cc2eaef5db1841a594c0edc13cb4b7480a7e564fe892f82282d03ed07eb5ceac6644247bb137241166fe194756dfcffd68c6c345").try_into().unwrap();
        let step2_request = hex(
            "bee412d74e44b426241e8b839153122d44585ac665ba0b393e1094329eda2c42d62833030444b2e50d000000045e63ac8100000003268d20df9858b2fe0001007ec37ca8a84aa1b26d21bc8ac28b261ffa57b44e29f0d6722261e9b436059cc80ae9768a3ae4fbefe46cfbb76b88a1f80a1ebd95ae5d17bf655ed1015755e04c483a01cf4094a0830864054a71a0ac8a5ec34d6b24a69bf66c9654b32a8c65b0302718351b28f72a9a49610d5259b6edb6da37acc5fedc47d1a09c58df2c7eccbfaf54dfe123ebc253d9069f74e8be128051e5d280b3c9a5e8d3c6da344cb7374a6d410d4e088cc0eda3d8b1108ba4f4a85d79fbd2758000723780bc5459f59fd1cea1b511b77cc1411781d3feb57b14a97726cf3d2146cf43e648a69ff9cb5d48a31f543bd5bc3a023cf382d86d36bbfbbcb5e4a136acee25fd8e3e597e714d",
        );
        let step2_response = hex(
            "5c07e8d04e44b426241e8b839153122d44585ac665ba0b393e1094329eda2c42d6283303fe500200fd064e91012ade621b26a48ac7dc8b2c8670ed67092a00fe8c936483e4b02822c3cc655aaffe00542e311df5abdaa645b1da85ca50a6c7b0e7cc7cb2b23d42c84e288bb3b5cfe313e1ebafe19833916df4d1f58dba62e0ac49cac17a31b8b0d57d43eefda546d67e80e311c4b213adec9635c73f75a18ffb26fb71391523bd5ddfcc8be51b36d6b2552394c511ec935d53811a981baca62a2b58cbfe96f1b35e118e5e17456994aea931839925c4578f281f3f129d28026ec80224617a9ca8c615a12fba9c53e774476567f07b01a59d2e6635e39c16dc0a54679f3b54b0482f1cbeac821147d93d7365f4e23fb5794eb5fd4ffdc6456638ea32f641f49ee705e7b0da71cb75753e2f4f80d5af07edb017948f332e34a9c5886b0c86281e0e7228d5a652a9faaf819f7686c099186169aaa377c136fac57b69b7f7b383aaece652f8dcb14e0dfb23e2a65330307a74c31c508cc504450fa208eee14d8bbead1c1f90ccfc183ae1d3345c62424ea3477776204e8fe69efbb6a27b168913d3babaca30aa1c9589d6655b2ad4cd59f67e9b3957ab3270d70afab9bd488a6c5f39ca739ca8947def00cdb8812152731710f5108235775a019d3b4986d6b720b05167b4ee731a10a29fc1e03c42e99d8ff5cf64f45070c2f5ce485ea5fddc281728b6e4d0dea561c9097e3f8a54b055b0c069a9f8207520f6429eb5225c985e3379f2cf6754f56d414fcd00d502e69223b911b915978e0890a9ef128715b828bf3fda3fee6c7b9b2621d971a6f7820f89f4c4c2ab29dec00007c3ec6cead64f7f5802d5e6a4a16a185cfbfced5351fa68380e",
        );
        let step3_random: [u8; 272] = hex("8fc3605a4604cbb5461fdeff439c761150083cdd502550558e92c730d46c9caf0b1b2d64d2c264942c50d98694fff604fdd2bd87f2cafb719bc55e65a1f60b08809660a650721c40d56fc9c792df1d463aad1718c6924b7bdffbe395f14633d33fc38ce47c18a1561b83a5c66d29f9e292637127471c3baab0028ae42796b689e53a7f9ab5f0ee6d3fb658d847c1abca509fc4ed0d45edbb1c946488910d8d78fa0767255b57a7c3898da8d26625bde40c5a0e80b581408ecd95a17d396dc7574a8ed3cbc4c085197ffaad29c18e577eb292aa8b98caa92efd6f9536049b5a7defc861e270eca90c55b9585405cb96f3e6ea754850b09e7a59ba5fd92d357982915d39752aaa2ec16b6cbde6a6c33971").try_into().unwrap();
        let step3_request = hex(
            "1f5f04f54e44b426241e8b839153122d44585ac665ba0b393e1094329eda2c42d6283303fe500100def448d48c608480bab65df3f8990be8011f7b415a6f8113617bea749b8b0ea6a937987b18cc4dcce8197efdcf8d6ec6af7fc3364b4945df77e4a1ae9db7acea4abcd73247edb36bde20fc969c1d55717277afe0bc31a9ee99f7d822f91fa2dc69c868a19511b162d55e0814d0292b7708b67d57eb04569349d5a20ffe85c0141fc17e9bbbaf207bef56e66decda718c52c45273f868c2eff89bb06355cd515fbfe123d719b244234867d2889c9d0e4436ba644076e5014a78af60b2f0e1b30285f4f71539bcf8c506ccafd62cfcd1b040fe5e35bb30e519ad56d753100f604e3ea5d02409d74dd3ab0861227410f1e13591cf2a638347e6c6d0bcae14e0e8753313b51daee40a67407b5cc8b213856a290a0c7b6cda9ff9c58d69faaf6a748cff05512b69f1380f7a36843edecdc764048bc16d9808f353a9caf6d49ca8b717c8f6de037518a444931a7da2b80f16d0",
        );
        let step3_response = hex(
            "34f7cb3b4e44b426241e8b839153122d44585ac665ba0b393e1094329eda2c42d628330313b781a0de4ab6bc7ab414cbe13f9f86",
        );
        let expected_auth_key: [u8; 256] = hex("7582e48ad36cd6eef7944ac9bd7027de9ee3202543b68850ac01e1221350f7174e6c3771c9d86b3075f777539c23d053e9da9a1510d49e8fa0ad76a016ce28bfe3543dde69959bc682dab762b95a36629a8438e65baa53cc79b551c23d555c7675a36f4ece90882ece497d28a903409b780a8a80516cb0f8534fee3a67530beb2b1929626e07c2a052c4870b18b0a626606ca05cb13668a65aee3fa32cbebf1b3a56532138cb22c017cac44a292021902eea9b9f906c6be19c9203c7bb3ebc5f1b2044d0a90cb008f7248c3ae4449e0895b6090abb04c24131c2948bd27d879ecb934e50a46671f987653385ab388e4fa1ddd4c95743111e08bf11fef1f8f739").try_into().unwrap();

        let (req1, s1) = auth_step1(step1_random);
        assert_eq!(req1, step1_request);

        let new_nonce: [u8; 32] = step2_random[..32].try_into().unwrap();
        let rsa_random: [u8; 224] = step2_random[32..].try_into().unwrap();
        let (req2, s2) = auth_step2(&s1, &step1_response, new_nonce, &rsa_random).unwrap();
        assert_eq!(req2, step2_request);

        let b: [u8; 256] = step3_random[..256].try_into().unwrap();
        let pad: [u8; 16] = step3_random[256..].try_into().unwrap();
        let (req3, s3) = auth_step3(&s2, &step2_response, &b, &pad, 1693436740).unwrap();
        assert_eq!(req3, step3_request);

        let done = auth_create_key(&s3, &step3_response).unwrap();
        assert_eq!(done.auth_key, expected_auth_key);
        assert_eq!(done.first_salt, 4459407212920268508);
        assert_eq!(done.time_offset, 0);
    }

    #[test]
    #[ignore = "需要访问 Telegram 服务器的真实网络握手"]
    fn live_auth_key_handshake() {
        use super::super::mtp::{pack_plain_message_now, unpack_plain_message};
        use super::super::transport::ObfuscatedIntermediate;
        use std::time::{Duration, SystemTime, UNIX_EPOCH};

        let mut transport = ObfuscatedIntermediate::connect("149.154.167.50:443", Duration::from_secs(15)).unwrap();
        let rng = |n: usize| -> Vec<u8> {
            // 仅用于非密测试的伪随机，握手本身不需要保密
            let mut x = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos() as u64;
            (0..n).map(|_| { x = x.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407); (x >> 33) as u8 }).collect()
        };
        let nonce: [u8; 16] = rng(16).try_into().unwrap();
        let (req, s1) = auth_step1(nonce);
        transport.send_payload(&pack_plain_message_now(&req)).unwrap();
        let resp = transport.recv_payload().unwrap();
        let res_pq = unpack_plain_message(&resp).unwrap();
        let nn: [u8; 32] = rng(32).try_into().unwrap();
        let rsa_random: [u8; 224] = rng(224).try_into().unwrap();
        let (req2, s2) = auth_step2(&s1, &res_pq, nn, &rsa_random).unwrap();
        transport.send_payload(&pack_plain_message_now(&req2)).unwrap();
        let resp2 = transport.recv_payload().unwrap();
        let server_dh = unpack_plain_message(&resp2).unwrap();
        let b: [u8; 256] = rng(256).try_into().unwrap();
        let pad: [u8; 16] = rng(16).try_into().unwrap_or_else(|_| panic!("rng len"));
        let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs() as i32;
        let (req3, s3) = auth_step3(&s2, &server_dh, &b, &pad, now).unwrap();
        transport.send_payload(&pack_plain_message_now(&req3)).unwrap();
        let resp3 = transport.recv_payload().unwrap();
        let dh_gen = unpack_plain_message(&resp3).unwrap();
        let done = auth_create_key(&s3, &dh_gen).unwrap();
        assert_ne!(done.auth_key, [0u8; 256]);
        assert_eq!(done.key_id.len(), 8);
        println!("live auth key handshake OK, key_id={:02x?}, salt={}, offset={}", done.key_id, done.first_salt, done.time_offset);
    }
}
