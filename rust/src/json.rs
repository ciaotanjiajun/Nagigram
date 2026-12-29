//! 零依赖轻量 JSON 解析 / 构造，用于与现有 Flutter 侧 TDLib JSON 协议兼容。

use std::fmt::Write as _;

#[derive(Clone, Debug, PartialEq)]
pub enum Json {
    Null,
    Bool(bool),
    Int(i64),
    Float(f64),
    Str(String),
    Arr(Vec<Json>),
    Obj(Vec<(String, Json)>),
}

impl Json {
    pub fn obj(fields: Vec<(&str, Json)>) -> Json {
        Json::Obj(fields.into_iter().map(|(k, v)| (k.to_string(), v)).collect())
    }

    pub fn obj_owned(fields: Vec<(String, Json)>) -> Json {
        Json::Obj(fields)
    }

    pub fn from<T: Into<Json>>(v: T) -> Json {
        v.into()
    }

    pub fn get(&self, key: &str) -> Option<&Json> {
        match self {
            Json::Obj(m) => m.iter().find(|(k, _)| k == key).map(|(_, v)| v),
            _ => None,
        }
    }

    pub fn as_str(&self) -> Option<&str> {
        match self {
            Json::Str(s) => Some(s),
            _ => None,
        }
    }

    pub fn as_i64(&self) -> Option<i64> {
        match self {
            Json::Int(v) => Some(*v),
            Json::Float(v) => Some(*v as i64),
            Json::Str(s) => s.parse::<i64>().ok(),
            Json::Bool(b) => Some(*b as i64),
            _ => None,
        }
    }

    pub fn as_f64(&self) -> Option<f64> {
        match self {
            Json::Int(v) => Some(*v as f64),
            Json::Float(v) => Some(*v),
            _ => None,
        }
    }

    pub fn as_bool(&self) -> Option<bool> {
        match self {
            Json::Bool(b) => Some(*b),
            Json::Int(v) => Some(*v != 0),
            _ => None,
        }
    }

    pub fn as_arr(&self) -> Option<&[Json]> {
        match self {
            Json::Arr(v) => Some(v),
            _ => None,
        }
    }

    pub fn as_obj(&self) -> Option<&[(String, Json)]> {
        match self {
            Json::Obj(v) => Some(v),
            _ => None,
        }
    }

    /// 取字符串字段，兼容字符串与 TDLib 旧式对象 `{"text": "..."}`。
    pub fn text_of(&self, key: &str) -> String {
        match self.get(key) {
            Some(Json::Str(s)) => s.clone(),
            Some(Json::Obj(_)) => self
                .get(key)
                .and_then(|v| v.get("text"))
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string(),
            _ => String::new(),
        }
    }

    pub fn set(&mut self, key: &str, value: Json) {
        if let Json::Obj(m) = self {
            if let Some((_, v)) = m.iter_mut().find(|(k, _)| k == key) {
                *v = value;
            } else {
                m.push((key.to_string(), value));
            }
        }
    }

    pub fn remove(&mut self, key: &str) -> Option<Json> {
        if let Json::Obj(m) = self {
            if let Some(pos) = m.iter().position(|(k, _)| k == key) {
                return Some(m.remove(pos).1);
            }
        }
        None
    }

    pub fn to_json_string(&self) -> String {
        let mut out = String::new();
        self.write_json(&mut out);
        out
    }

    fn write_json(&self, out: &mut String) {
        match self {
            Json::Null => out.push_str("null"),
            Json::Bool(b) => out.push_str(if *b { "true" } else { "false" }),
            Json::Int(v) => {
                let _ = write!(out, "{v}");
            }
            Json::Float(v) => {
                if v.is_finite() {
                    let _ = write!(out, "{v}");
                } else {
                    out.push_str("0");
                }
            }
            Json::Str(s) => write_json_string(s, out),
            Json::Arr(items) => {
                out.push('[');
                for (i, item) in items.iter().enumerate() {
                    if i > 0 {
                        out.push(',');
                    }
                    item.write_json(out);
                }
                out.push(']');
            }
            Json::Obj(fields) => {
                out.push('{');
                for (i, (k, v)) in fields.iter().enumerate() {
                    if i > 0 {
                        out.push(',');
                    }
                    write_json_string(k, out);
                    out.push(':');
                    v.write_json(out);
                }
                out.push('}');
            }
        }
    }
}

pub fn write_json_string(s: &str, out: &mut String) {
    out.push('"');
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{08}' => out.push_str("\\b"),
            '\u{0c}' => out.push_str("\\f"),
            c if (c as u32) < 0x20 => {
                let _ = write!(out, "\\u{:04x}", c as u32);
            }
            c => out.push(c),
        }
    }
    out.push('"');
}

impl From<bool> for Json {
    fn from(v: bool) -> Self {
        Json::Bool(v)
    }
}
impl From<i32> for Json {
    fn from(v: i32) -> Self {
        Json::Int(v as i64)
    }
}
impl From<i64> for Json {
    fn from(v: i64) -> Self {
        Json::Int(v)
    }
}
impl From<usize> for Json {
    fn from(v: usize) -> Self {
        Json::Int(v as i64)
    }
}
impl From<f64> for Json {
    fn from(v: f64) -> Self {
        Json::Float(v)
    }
}
impl From<&str> for Json {
    fn from(v: &str) -> Self {
        Json::Str(v.to_string())
    }
}
impl From<String> for Json {
    fn from(v: String) -> Self {
        Json::Str(v)
    }
}
impl From<Vec<Json>> for Json {
    fn from(v: Vec<Json>) -> Self {
        Json::Arr(v)
    }
}
impl<T: Into<Json>> From<Option<T>> for Json {
    fn from(v: Option<T>) -> Self {
        match v {
            Some(x) => x.into(),
            None => Json::Null,
        }
    }
}

struct Parser<'a> {
    bytes: &'a [u8],
    pos: usize,
}

impl<'a> Parser<'a> {
    fn new(s: &'a str) -> Self {
        Self {
            bytes: s.as_bytes(),
            pos: 0,
        }
    }

    fn skip_ws(&mut self) {
        while self.pos < self.bytes.len() {
            match self.bytes[self.pos] {
                b' ' | b'\n' | b'\r' | b'\t' => self.pos += 1,
                _ => break,
            }
        }
    }

    fn peek(&self) -> Option<u8> {
        self.bytes.get(self.pos).copied()
    }

    fn next(&mut self) -> Option<u8> {
        let b = self.peek()?;
        self.pos += 1;
        Some(b)
    }

    fn parse_value(&mut self) -> Result<Json, String> {
        self.skip_ws();
        let c = self.peek().ok_or_else(|| "JSON 意外结束".to_string())?;
        match c {
            b'{' => self.parse_obj(),
            b'[' => self.parse_arr(),
            b'"' => Ok(Json::Str(self.parse_string()?)),
            b't' => {
                self.expect_literal("true")?;
                Ok(Json::Bool(true))
            }
            b'f' => {
                self.expect_literal("false")?;
                Ok(Json::Bool(false))
            }
            b'n' => {
                self.expect_literal("null")?;
                Ok(Json::Null)
            }
            b'-' | b'0'..=b'9' => self.parse_number(),
            _ => Err(format!("JSON 非法字符：{}", c as char)),
        }
    }

    fn expect_literal(&mut self, lit: &str) -> Result<(), String> {
        if self.bytes[self.pos..].starts_with(lit.as_bytes()) {
            self.pos += lit.len();
            Ok(())
        } else {
            Err(format!("期望 {lit}"))
        }
    }

    fn parse_obj(&mut self) -> Result<Json, String> {
        self.pos += 1;
        let mut fields = Vec::new();
        self.skip_ws();
        if self.peek() == Some(b'}') {
            self.pos += 1;
            return Ok(Json::Obj(fields));
        }
        loop {
            self.skip_ws();
            if self.peek() != Some(b'"') {
                return Err("JSON 对象键必须是字符串".into());
            }
            let key = self.parse_string()?;
            self.skip_ws();
            if self.next() != Some(b':') {
                return Err("JSON 对象缺少冒号".into());
            }
            let val = self.parse_value()?;
            fields.push((key, val));
            self.skip_ws();
            match self.next() {
                Some(b',') => continue,
                Some(b'}') => break,
                _ => return Err("JSON 对象缺少逗号或右括号".into()),
            }
        }
        Ok(Json::Obj(fields))
    }

    fn parse_arr(&mut self) -> Result<Json, String> {
        self.pos += 1;
        let mut items = Vec::new();
        self.skip_ws();
        if self.peek() == Some(b']') {
            self.pos += 1;
            return Ok(Json::Arr(items));
        }
        loop {
            items.push(self.parse_value()?);
            self.skip_ws();
            match self.next() {
                Some(b',') => continue,
                Some(b']') => break,
                _ => return Err("JSON 数组缺少逗号或右括号".into()),
            }
        }
        Ok(Json::Arr(items))
    }

    fn parse_string(&mut self) -> Result<String, String> {
        if self.next() != Some(b'"') {
            return Err("JSON 字符串缺少引号".into());
        }
        let mut out = String::new();
        loop {
            let b = self.next().ok_or_else(|| "JSON 字符串未闭合".to_string())?;
            match b {
                b'"' => break,
                b'\\' => {
                    let esc = self.next().ok_or_else(|| "JSON 转义不完整".to_string())?;
                    match esc {
                        b'"' => out.push('"'),
                        b'\\' => out.push('\\'),
                        b'/' => out.push('/'),
                        b'b' => out.push('\u{08}'),
                        b'f' => out.push('\u{0c}'),
                        b'n' => out.push('\n'),
                        b'r' => out.push('\r'),
                        b't' => out.push('\t'),
                        b'u' => {
                            let code = self.parse_hex4()?;
                            if (0xD800..=0xDBFF).contains(&code) {
                                if self.next() != Some(b'\\') || self.next() != Some(b'u') {
                                    return Err("JSON 代理对不完整".into());
                                }
                                let low = self.parse_hex4()?;
                                if !(0xDC00..=0xDFFF).contains(&low) {
                                    return Err("JSON 代理对非法".into());
                                }
                                let cp = 0x10000
                                    + (((code - 0xD800) as u32) << 10)
                                    + (low - 0xDC00) as u32;
                                out.push(char::from_u32(cp).ok_or("JSON 码点非法")?);
                            } else {
                                out.push(char::from_u32(code as u32).ok_or("JSON 码点非法")?);
                            }
                        }
                        _ => return Err("JSON 非法转义".into()),
                    }
                }
                _ => {
                    // UTF-8 多字节序列
                    let start = self.pos - 1;
                    let len = if b < 0x80 {
                        1
                    } else if b >> 5 == 0b110 {
                        2
                    } else if b >> 4 == 0b1110 {
                        3
                    } else if b >> 3 == 0b11110 {
                        4
                    } else {
                        return Err("JSON 字符串 UTF-8 非法".into());
                    };
                    if start + len > self.bytes.len() {
                        return Err("JSON 字符串 UTF-8 截断".into());
                    }
                    let s = std::str::from_utf8(&self.bytes[start..start + len])
                        .map_err(|_| "JSON 字符串 UTF-8 非法".to_string())?;
                    out.push_str(s);
                    self.pos = start + len;
                }
            }
        }
        Ok(out)
    }

    fn parse_hex4(&mut self) -> Result<u16, String> {
        let mut v = 0u16;
        for _ in 0..4 {
            let b = self.next().ok_or_else(|| "JSON \\u 转义不完整".to_string())?;
            let d = (b as char).to_digit(16).ok_or_else(|| "JSON \\u 非法".to_string())? as u16;
            v = (v << 4) | d;
        }
        Ok(v)
    }

    fn parse_number(&mut self) -> Result<Json, String> {
        let start = self.pos;
        if self.peek() == Some(b'-') {
            self.pos += 1;
        }
        while matches!(self.peek(), Some(b'0'..=b'9')) {
            self.pos += 1;
        }
        let mut is_float = false;
        if self.peek() == Some(b'.') {
            is_float = true;
            self.pos += 1;
            while matches!(self.peek(), Some(b'0'..=b'9')) {
                self.pos += 1;
            }
        }
        if matches!(self.peek(), Some(b'e' | b'E')) {
            is_float = true;
            self.pos += 1;
            if matches!(self.peek(), Some(b'+' | b'-')) {
                self.pos += 1;
            }
            while matches!(self.peek(), Some(b'0'..=b'9')) {
                self.pos += 1;
            }
        }
        let s = std::str::from_utf8(&self.bytes[start..self.pos]).map_err(|_| "数字非法")?;
        if is_float {
            s.parse::<f64>()
                .map(Json::Float)
                .map_err(|_| "JSON 浮点数非法".into())
        } else {
            match s.parse::<i64>() {
                Ok(v) => Ok(Json::Int(v)),
                Err(_) => s
                    .parse::<f64>()
                    .map(Json::Float)
                    .map_err(|_| "JSON 整数非法".into()),
            }
        }
    }
}

pub fn parse_json(s: &str) -> Result<Json, String> {
    let mut p = Parser::new(s);
    let v = p.parse_value()?;
    p.skip_ws();
    if p.pos != p.bytes.len() {
        return Err("JSON 末尾存在多余内容".into());
    }
    Ok(v)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_nested_and_unicode() {
        let s = r#"{"@type":"sendMessage","text":"你好\n世界","n":-12,"ok":true,"arr":[1,2.5,null],"emoji":"\ud83d\ude00"}"#;
        let v = parse_json(s).unwrap();
        assert_eq!(v.get("@type").and_then(|x| x.as_str()), Some("sendMessage"));
        assert_eq!(v.get("text").and_then(|x| x.as_str()), Some("你好\n世界"));
        assert_eq!(v.get("n").and_then(|x| x.as_i64()), Some(-12));
        assert_eq!(v.get("ok").and_then(|x| x.as_bool()), Some(true));
        assert_eq!(v.get("emoji").and_then(|x| x.as_str()), Some("😀"));
        let round = parse_json(&v.to_json_string()).unwrap();
        assert_eq!(round, v);
    }

    #[test]
    fn escape_roundtrip() {
        let v = Json::obj(vec![
            ("a", "quote\" slash\\ newline\n".into()),
            ("b", 42i64.into()),
        ]);
        let s = v.to_json_string();
        assert_eq!(parse_json(&s).unwrap(), v);
    }
}
