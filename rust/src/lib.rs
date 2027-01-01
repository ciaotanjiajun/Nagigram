//! telegram_core — Rust 核心（零第三方 crate 依赖）
//!
//! 职责：
//! 1. 内置自研 Rust MTProto 2.0 协议层并托管账号生命周期：
//!    `tg_account_create` 建账号会话 + 收事件线程 → `tg_poll_events` 批量交给 Dart；
//!    Dart 用 `tg_account_send` 发送 JSON 请求（`@extra` 关联响应）。
//! 2. 本地配置持久化（%LOCALAPPDATA%\Telegram\config.kv，键值 + 百分号转义）。
//! 3. 广告词过滤（`tg_adblock_check`：大小写不敏感子串匹配）。
//! 4. 轻量日志（logs\app.log）。
//!
//! 注意：导出函数全部用 `catch_unwind` 兜底，任何 panic 都转成错误码 / 空结果，
//! 不把 unwind 跨过 FFI 边界。

pub mod calls;
pub mod json;
pub mod mtproto;
pub mod native;
pub mod push;

use std::collections::HashMap;
use std::ffi::{c_void, CStr, CString};
use std::fs;
use std::os::raw::c_char;
use std::path::PathBuf;
use std::ptr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Sender};
use std::sync::{Arc, Mutex, OnceLock};
use std::thread::JoinHandle;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

#[cfg(target_os = "windows")]
#[link(name = "kernel32")]
extern "system" {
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

struct Account {
    tx: Option<Sender<String>>,
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

struct Core {
    data_dir: String,
    config: HashMap<String, String>,
    accounts: HashMap<i64, Account>,
    next_handle: i64,
    last_error: String,
    /// 小写广告词规则（启用时才生效）
    rules: Vec<String>,
    rules_enabled: bool,
}

static CORE: OnceLock<Mutex<Core>> = OnceLock::new();
static EVENTS: OnceLock<Mutex<Vec<String>>> = OnceLock::new();
fn core_mutex() -> &'static Mutex<Core> {
    CORE.get_or_init(|| {
        Mutex::new(Core {
            data_dir: String::new(),
            config: HashMap::new(),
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

/// 把一条业务事件封装成 `{"h":handle,"d":<TDLib JSON>}` 推入全局队列。
pub fn enqueue_event(handle: i64, event: crate::json::Json) {
    let d = event.to_json_string();
    let envelope = format!("{{\"h\":{handle},\"d\":{d}}}");
    if let Ok(mut q) = events().lock() {
        q.push(envelope);
        if q.len() > 30000 {
            let drop_n = q.len() - 20000;
            q.drain(0..drop_n);
        }
    }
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

pub(crate) fn append_log(data_dir: &str, line: &str) {
    if data_dir.is_empty() {
        return;
    }
    let ts = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    let dir = PathBuf::from(data_dir).join("logs");
    let _ = fs::create_dir_all(&dir);
    let path = dir.join("app.log");
    if let Ok(mut f) = fs::OpenOptions::new().create(true).append(true).open(path) {
        use std::io::Write;
        let _ = writeln!(f, "[{ts}] {line}");
    }
}

static PANIC_LOG_DIR: OnceLock<String> = OnceLock::new();

/// 安装全局 panic 钩子：任何线程 panic 时先把线程名、位置与信息写入 logs/panic.log，
/// 便于真机上闪退后直接复制日志定位根因。
fn install_panic_hook(data_dir: &str) {
    if PANIC_LOG_DIR.set(data_dir.to_string()).is_err() {
        return;
    }
    let previous = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        if let Some(dir) = PANIC_LOG_DIR.get() {
            let ts = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_secs())
                .unwrap_or(0);
            let thread = std::thread::current();
            let name = thread.name().unwrap_or("unnamed").to_string();
            let msg = if let Some(s) = info.payload().downcast_ref::<&str>() {
                (*s).to_string()
            } else if let Some(s) = info.payload().downcast_ref::<String>() {
                s.clone()
            } else {
                "non-string panic payload".to_string()
            };
            let loc = info
                .location()
                .map(|l| format!("{}:{}:{}", l.file(), l.line(), l.column()))
                .unwrap_or_else(|| "unknown".to_string());
            let path = PathBuf::from(dir).join("logs").join("panic.log");
            if let Ok(mut f) = fs::OpenOptions::new().create(true).append(true).open(path) {
                use std::io::Write;
                let _ = writeln!(f, "[{ts}] thread={name} loc={loc} msg={msg}");
            }
        }
        previous(info);
    }));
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
        install_panic_hook(&dir);
        let config = load_config(&dir);
        let mut core = match core_mutex().lock() {
            Ok(g) => g,
            Err(_) => return -3,
        };
        core.data_dir = dir;
        core.config = config;
        refresh_rules(&mut core);
        core.last_error.clear();
        0
    });
    res.unwrap_or(-99)
}

/// 指定本地库目录（Android：nativeLibraryDir；Windows/Linux 可不调用，默认查程序目录与 lib/）。
#[no_mangle]
pub extern "C" fn tg_set_lib_dir(_dir: *const c_char) -> i32 {
    // 兼容旧宿主调用；自研协议层不依赖任何外部动态库。
    0
}

#[no_mangle]
pub extern "C" fn tg_tdlib_available() -> i32 {
    // 已切换为内置 Rust MTProto 2.0 协议层，不再加载 TDLib。
    1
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
        if api_id <= 0 || hash.is_empty() {
            set_last_error(&mut core, "缺少 api_id / api_hash");
            return -2;
        }
        let data_dir = core.data_dir.clone();
        let (device_model, system_version, application_version) = client_identity();
        let identity = crate::mtproto::rpc::ClientIdentity {
            device_model: device_model.clone(),
            system_version: system_version.clone(),
            app_version: application_version.clone(),
            system_lang_code: "zh-hans".into(),
            lang_pack: "android".into(),
            lang_code: "zh".into(),
        };
        let handle = core.next_handle;
        core.next_handle += 1;
        let key_for_thread = key.clone();
        let (tx, rx) = mpsc::channel::<String>();
        let stop = Arc::new(AtomicBool::new(false));
        let stop_thread = Arc::clone(&stop);
        let spawn_res = std::thread::Builder::new()
            .name(format!("ngmt-account-{handle}"))
            .spawn(move || {
                let account = crate::native::account::NativeAccount::new(
                    handle,
                    api_id as i32,
                    hash,
                    &data_dir,
                    &key_for_thread,
                    identity,
                );
                account.run_worker_with_stop(rx, stop_thread);
            });
        let thread = match spawn_res {
            Ok(t) => t,
            Err(_) => {
                set_last_error(&mut core, "协议线程创建失败");
                return -3;
            }
        };
        core.accounts.insert(
            handle,
            Account {
                tx: Some(tx),
                stop,
                thread: Some(thread),
            },
        );
        let log_line = format!("account_create handle={handle} key={key} backend=mtproto-native");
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
        let acc = match core.accounts.get(&handle) {
            Some(a) => a,
            None => return -4,
        };
        let Some(tx) = acc.tx.as_ref() else { return -3 };
        if tx.send(req).is_err() { return -6; }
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
        let mut acc = match core.accounts.remove(&handle) {
            Some(a) => a,
            None => return -3,
        };
        acc.stop.store(true, Ordering::Relaxed);
        acc.tx.take();
        if let Some(t) = acc.thread.take() {
            let _ = t.join();
        }
        crate::calls::engine::shutdown();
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

/// Android Camera2 系统桥接把一帧 YUV_420_888 原始平面送入当前通话，
/// 由 Rust 完成 YUV 转 RGBA 与画面旋转后再进入 VP8 编码管线。
#[no_mangle]
pub extern "C" fn tg_call_push_yuv_frame(
    handle: i64,
    user_id: i64,
    width: i32,
    height: i32,
    data: *const u8,
    len: usize,
) -> i32 {
    let result = std::panic::catch_unwind(|| {
        if handle == 0 || user_id == 0 || width <= 0 || height <= 0 || data.is_null() || len == 0 {
            return -1;
        }
        let bytes = unsafe { std::slice::from_raw_parts(data, len) };
        match calls::camera::push_android_yuv_frame(handle, user_id, width as u32, height as u32, bytes) {
            Ok(()) => 0,
            Err(e) => {
                eprintln!("Android YUV 帧处理失败：{e}");
                -1
            }
        }
    });
    result.unwrap_or(-1)
}
