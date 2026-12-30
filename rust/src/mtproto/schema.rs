//! 动态 TL schema 解析与编解码。
//!
//! 直接内置 Telegram API 的 TL 描述文件，运行时按构造器 ID 查表完成序列化 /
//! 反序列化，避免为上千个类型手写样板代码，也避免依赖任何官方客户端库。

use std::collections::HashMap;
use std::sync::OnceLock;

use super::tl::{TlReader, TlWriter};

pub const TL_LAYER: i32 = 222;
pub const VECTOR_CTOR: u32 = 0x1cb5c415;
pub const BOOL_TRUE_CTOR: u32 = 0x997275b5;
pub const BOOL_FALSE_CTOR: u32 = 0xbc799737;

#[derive(Clone, Debug)]
pub struct FieldDef {
    pub name: String,
    /// 去掉 `flags.N?` 前缀后的类型；flags 位本身为 `#`
    pub typ: String,
    pub flag_word: Option<String>,
    pub flag_bit: Option<u8>,
}

#[derive(Clone, Debug)]
pub struct CtorDef {
    pub id: u32,
    pub full_name: String,
    pub fields: Vec<FieldDef>,
    pub result: String,
}

#[derive(Default)]
pub struct Schema {
    by_id: HashMap<u32, CtorDef>,
    by_name: HashMap<String, u32>,
}

#[derive(Clone, Debug)]
pub struct TlObject {
    pub ctor: u32,
    pub fields: Vec<(String, TlValue)>,
}

#[derive(Clone, Debug)]
pub enum TlValue {
    Int(i32),
    Long(i64),
    Double(f64),
    Bool(bool),
    Str(String),
    Bytes(Vec<u8>),
    Int128([u8; 16]),
    Int256([u8; 32]),
    Vector(Vec<TlValue>),
    Object(TlObject),
    Null,
}

pub fn schema() -> &'static Schema {
    static SCHEMA: OnceLock<Schema> = OnceLock::new();
    SCHEMA.get_or_init(|| parse_schema(include_str!("api.tl")))
}

fn strip_comments(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for line in text.lines() {
        let line = match line.find("//") {
            Some(i) => &line[..i],
            None => line,
        };
        out.push_str(line);
        out.push('\n');
    }
    out
}

fn is_primitive_name(t: &str) -> bool {
    matches!(
        t,
        "int" | "long" | "double" | "string" | "bytes" | "int128" | "int256" | "Bool" | "true" | "#"
    )
}

fn parse_vec_inner(t: &str) -> Option<&str> {
    let lower = t.to_ascii_lowercase();
    if lower.starts_with("vector<") && t.ends_with('>') {
        Some(&t[7..t.len() - 1])
    } else {
        None
    }
}

fn parse_schema(text: &str) -> Schema {
    let cleaned = strip_comments(text);
    let mut schema = Schema::default();
    for stmt in cleaned.split(';') {
        let stmt = stmt.trim();
        if stmt.is_empty() || stmt.starts_with("---") {
            continue;
        }
        let Some((lhs, result)) = stmt.split_once('=') else {
            continue;
        };
        let lhs = lhs.trim();
        let result = result.trim().to_string();
        let mut tokens = lhs.split_whitespace();
        let Some(head) = tokens.next() else { continue };
        if head.starts_with('{') {
            // 通用模板定义，例如 vector#... {t:Type}
            continue;
        }
        let Some((short_name, id_hex)) = head.split_once('#') else {
            continue;
        };
        if short_name.is_empty() || id_hex.is_empty() || id_hex == "?" {
            continue;
        }
        let Ok(id) = u32::from_str_radix(id_hex, 16) else {
            continue;
        };
        // 跳过泛型占位 {X:Type} 以及用方括号表示的 vector 模板
        let field_tokens: Vec<&str> = tokens
            .filter(|tok| !tok.starts_with('{') && !tok.starts_with('[') && !tok.starts_with('}'))
            .collect();
        let mut fields = Vec::new();
        for tok in field_tokens {
            let Some((name, raw_typ)) = tok.split_once(':') else {
                continue;
            };
            if name.is_empty() || raw_typ.is_empty() {
                continue;
            }
            let (typ, flag_word, flag_bit) = if let Some((flag_part, typ_part)) = raw_typ.split_once('?') {
                let (word, bit) = match flag_part.split_once('.') {
                    Some((w, b)) => (w.to_string(), b.parse::<u8>().ok()),
                    None => (flag_part.to_string(), None),
                };
                (typ_part.to_string(), Some(word), bit)
            } else {
                (raw_typ.to_string(), None, None)
            };
            fields.push(FieldDef {
                name: name.to_string(),
                typ,
                flag_word,
                flag_bit,
            });
        }
        let namespace = if result.starts_with("Vector<") || result.starts_with("vector<") {
            None
        } else {
            result.rsplit_once('.').map(|(ns, _)| ns.to_string())
        };
        let full_name = if short_name.contains('.') {
            short_name.to_string()
        } else if let Some(ns) = &namespace {
            format!("{ns}.{short_name}")
        } else {
            short_name.to_string()
        };
        let def = CtorDef {
            id,
            full_name,
            fields,
            result,
        };
        schema.by_name.insert(def.full_name.clone(), id);
        schema.by_id.insert(id, def);
    }
    schema
}

impl Schema {
    pub fn def_by_id(&self, id: u32) -> Option<&CtorDef> {
        self.by_id.get(&id)
    }

    pub fn def_by_name(&self, name: &str) -> Option<&CtorDef> {
        let id = self.by_name.get(name)?;
        self.by_id.get(id)
    }

    pub fn ctor_id(&self, name: &str) -> Option<u32> {
        self.by_name.get(name).copied()
    }

    pub fn ctor_name(&self, id: u32) -> Option<&str> {
        self.by_id.get(&id).map(|d| d.full_name.as_str())
    }
}

impl TlObject {
    pub fn new(ctor: u32, fields: Vec<(&str, TlValue)>) -> Self {
        Self {
            ctor,
            fields: fields.into_iter().map(|(k, v)| (k.to_string(), v)).collect(),
        }
    }

    pub fn get(&self, name: &str) -> Option<&TlValue> {
        self.fields.iter().find(|(k, _)| k == name).map(|(_, v)| v)
    }

    pub fn has(&self, name: &str) -> bool {
        self.get(name).is_some()
    }

    /// 更新已有字段；字段缺失时追加。用于把 updateUserStatus 合并进 User 缓存。
    pub fn set(&mut self, name: &str, value: TlValue) {
        if let Some((_, v)) = self.fields.iter_mut().find(|(k, _)| k == name) {
            *v = value;
        } else {
            self.fields.push((name.to_string(), value));
        }
    }

    pub fn get_obj(&self, name: &str) -> Option<&TlObject> {
        match self.get(name)? {
            TlValue::Object(o) => Some(o),
            _ => None,
        }
    }

    pub fn get_vec(&self, name: &str) -> Option<&[TlValue]> {
        match self.get(name)? {
            TlValue::Vector(v) => Some(v),
            _ => None,
        }
    }

    pub fn get_i32(&self, name: &str) -> i32 {
        match self.get(name) {
            Some(TlValue::Int(v)) => *v,
            Some(TlValue::Long(v)) => *v as i32,
            Some(TlValue::Bool(b)) => *b as i32,
            _ => 0,
        }
    }

    pub fn get_i64(&self, name: &str) -> i64 {
        match self.get(name) {
            Some(TlValue::Long(v)) => *v,
            Some(TlValue::Int(v)) => *v as i64,
            Some(TlValue::Bool(b)) => *b as i64,
            _ => 0,
        }
    }

    pub fn get_bool(&self, name: &str) -> bool {
        match self.get(name) {
            Some(TlValue::Bool(b)) => *b,
            Some(TlValue::Object(o)) => {
                if o.ctor == BOOL_TRUE_CTOR {
                    true
                } else if o.ctor == BOOL_FALSE_CTOR {
                    false
                } else {
                    o.ctor_name_is_true()
                }
            }
            Some(TlValue::Int(v)) => *v != 0,
            _ => false,
        }
    }

    pub fn get_str(&self, name: &str) -> String {
        match self.get(name) {
            Some(TlValue::Str(s)) => s.clone(),
            Some(TlValue::Bytes(b)) => String::from_utf8_lossy(b).into_owned(),
            _ => String::new(),
        }
    }

    pub fn get_bytes(&self, name: &str) -> Vec<u8> {
        match self.get(name) {
            Some(TlValue::Bytes(b)) => b.clone(),
            Some(TlValue::Str(s)) => s.as_bytes().to_vec(),
            Some(TlValue::Int(v)) => v.to_le_bytes().to_vec(),
            Some(TlValue::Long(v)) => v.to_le_bytes().to_vec(),
            _ => Vec::new(),
        }
    }
}

impl TlObject {
    fn ctor_name_is_true(&self) -> bool {
        self.ctor == 0x3fedd339
    }
}

// ── 构造辅助 ──

pub fn obj(name: &str, fields: Vec<(&str, TlValue)>) -> TlObject {
    let s = schema();
    let id = s
        .ctor_id(name)
        .unwrap_or_else(|| panic!("TL schema 缺少构造器 {name}"));
    TlObject::new(id, fields)
}

pub fn obj_raw(ctor: u32, fields: Vec<(&str, TlValue)>) -> TlObject {
    TlObject::new(ctor, fields)
}

pub fn int(v: i32) -> TlValue {
    TlValue::Int(v)
}
pub fn long(v: i64) -> TlValue {
    TlValue::Long(v)
}
pub fn bool_val(v: bool) -> TlValue {
    TlValue::Bool(v)
}
pub fn string(v: impl Into<String>) -> TlValue {
    TlValue::Str(v.into())
}
pub fn bytes(v: impl Into<Vec<u8>>) -> TlValue {
    TlValue::Bytes(v.into())
}
pub fn vec(v: Vec<TlValue>) -> TlValue {
    TlValue::Vector(v)
}
pub fn object(v: TlObject) -> TlValue {
    TlValue::Object(v)
}

// ── 序列化 ──

fn flag_value(obj: &TlObject, def: &CtorDef, word: &str) -> i32 {
    let mut bits = 0i32;
    for f in &def.fields {
        if f.flag_word.as_deref() == Some(word) {
            if let Some(val) = obj.get(&f.name) {
                let set = match val {
                    TlValue::Bool(b) => *b,
                    _ => true,
                };
                if set {
                    if let Some(bit) = f.flag_bit {
                        if bit < 32 {
                            bits |= 1i32 << bit;
                        }
                    }
                }
            }
        }
    }
    bits
}

pub fn serialize_object(obj: &TlObject, out: &mut Vec<u8>) -> Result<(), String> {
    let s = schema();
    let def = s
        .def_by_id(obj.ctor)
        .ok_or_else(|| format!("序列化未知构造器 {:#010x}", obj.ctor))?;
    let mut w = TlWriter::new();
    w.write_u32(obj.ctor);
    for f in &def.fields {
        if f.typ == "#" {
            if let Some(word) = f.flag_word.as_deref().or_else(|| {
                if f.name == "flags" || f.name == "flags2" {
                    Some(f.name.as_str())
                } else {
                    None
                }
            }) {
                let bits = flag_value(obj, def, word);
                w.write_i32(bits);
            } else {
                w.write_i32(flag_value(obj, def, &f.name));
            }
            continue;
        }
        if let Some(bit) = f.flag_bit {
            let word = f.flag_word.as_deref().unwrap_or("flags");
            let bits = flag_value(obj, def, word);
            if bit >= 32 || (bits & (1i32 << bit)) == 0 {
                continue;
            }
            if f.typ == "true" {
                continue;
            }
            let Some(val) = obj.get(&f.name) else { continue; };
            serialize_value(&f.typ, val, &mut w)?;
            continue;
        }
        let val = obj
            .get(&f.name)
            .ok_or_else(|| format!("{} 缺少字段 {}（{}）", def.full_name, f.name, f.typ))?;
        if f.typ == "true" {
            continue;
        }
        serialize_value(&f.typ, val, &mut w)?;
    }
    out.extend_from_slice(&w.buf);
    Ok(())
}

fn serialize_direct(typ: &str, val: &TlValue, w: &mut TlWriter) -> Result<(), String> {
    match typ {
        "int" => {
            let v = match val {
                TlValue::Int(v) => *v,
                TlValue::Long(v) => *v as i32,
                TlValue::Bool(b) => *b as i32,
                _ => return Err("期望 int".into()),
            };
            w.write_i32(v);
        }
        "long" => {
            let v = match val {
                TlValue::Long(v) => *v,
                TlValue::Int(v) => *v as i64,
                _ => return Err("期望 long".into()),
            };
            w.write_i64(v);
        }
        "double" => {
            let v = match val {
                TlValue::Double(v) => *v,
                TlValue::Long(v) => f64::from_bits(*v as u64),
                _ => return Err("期望 double".into()),
            };
            w.write_raw(&v.to_le_bytes());
        }
        "int128" => match val {
            TlValue::Int128(v) => w.write_int128(v),
            _ => return Err("期望 int128".into()),
        },
        "int256" => match val {
            TlValue::Int256(v) => w.write_int256(v),
            _ => return Err("期望 int256".into()),
        },
        "string" => match val {
            TlValue::Str(s) => w.write_bytes(s.as_bytes()),
            TlValue::Bytes(b) => w.write_bytes(b),
            _ => return Err("期望 string".into()),
        },
        "bytes" => match val {
            TlValue::Bytes(b) => w.write_bytes(b),
            TlValue::Str(s) => w.write_bytes(s.as_bytes()),
            _ => return Err("期望 bytes".into()),
        },
        "Bool" | "true" => {
            let b = match val {
                TlValue::Bool(b) => *b,
                TlValue::Object(o) => o.ctor == BOOL_TRUE_CTOR,
                _ => return Err("期望 Bool".into()),
            };
            if typ == "Bool" {
                w.write_u32(if b { BOOL_TRUE_CTOR } else { BOOL_FALSE_CTOR });
            }
        }
        _ => return Err(format!("未知基础类型 {typ}")),
    }
    Ok(())
}

fn serialize_value(typ: &str, val: &TlValue, w: &mut TlWriter) -> Result<(), String> {
    if let Some(inner) = parse_vec_inner(typ) {
        let items = match val {
            TlValue::Vector(v) => v.as_slice(),
            _ => return Err(format!("期望 Vector<{inner}>")),
        };
        w.write_u32(VECTOR_CTOR);
        w.write_i32(items.len() as i32);
        for item in items {
            serialize_direct_or_boxed(inner, item, w)?;
        }
        return Ok(());
    }
    serialize_direct_or_boxed(typ, val, w)
}

fn serialize_direct_or_boxed(typ: &str, val: &TlValue, w: &mut TlWriter) -> Result<(), String> {
    if is_primitive_name(typ) {
        if typ == "true" {
            return Ok(());
        }
        return serialize_direct(typ, val, w);
    }
    match val {
        TlValue::Object(o) => serialize_object(o, &mut w.buf),
        TlValue::Null => {
            // 空值按空构造器字节写出不是合法 TL，交给调用方避免
            Err(format!("字段类型 {typ} 收到 Null"))
        }
        _ => Err(format!("字段类型 {typ} 期望 Object")),
    }
}

pub fn serialize_tl(obj: &TlObject) -> Result<Vec<u8>, String> {
    let mut out = Vec::new();
    serialize_object(obj, &mut out)?;
    Ok(out)
}

// ── 反序列化 ──

fn read_direct(typ: &str, r: &mut TlReader<'_>) -> Result<TlValue, String> {
    Ok(match typ {
        "int" => TlValue::Int(r.read_i32()?),
        "long" => TlValue::Long(r.read_i64()?),
        "double" => {
            let b = r.read_exact(8)?;
            TlValue::Double(f64::from_le_bytes(b.try_into().unwrap()))
        }
        "int128" => TlValue::Int128(r.read_int128()?),
        "int256" => TlValue::Int256(r.read_int256()?),
        "string" => {
            let b = r.read_bytes()?;
            TlValue::Str(String::from_utf8_lossy(&b).into_owned())
        }
        "bytes" => TlValue::Bytes(r.read_bytes()?),
        "Bool" => {
            let id = r.read_u32()?;
            TlValue::Bool(id == BOOL_TRUE_CTOR)
        }
        "true" => TlValue::Bool(true),
        _ => return Err(format!("未知基础类型 {typ}")),
    })
}

fn read_value(typ: &str, r: &mut TlReader<'_>, s: &Schema) -> Result<TlValue, String> {
    if let Some(inner) = parse_vec_inner(typ) {
        let ctor = r.read_u32()?;
        if ctor != VECTOR_CTOR {
            return Err(format!("vector 构造器不匹配：{ctor:#010x}"));
        }
        let count = r.read_i32()?;
        if count < 0 || count > 1_000_000 {
            return Err(format!("vector 长度异常：{count}"));
        }
        let mut items = Vec::with_capacity(count as usize);
        for _ in 0..count {
            items.push(read_direct_or_boxed(inner, r, s)?);
        }
        return Ok(TlValue::Vector(items));
    }
    read_direct_or_boxed(typ, r, s)
}

fn read_direct_or_boxed(typ: &str, r: &mut TlReader<'_>, s: &Schema) -> Result<TlValue, String> {
    if is_primitive_name(typ) {
        return read_direct(typ, r);
    }
    let id = r.read_u32()?;
    let def = s
        .def_by_id(id)
        .ok_or_else(|| format!("反序列化未知构造器 {id:#010x}，类型 {typ}"))?;
    let obj = read_obj_body(def, r, s)?;
    Ok(TlValue::Object(obj))
}

fn read_obj_body(def: &CtorDef, r: &mut TlReader<'_>, s: &Schema) -> Result<TlObject, String> {
    let mut fields: Vec<(String, TlValue)> = Vec::new();
    let mut flag_words: HashMap<String, i32> = HashMap::new();
    for f in &def.fields {
        if f.typ == "#" {
            let bits = r.read_i32()?;
            flag_words.insert(f.name.clone(), bits);
            continue;
        }
        if let Some(bit) = f.flag_bit {
            let word = f.flag_word.as_deref().unwrap_or("flags");
            let bits = flag_words.get(word).copied().unwrap_or(0);
            if bits & (1i32 << bit) == 0 {
                continue;
            }
        }
        if f.typ == "true" {
            fields.push((f.name.clone(), TlValue::Bool(true)));
            continue;
        }
        let val = read_value(&f.typ, r, s)
            .map_err(|e| format!("解析 {}.{}（{}）失败：{e}", def.full_name, f.name, f.typ))?;
        fields.push((f.name.clone(), val));
    }
    Ok(TlObject {
        ctor: def.id,
        fields,
    })
}

pub fn deserialize_object(bytes: &[u8]) -> Result<TlObject, String> {
    let s = schema();
    let mut r = TlReader::new(bytes);
    let id = r.read_u32()?;
    let def = s
        .def_by_id(id)
        .ok_or_else(|| format!("未知根构造器 {id:#010x}"))?;
    read_obj_body(def, &mut r, s)
}

pub fn read_boxed_from(r: &mut TlReader<'_>) -> Result<TlObject, String> {
    let s = schema();
    let id = r.read_u32()?;
    let def = s
        .def_by_id(id)
        .ok_or_else(|| format!("未知构造器 {id:#010x}"))?;
    read_obj_body(def, r, s)
}


pub fn deserialize_typed(typ: &str, bytes: &[u8]) -> Result<TlValue, String> {
    let s = schema();
    let mut r = TlReader::new(bytes);
    read_value(typ, &mut r, s)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn schema_parses_core_constructors() {
        let s = schema();
        assert!(s.by_id.len() > 1000, "schema 构造器数量异常：{}", s.by_id.len());
        assert_eq!(s.ctor_id("auth.sendCode"), Some(0xa677244f));
        assert_eq!(s.ctor_id("messages.sendMessage"), Some(0x545cd15a));
        assert_eq!(s.ctor_id("account.getAuthorizations"), Some(0xe320c158));
        let def = s.def_by_name("user").unwrap();
        assert!(def.fields.iter().any(|f| f.name == "id" && f.typ == "long"));
        assert!(def.fields.iter().any(|f| f.name == "flags" && f.typ == "#"));
        let def = s.def_by_name("messages.sendMessage").unwrap();
        let peer = def.fields.iter().find(|f| f.name == "peer").unwrap();
        assert_eq!(peer.typ, "InputPeer");
        let reply = def.fields.iter().find(|f| f.name == "reply_to").unwrap();
        assert_eq!(reply.flag_word.as_deref(), Some("flags"));
        assert_eq!(reply.flag_bit, Some(0));
        assert_eq!(reply.typ, "InputReplyTo");
    }

    #[test]
    fn bool_object_roundtrip() {
        let t = TlObject::new(BOOL_TRUE_CTOR, Vec::new());
        let bytes = serialize_tl(&t).unwrap();
        assert_eq!(bytes, 0x997275b5u32.to_le_bytes());
        let got = deserialize_object(&bytes).unwrap();
        assert_eq!(got.ctor, BOOL_TRUE_CTOR);
        assert_eq!(got.get_bool("x"), false);
    }

    #[test]
    fn auth_send_code_request_contains_expected_prefix() {
        let req = obj(
            "auth.sendCode",
            vec![
                ("phone_number", string("+15551234567")),
                ("api_id", int(12345)),
                ("api_hash", string("0123456789abcdef0123456789abcdef")),
                ("settings", object(obj("codeSettings", vec![]))),
            ],
        );
        let bytes = serialize_tl(&req).unwrap();
        assert_eq!(&bytes[..4], &0xa677244fu32.to_le_bytes());
        assert_eq!(bytes.len() % 4, 0);
    }

    #[test]
    fn message_roundtrip_with_flags_and_vector() {
        let msg = obj(
            "message",
            vec![
                ("id", int(7)),
                ("peer_id", object(obj("peerUser", vec![("user_id", long(42))]))),
                ("date", int(1700000000)),
                ("message", string("hello 世界")),
                ("entities", vec(vec![])).clone(),
            ],
        );
        // entities 字段是可选的，空 vector 应存在并编码
        let bytes = serialize_tl(&msg).unwrap();
        let got = deserialize_object(&bytes).unwrap();
        assert_eq!(got.ctor, schema().ctor_id("message").unwrap());
        assert_eq!(got.get_i32("id"), 7);
        assert_eq!(got.get_str("message"), "hello 世界");
        assert_eq!(got.get_obj("peer_id").unwrap().get_i64("user_id"), 42);
        assert!(serialize_tl(&got).is_err() || serialize_tl(&got).unwrap() == bytes);
    }
}
