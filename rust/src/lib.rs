//! telegram_core — Rust 核心（零第三方 crate 依赖）
//!
//! 职责：
//! 1. 动态加载 tdjson.dll（TDLib 1.8.72），托管账号生命周期：
//!    `tg_account_create` 建 TDLib client + 收事件线程 → `tg_poll_events` 批量交给 Dart；
//!    Dart 用 `tg_account_send` 发送任意 TDLib JSON 请求（`@extra` 关联响应）。
//! 2. 本地配置持久化（%LOCALAPPDATA%\Telegram\config.kv，键值 + 百分号转义）。
//! 3. 广告词过滤（`tg_adblock_check`：大小写不敏感子串匹配）。
//! 4. 轻量日志（logs\app.log）。
//!
//! 注意：导出函数全部用 `catch_unwind` 兜底，任何 panic 都转成错误码 / 空结果，
//! 不把 unwind 跨过 FFI 边界。

pub mod mtproto;

use std::collections::HashMap;
use std::ffi::{c_void, CStr, CString};
use std::fs;
use std::os::raw::c_char;
use std::path::PathBuf;
use std::ptr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::thread::JoinHandle;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

type Hmodule = *mut c_void;

#[cfg(target_os = "windows")]
#[link(name = "kernel32")]
extern "system" {
    fn LoadLibraryW(lpLibFileName: *const u16) -> Hmodule;
    fn GetProcAddress(hModule: Hmodule, lpProcName: *const u8) -> *mut c_void;
    fn SetDllDirectoryW(lpPathName: *const u16) -> i32;
    fn GetCurrentProcessId() -> u32;
}

#[cfg(target_os = "windows")]
#[link(name = "user32")]
extern "system" {
    fn SetWindowTextW(hWnd: *mut c_void, lpString: *const u16) -> i32;
    fn EnumWindows(lpEnumFunc: unsafe extern "system" fn(*mut c_void, *mut c_void) -> i32, lParam: *mut c_void) -> i32;
    fn GetWindowThreadProcessId(hWnd: *mut c_void, lpdwProcessId: *mut u32) -> u32;
    fn GetClassNameW(hWnd: *mut c_void, lpClassName: *mut u16, nMaxCount: i32) -> i32;
    fn IsWindowVisible(hWnd: *mut c_void) -> i32;
}

#[cfg(target_os = "windows")]
struct WindowLookup {
    pid: u32,
    class: Vec<u16>,
    found: *mut c_void,
}

#[cfg(target_os = "windows")]
unsafe extern "system" fn find_own_window_proc(hwnd: *mut c_void, lparam: *mut c_void) -> i32 {
    let ctx = &mut *(lparam as *mut WindowLookup);
    if IsWindowVisible(hwnd) == 0 {
        return 1;
    }
    let mut pid = 0u32;
    GetWindowThreadProcessId(hwnd, &mut pid);
    if pid != ctx.pid {
        return 1;
    }
    let mut buf = [0u16; 128];
    let len = GetClassNameW(hwnd, buf.as_mut_ptr(), buf.len() as i32);
    if len <= 0 {
        return 1;
    }
    if &buf[..len as usize] == ctx.class.as_slice() {
        ctx.found = hwnd;
        return 0;
    }
    1
}

#[cfg(unix)]
extern "C" {
    fn dlopen(filename: *const c_char, flag: i32) -> *mut c_void;
    fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
    fn dlerror() -> *const c_char;
}

#[cfg(target_os = "windows")]
const TD_LIB_NAME: &str = "tdjson.dll";
#[cfg(target_os = "linux")]
const TD_LIB_NAME: &str = "libtdjson.so";
#[cfg(target_os = "android")]
const TD_LIB_NAME: &str = "libtdjson.so";

#[cfg(target_os = "windows")]
const TD_SUBDIR: &str = "windows-x64";
#[cfg(target_os = "linux")]
const TD_SUBDIR: &str = "linux-x64";
#[cfg(target_os = "android")]
const TD_SUBDIR: &str = "android-arm64";

#[cfg(target_os = "android")]
const DEVICE_MODEL: &str = "Nagigram Android";
#[cfg(not(target_os = "android"))]
const DEVICE_MODEL: &str = "Nagigram Desktop";

#[cfg(target_os = "windows")]
const SYSTEM_VERSION: &str = "Windows 10";
#[cfg(target_os = "linux")]
const SYSTEM_VERSION: &str = "Linux";
#[cfg(target_os = "android")]
const SYSTEM_VERSION: &str = "Android";

static CLIENT_IDENTITY: Mutex<Option<(String, String, String)>> = Mutex::new(None);

fn client_identity() -> (String, String, String) {
    if let Ok(guard) = CLIENT_IDENTITY.lock() {
        if let Some(v) = guard.as_ref() {
            return v.clone();
        }
    }
    (
        DEVICE_MODEL.to_string(),
        SYSTEM_VERSION.to_string(),
        env!("CARGO_PKG_VERSION").to_string(),
    )
}

/// 设置 Telegram 会话列表中展示的设备信息（由 Dart 侧按真实平台与日期版本传入）。
#[no_mangle]
pub extern "C" fn tg_set_client_identity(
    device_model: *const c_char,
    system_version: *const c_char,
    application_version: *const c_char,
) -> i32 {
    let res = std::panic::catch_unwind(|| {
        let model = unsafe { cstr_to_string(device_model) }.unwrap_or_default().trim().to_string();
        let system = unsafe { cstr_to_string(system_version) }.unwrap_or_default().trim().to_string();
        let version = unsafe { cstr_to_string(application_version) }.unwrap_or_default().trim().to_string();
        if model.is_empty() || system.is_empty() || version.is_empty() {
            return -1;
        }
        match CLIENT_IDENTITY.lock() {
            Ok(mut guard) => {
                *guard = Some((model, system, version));
                0
            }
            Err(_) => -2,
        }
    });
    res.unwrap_or(-99)
}

#[derive(Clone, Copy)]
struct TdFns {
    create: unsafe extern "C" fn() -> *mut c_void,
    send: unsafe extern "C" fn(*mut c_void, *const c_char),
    receive: unsafe extern "C" fn(*mut c_void, f64) -> *const c_char,
    destroy: unsafe extern "C" fn(*mut c_void),
    set_log_verbosity: Option<unsafe extern "C" fn(i32)>,
    set_log_file_path: Option<unsafe extern "C" fn(*const c_char)>,
}

struct Account {
    client: usize,
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

struct Core {
    data_dir: String,
    config: HashMap<String, String>,
    td_fns: Option<TdFns>,
    accounts: HashMap<i64, Account>,
    next_handle: i64,
    last_error: String,
    /// 小写广告词规则（启用时才生效）
    rules: Vec<String>,
    rules_enabled: bool,
}

static CORE: OnceLock<Mutex<Core>> = OnceLock::new();
static EVENTS: OnceLock<Mutex<Vec<String>>> = OnceLock::new();
/// 宿主指定的本地库目录（Android：jniLibs 解包后的 nativeLibraryDir）。
static LIB_DIR: OnceLock<Mutex<String>> = OnceLock::new();

fn lib_dir_mutex() -> &'static Mutex<String> {
    LIB_DIR.get_or_init(|| Mutex::new(String::new()))
}

fn core_mutex() -> &'static Mutex<Core> {
    CORE.get_or_init(|| {
        Mutex::new(Core {
            data_dir: String::new(),
            config: HashMap::new(),
            td_fns: None,
            accounts: HashMap::new(),
            next_handle: 1,
            last_error: String::new(),
            rules: Vec::new(),
            rules_enabled: false,
        })
    })
}

fn events() -> &'static Mutex<Vec<String>> {
    EVENTS.get_or_init(|| Mutex::new(Vec::new()))
}

#[cfg(target_os = "windows")]
fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}

unsafe fn cstr_to_string(p: *const c_char) -> Option<String> {
    if p.is_null() {
        return None;
    }
    Some(CStr::from_ptr(p).to_string_lossy().into_owned())
}

fn json_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 8);
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out
}

fn pct_encode(s: &str) -> String {
    s.replace('%', "%25").replace('\n', "%0A").replace('\r', "%0D")
}

fn pct_decode(s: &str) -> String {
    let bytes = s.as_bytes();
    let mut out: Vec<u8> = Vec::with_capacity(bytes.len());
    let mut i = 0usize;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            let h = (bytes[i + 1] as char).to_digit(16);
            let l = (bytes[i + 2] as char).to_digit(16);
            if let (Some(h), Some(l)) = (h, l) {
                out.push(((h << 4) | l) as u8);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn config_path(data_dir: &str) -> PathBuf {
    PathBuf::from(data_dir).join("config.kv")
}

fn load_config(data_dir: &str) -> HashMap<String, String> {
    let mut map = HashMap::new();
    if let Ok(text) = fs::read_to_string(config_path(data_dir)) {
        for line in text.lines() {
            if let Some((k, v)) = line.split_once('=') {
                let k = k.trim();
                if !k.is_empty() {
                    map.insert(k.to_string(), pct_decode(v));
                }
            }
        }
    }
    map
}

fn save_config(data_dir: &str, map: &HashMap<String, String>) -> bool {
    let path = config_path(data_dir);
    let tmp = PathBuf::from(data_dir).join("config.kv.tmp");
    let mut text = String::new();
    let mut keys: Vec<&String> = map.keys().collect();
    keys.sort();
    for k in keys {
        text.push_str(k);
        text.push('=');
        text.push_str(&pct_encode(&map[k]));
        text.push('\n');
    }
    if fs::write(&tmp, text.as_bytes()).is_err() {
        return false;
    }
    let _ = fs::remove_file(&path);
    fs::rename(&tmp, &path).is_ok()
}

fn refresh_rules(core: &mut Core) {
    core.rules_enabled = matches!(core.config.get("adblock_enabled").map(|s| s.as_str()), Some("true") | Some("1"));
    let mut rules: Vec<String> = Vec::new();
    if let Some(raw) = core.config.get("adblock_rules") {
        for line in raw.split('\n') {
            let t = line.trim();
            if !t.is_empty() {
                rules.push(t.to_lowercase());
            }
        }
    }
    core.rules = rules;
}

fn set_last_error(core: &mut Core, msg: &str) {
    core.last_error = msg.to_string();
}

fn sym<T>(h: Hmodule, name: &str) -> Result<T, String> {
    let c = CString::new(name).map_err(|_| "bad symbol name".to_string())?;
    let p = unsafe {
        #[cfg(target_os = "windows")]
        {
            GetProcAddress(h, c.as_ptr() as *const u8)
        }
        #[cfg(unix)]
        {
            dlerror();
            let p = dlsym(h, c.as_ptr());
            if p.is_null() && !dlerror().is_null() {
                return Err(format!("tdjson missing symbol: {name}"));
            }
            p
        }
    };
    if p.is_null() {
        return Err(format!("tdjson missing symbol: {name}"));
    }
    Ok(unsafe { std::mem::transmute_copy::<*mut c_void, T>(&p) })
}

fn load_tdlib(data_dir: &str) -> Result<TdFns, String> {
    let mut candidates: Vec<PathBuf> = Vec::new();
    if let Ok(g) = lib_dir_mutex().lock() {
        if !g.trim().is_empty() {
            candidates.push(PathBuf::from(&*g).join(TD_LIB_NAME));
        }
    }
    if let Ok(d) = std::env::var("TG_TDLIB_DIR") {
        candidates.push(PathBuf::from(d).join(TD_LIB_NAME));
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            candidates.push(dir.join(TD_LIB_NAME));
            candidates.push(dir.join("lib").join(TD_LIB_NAME));
            candidates.push(dir.join("third_party").join("tdlib").join(TD_SUBDIR).join(TD_LIB_NAME));
        }
    }
    if let Ok(cwd) = std::env::current_dir() {
        candidates.push(cwd.join(TD_LIB_NAME));
        candidates.push(cwd.join("lib").join(TD_LIB_NAME));
        candidates.push(cwd.join("third_party").join("tdlib").join(TD_SUBDIR).join(TD_LIB_NAME));
    }
    candidates.push(PathBuf::from(TD_LIB_NAME));

    let mut module: Hmodule = ptr::null_mut();
    let mut last_err = String::new();
    for cand in &candidates {
        if cand.is_absolute() && !cand.exists() {
            continue;
        }
        #[cfg(target_os = "windows")]
        {
            if let Some(dir) = cand.parent() {
                if !dir.as_os_str().is_empty() && dir.is_absolute() {
                    let w = wide(&dir.to_string_lossy());
                    unsafe { SetDllDirectoryW(w.as_ptr()) };
                }
            }
            let w = wide(&cand.to_string_lossy());
            let h = unsafe { LoadLibraryW(w.as_ptr()) };
            if !h.is_null() {
                module = h;
                break;
            }
            last_err = format!("{} 加载失败", cand.display());
        }
        #[cfg(unix)]
        {
            if let Ok(c) = CString::new(cand.to_string_lossy().as_bytes()) {
                // RTLD_NOW = 2，RTLD_LOCAL = 0（Linux / Android 一致）。
                let h = unsafe { dlopen(c.as_ptr(), 2) };
                if !h.is_null() {
                    module = h;
                    break;
                }
                let e = unsafe { dlerror() };
                let detail = if e.is_null() {
                    String::new()
                } else {
                    unsafe { CStr::from_ptr(e) }.to_string_lossy().into_owned()
                };
                last_err = format!("{} 加载失败 {detail}", cand.display());
            }
        }
    }
    if module.is_null() {
        let hint = if cfg!(target_os = "windows") {
            "请确认 tdjson.dll 与依赖 DLL 位于程序目录"
        } else if cfg!(target_os = "android") {
            "请确认 libtdjson.so 已打包进 APK 的 jniLibs"
        } else {
            "请确认 libtdjson.so 及其依赖位于程序 lib 目录"
        };
        return Err(format!("{TD_LIB_NAME} 未能加载（{last_err}）；{hint}"));
    }

    let fns = TdFns {
        create: sym(module, "td_json_client_create")?,
        send: sym(module, "td_json_client_send")?,
        receive: sym(module, "td_json_client_receive")?,
        destroy: sym(module, "td_json_client_destroy")?,
        set_log_verbosity: sym(module, "td_set_log_verbosity_level").ok(),
        set_log_file_path: sym(module, "td_set_log_file_path").ok(),
    };

    // 日志：只写文件，收敛到 warning 级，避免控制台噪声
    if let Some(set_level) = fns.set_log_verbosity {
        unsafe { set_level(2) };
    }
    if let Some(set_path) = fns.set_log_file_path {
        if !data_dir.is_empty() {
            let log_path = PathBuf::from(data_dir).join("logs").join("tdlib.log");
            if let Ok(c) = CString::new(log_path.to_string_lossy().as_bytes()) {
                unsafe { set_path(c.as_ptr()) };
            }
        }
    }
    Ok(fns)
}

fn append_log(data_dir: &str, line: &str) {
    if data_dir.is_empty() {
        return;
    }
    let ts = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    let path = PathBuf::from(data_dir).join("logs").join("app.log");
    if let Ok(mut f) = fs::OpenOptions::new().create(true).append(true).open(path) {
        use std::io::Write;
        let _ = writeln!(f, "[{ts}] {line}");
    }
}

// ───────────────────────────── exports ─────────────────────────────

static VERSION_C: &[u8] = b"0.1.0\0";

#[no_mangle]
pub extern "C" fn tg_core_version() -> *const c_char {
    VERSION_C.as_ptr() as *const c_char
}

#[no_mangle]
pub extern "C" fn tg_alloc(len: usize) -> *mut u8 {
    let v = vec![0u8; len];
    let boxed = v.into_boxed_slice();
    Box::into_raw(boxed) as *mut u8
}

#[no_mangle]
pub extern "C" fn tg_free_buf(ptr: *mut u8, len: usize) {
    if ptr.is_null() {
        return;
    }
    let res = std::panic::catch_unwind(|| unsafe {
        let raw = ptr::slice_from_raw_parts_mut(ptr, len);
        drop(Box::from_raw(raw));
    });
    let _ = res;
}

#[no_mangle]
pub extern "C" fn tg_free_string(ptr: *mut c_char) {
    if ptr.is_null() {
        return;
    }
    let res = std::panic::catch_unwind(|| unsafe {
        drop(CString::from_raw(ptr));
    });
    let _ = res;
}

#[no_mangle]
pub extern "C" fn tg_init(data_dir: *const c_char) -> i32 {
    let res = std::panic::catch_unwind(|| {
        let dir = match unsafe { cstr_to_string(data_dir) } {
            Some(s) if !s.trim().is_empty() => s,
            _ => return -1,
        };
        if fs::create_dir_all(&dir).is_err() {
            return -2;
        }
        let _ = fs::create_dir_all(PathBuf::from(&dir).join("logs"));
        let config = load_config(&dir);
        let td_res = load_tdlib(&dir);
        let mut core = match core_mutex().lock() {
            Ok(g) => g,
            Err(_) => return -3,
        };
        core.data_dir = dir;
        core.config = config;
        refresh_rules(&mut core);
        match td_res {
            Ok(f) => {
                core.td_fns = Some(f);
                core.last_error.clear();
            }
            Err(e) => {
                core.td_fns = None;
                set_last_error(&mut core, &e);
            }
        }
        0
    });
    res.unwrap_or(-99)
}

/// 指定本地库目录（Android：nativeLibraryDir；Windows/Linux 可不调用，默认查程序目录与 lib/）。
#[no_mangle]
pub extern "C" fn tg_set_lib_dir(dir: *const c_char) -> i32 {
    let res = std::panic::catch_unwind(|| {
        let d = unsafe { cstr_to_string(dir) }.unwrap_or_default();
        if d.trim().is_empty() {
            return -1;
        }
        let mut g = match lib_dir_mutex().lock() {
            Ok(g) => g,
            Err(_) => return -2,
        };
        *g = d;
        0
    });
    res.unwrap_or(-99)
}

#[no_mangle]
pub extern "C" fn tg_tdlib_available() -> i32 {
    match core_mutex().lock() {
        Ok(g) => {
            if g.td_fns.is_some() {
                1
            } else {
                0
            }
        }
        Err(_) => -1,
    }
}

#[no_mangle]
pub extern "C" fn tg_last_error() -> *mut c_char {
    let msg = match core_mutex().lock() {
        Ok(g) => g.last_error.clone(),
        Err(_) => "core lock poisoned".to_string(),
    };
    CString::new(msg).unwrap_or_else(|_| CString::new("error").unwrap()).into_raw()
}

#[no_mangle]
pub extern "C" fn tg_log(msg: *const c_char) {
    let _ = std::panic::catch_unwind(|| {
        let text = unsafe { cstr_to_string(msg) }.unwrap_or_default();
        if let Ok(g) = core_mutex().lock() {
            append_log(&g.data_dir, &text);
        }
    });
}

#[no_mangle]
pub extern "C" fn tg_config_set(key: *const c_char, value: *const c_char) -> i32 {
    let res = std::panic::catch_unwind(|| {
        let k = match unsafe { cstr_to_string(key) } {
            Some(s) if !s.is_empty() => s,
            _ => return -1,
        };
        let v = unsafe { cstr_to_string(value) }.unwrap_or_default();
        let mut core = match core_mutex().lock() {
            Ok(g) => g,
            Err(_) => return -2,
        };
        if core.data_dir.is_empty() {
            return -3;
        }
        core.config.insert(k.clone(), v);
        refresh_rules(&mut core);
        let saved = save_config(&core.data_dir, &core.config);
        if !saved {
            set_last_error(&mut core, "配置写入失败（config.kv）");
        }
        if saved {
            0
        } else {
            -4
        }
    });
    res.unwrap_or(-99)
}

#[no_mangle]
pub extern "C" fn tg_get_config() -> *mut c_char {
    let res = std::panic::catch_unwind(|| {
        let core = match core_mutex().lock() {
            Ok(g) => g,
            Err(_) => return CString::new("{}").unwrap().into_raw(),
        };
        let mut out = String::from("{");
        let mut keys: Vec<&String> = core.config.keys().collect();
        keys.sort();
        for (i, k) in keys.iter().enumerate() {
            if i > 0 {
                out.push(',');
            }
            out.push('"');
            out.push_str(&json_escape(k));
            out.push_str("\":\"");
            out.push_str(&json_escape(&core.config[*k]));
            out.push('"');
        }
        out.push('}');
        CString::new(out).unwrap_or_else(|_| CString::new("{}").unwrap()).into_raw()
    });
    res.unwrap_or_else(|_| CString::new("{}").unwrap().into_raw())
}

#[no_mangle]
pub extern "C" fn tg_adblock_check(text: *const c_char) -> i32 {
    let res = std::panic::catch_unwind(|| {
        let txt = unsafe { cstr_to_string(text) }.unwrap_or_default();
        if txt.is_empty() {
            return 0;
        }
        let core = match core_mutex().lock() {
            Ok(g) => g,
            Err(_) => return 0,
        };
        if !core.rules_enabled || core.rules.is_empty() {
            return 0;
        }
        let lower = txt.to_lowercase();
        for r in &core.rules {
            if !r.is_empty() && lower.contains(r.as_str()) {
                return 1;
            }
        }
        0
    });
    res.unwrap_or(0)
}

#[no_mangle]
pub extern "C" fn tg_account_create(
    api_id: i64,
    api_hash: *const c_char,
    account_key: *const c_char,
) -> i64 {
    let res = std::panic::catch_unwind(|| {
        let hash = unsafe { cstr_to_string(api_hash) }.unwrap_or_default();
        let raw_key = unsafe { cstr_to_string(account_key) }.unwrap_or_default();
        let clean_key: String = raw_key
            .chars()
            .filter(|c| c.is_ascii_alphanumeric() || *c == '-' || *c == '_')
            .collect();
        let key = if clean_key.is_empty() { "main".to_string() } else { clean_key };

        let mut core = match core_mutex().lock() {
            Ok(g) => g,
            Err(_) => return -1,
        };
        if core.data_dir.is_empty() {
            set_last_error(&mut core, "core 未初始化");
            return -1;
        }
        let fns = match core.td_fns {
            Some(f) => f,
            None => return -1,
        };
        if api_id <= 0 || hash.is_empty() {
            set_last_error(&mut core, "缺少 api_id / api_hash");
            return -2;
        }
        let db_dir = PathBuf::from(&core.data_dir).join("accounts").join(&key).join("td");
        let files_dir = PathBuf::from(&core.data_dir).join("accounts").join(&key).join("files");
        if fs::create_dir_all(&db_dir).is_err() || fs::create_dir_all(&files_dir).is_err() {
            set_last_error(&mut core, "账号数据目录创建失败");
            return -2;
        }

        let client = unsafe { (fns.create)() };
        if client.is_null() {
            set_last_error(&mut core, "TDLib client 创建失败");
            return -2;
        }

        // TDLib 1.8.72 的 setTdlibParameters 使用扁平字段；旧版示例的 parameters 包装层会被忽略，
        // 导致 api_id / api_hash 永远缺失并报 "Valid api_id must be provided"。
        let (device_model, system_version, application_version) = client_identity();
        let req = format!(
            "{{\"@type\":\"setTdlibParameters\",\
             \"database_directory\":\"{}\",\"files_directory\":\"{}\",\"database_encryption_key\":\"\",\
             \"use_file_database\":true,\"use_chat_info_database\":true,\"use_message_database\":true,\
             \"use_secret_chats\":true,\"api_id\":{},\"api_hash\":\"{}\",\
             \"system_language_code\":\"zh-hans\",\"device_model\":\"{}\",\
             \"system_version\":\"{}\",\"application_version\":\"{}\",\
             \"enable_storage_optimizer\":true}}",
            json_escape(&db_dir.to_string_lossy()),
            json_escape(&files_dir.to_string_lossy()),
            api_id,
            json_escape(&hash),
            json_escape(&device_model),
            json_escape(&system_version),
            json_escape(&application_version),
        );
        unsafe {
            if let Ok(c) = CString::new(req) {
                (fns.send)(client, c.as_ptr());
            }
        }

        let handle = core.next_handle;
        core.next_handle += 1;
        let stop = Arc::new(AtomicBool::new(false));
        let stop_thread = Arc::clone(&stop);
        let client_usize = client as usize;
        let receive_fn = fns.receive;
        let spawn_res = std::thread::Builder::new()
            .name(format!("td-account-{handle}"))
            .spawn(move || {
                let cli = client_usize as *mut c_void;
                loop {
                    if stop_thread.load(Ordering::Relaxed) {
                        break;
                    }
                    let p = unsafe { receive_fn(cli, 0.25) };
                    if p.is_null() {
                        continue;
                    }
                    let raw = unsafe { CStr::from_ptr(p) }.to_string_lossy();
                    let envelope = format!("{{\"h\":{handle},\"d\":{raw}}}");
                    if let Ok(mut q) = events().lock() {
                        q.push(envelope);
                        if q.len() > 30000 {
                            let drop_n = q.len() - 20000;
                            q.drain(0..drop_n);
                        }
                    }
                }
            });
        let thread = match spawn_res {
            Ok(t) => t,
            Err(_) => {
                unsafe { (fns.destroy)(client) };
                set_last_error(&mut core, "TDLib 事件线程创建失败");
                return -3;
            }
        };
        core.accounts.insert(
            handle,
            Account {
                client: client as usize,
                stop,
                thread: Some(thread),
            },
        );
        let log_line = format!("account_create handle={handle} key={key} api_id={api_id}");
        append_log(&core.data_dir, &log_line);
        handle
    });
    res.unwrap_or(-99)
}

#[no_mangle]
pub extern "C" fn tg_account_send(handle: i64, request: *const c_char) -> i32 {
    let res = std::panic::catch_unwind(|| {
        let req = match unsafe { cstr_to_string(request) } {
            Some(s) if !s.is_empty() => s,
            _ => return -1,
        };
        let core = match core_mutex().lock() {
            Ok(g) => g,
            Err(_) => return -2,
        };
        let fns = match core.td_fns {
            Some(f) => f,
            None => return -3,
        };
        let acc = match core.accounts.get(&handle) {
            Some(a) => a,
            None => return -4,
        };
        let c = match CString::new(req) {
            Ok(c) => c,
            Err(_) => return -5,
        };
        unsafe { (fns.send)(acc.client as *mut c_void, c.as_ptr()) };
        0
    });
    res.unwrap_or(-99)
}

#[no_mangle]
pub extern "C" fn tg_account_destroy(handle: i64) -> i32 {
    let res = std::panic::catch_unwind(|| {
        let mut core = match core_mutex().lock() {
            Ok(g) => g,
            Err(_) => return -1,
        };
        let fns = match core.td_fns {
            Some(f) => f,
            None => return -2,
        };
        let mut acc = match core.accounts.remove(&handle) {
            Some(a) => a,
            None => return -3,
        };
        acc.stop.store(true, Ordering::Relaxed);
        let close = CString::new("{\"@type\":\"close\"}").unwrap();
        unsafe { (fns.send)(acc.client as *mut c_void, close.as_ptr()) };
        if let Some(t) = acc.thread.take() {
            let _ = t.join();
        }
        unsafe { (fns.destroy)(acc.client as *mut c_void) };
        append_log(&core.data_dir, &format!("account_destroy handle={handle}"));
        0
    });
    res.unwrap_or(-99)
}

#[no_mangle]
pub extern "C" fn tg_poll_events() -> *mut c_char {
    let res = std::panic::catch_unwind(|| {
        let mut q = match events().lock() {
            Ok(g) => g,
            Err(_) => return CString::new("[]").unwrap().into_raw(),
        };
        let n = q.len().min(400);
        if n == 0 {
            return CString::new("[]").unwrap().into_raw();
        }
        let items: Vec<String> = q.drain(0..n).collect();
        let out = format!("[{}]", items.join(","));
        CString::new(out).unwrap_or_else(|_| CString::new("[]").unwrap()).into_raw()
    });
    res.unwrap_or_else(|_| CString::new("[]").unwrap().into_raw())
}

/// 修改当前 Flutter 窗口标题（Flutter Windows runner 的窗口类名固定为 FLUTTER_RUNNER_WIN32_WINDOW）。
/// 找不到窗口时返回 0，调用方可重试。
#[no_mangle]
pub extern "C" fn tg_set_window_title(title: *const c_char) -> i32 {
    #[cfg(target_os = "windows")]
    {
        let res = std::panic::catch_unwind(|| {
            let text = unsafe { cstr_to_string(title) }.unwrap_or_default();
            let class = wide("FLUTTER_RUNNER_WIN32_WINDOW");
            // 只查找当前进程的可见 Flutter 窗口：其它 Flutter 应用（例如 Hiddify）
            // 可能也有同窗口类的隐藏 / 可见窗口，FindWindowW 会改错窗口标题。
            let mut ctx = WindowLookup {
                pid: unsafe { GetCurrentProcessId() },
                class: class[..class.len().saturating_sub(1)].to_vec(),
                found: ptr::null_mut(),
            };
            unsafe {
                EnumWindows(find_own_window_proc, &mut ctx as *mut WindowLookup as *mut c_void);
            }
            let hwnd = ctx.found;
            if hwnd.is_null() {
                return 0;
            }
            let w = wide(&text);
            let ok = unsafe { SetWindowTextW(hwnd, w.as_ptr()) };
            if ok != 0 {
                1
            } else {
                0
            }
        });
        res.unwrap_or(0)
    }
    #[cfg(not(target_os = "windows"))]
    {
        // Linux 窗口标题由 GTK runner 设置；Android 没有窗口标题概念。
        let _ = title;
        0
    }
}

/// 给 Dart `tg_account_destroy` 之前的自检用：返回当前账号数量。
#[no_mangle]
pub extern "C" fn tg_account_count() -> i32 {
    match core_mutex().lock() {
        Ok(g) => g.accounts.len() as i32,
        Err(_) => -1,
    }
}

// 让编译器别抱怨 Duration 未用（保留给后续超时/心跳能力）
#[allow(dead_code)]
fn _keep(_: Duration) {}