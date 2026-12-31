//! 桌面端通话媒体引擎桥接：运行时加载 ntgcalls 的 C ABI 动态库。
//!
//! Rust 负责把 ntgcalls 回调转成与 Dart 之间已有的 JSON 事件通道，
//! 避免 Dart FFI 在跨线程原生回调里直接访问受管理内存。
#![cfg(not(target_os = "android"))]

use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_int, c_void};
use std::path::PathBuf;
use std::ptr;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

use crate::json::Json;

#[repr(C)]
#[derive(Clone, Copy)]
struct NtgDhConfig {
    g: i32,
    p: *mut u8,
    p_len: usize,
    random: *mut u8,
    random_len: usize,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct NtgAuthParams {
    key_fingerprint: i64,
    g_a_or_b: *mut u8,
    g_a_or_b_len: usize,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct NtgRtcServer {
    id: u64,
    ipv4: *mut c_char,
    ipv6: *mut c_char,
    port: u16,
    username: *mut c_char,
    password: *mut c_char,
    turn: bool,
    stun: bool,
    tcp: bool,
    peer_tag: *mut u8,
    peer_tag_len: usize,
}

#[repr(C)]
struct NtgDeviceInfo {
    name: *mut c_char,
    metadata: *mut c_char,
}

#[repr(C)]
struct NtgMediaDevices {
    microphone: *mut NtgDeviceInfo,
    microphone_len: usize,
    speaker: *mut NtgDeviceInfo,
    speaker_len: usize,
    camera: *mut NtgDeviceInfo,
    camera_len: usize,
    screen: *mut NtgDeviceInfo,
    screen_len: usize,
}

#[repr(C)]
struct NtgAudioDescription {
    media_source: i32,
    sample_rate: u32,
    channel_count: u8,
    input: *mut c_char,
    keep_open: bool,
    bitrate: *mut u32,
    format: *mut i32,
    max_delay_ms: *mut u32,
}

#[repr(C)]
struct NtgVideoDescription {
    media_source: i32,
    width: i16,
    height: i16,
    fps: u8,
    input: *mut c_char,
    keep_open: bool,
    format: *mut i32,
    decoder: *mut c_char,
    encoder: *mut c_char,
    hdr: *mut i32,
    adaptive_fps: *mut bool,
}

#[repr(C)]
struct NtgMediaDescription {
    microphone: *mut NtgAudioDescription,
    speaker: *mut NtgAudioDescription,
    camera: *mut NtgVideoDescription,
    screen: *mut NtgVideoDescription,
}

#[repr(C)]
struct NtgConnectionInfo {
    state: i32,
    kind: i32,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct NtgFrameData {
    absolute_capture_timestamp_ms: i64,
    rotation: i32,
    width: u16,
    height: u16,
    codec: i32,
    keyframe: bool,
}

#[repr(C)]
struct NtgFrame {
    ssrc: i64,
    data: *mut u8,
    data_len: usize,
    frame_data: NtgFrameData,
}

#[repr(C)]
struct NtgProtocol {
    min_layer: i32,
    max_layer: i32,
    udp_p2p: bool,
    udp_reflector: bool,
    library_versions: *mut *mut c_char,
    library_versions_len: usize,
}

type SignalingCb = extern "C" fn(*mut c_void, i64, *const u8, usize, *mut c_void);
type ConnectionCb = extern "C" fn(*mut c_void, i64, NtgConnectionInfo, *mut c_void);
type FramesCb = extern "C" fn(
    *mut c_void,
    i64,
    i32,
    i32,
    *const NtgFrame,
    usize,
    *mut c_void,
);

struct NtgApi {
    _lib: *mut c_void,
    instance_create: unsafe extern "C" fn() -> *mut c_void,
    instance_destroy: unsafe extern "C" fn(*mut c_void),
    last_error: unsafe extern "C" fn() -> *const c_char,
    create_p2p_call: unsafe extern "C" fn(*mut c_void, i64) -> i32,
    init_exchange: unsafe extern "C" fn(
        *mut c_void, i64, NtgDhConfig, *const u8, usize, *mut *mut u8, *mut usize,
    ) -> i32,
    exchange_keys: unsafe extern "C" fn(
        *mut c_void, i64, *const u8, usize, i64, *mut NtgAuthParams,
    ) -> i32,
    connect_p2p: unsafe extern "C" fn(
        *mut c_void, i64, *const NtgRtcServer, usize, *const *const c_char, usize, bool,
        *const c_char,
    ) -> i32,
    set_stream_sources:
        unsafe extern "C" fn(*mut c_void, i64, i32, NtgMediaDescription) -> i32,
    send_signaling_data: unsafe extern "C" fn(*mut c_void, i64, *const u8, usize) -> i32,
    mute: unsafe extern "C" fn(*mut c_void, i64, *mut bool) -> i32,
    unmute: unsafe extern "C" fn(*mut c_void, i64, *mut bool) -> i32,
    stop: unsafe extern "C" fn(*mut c_void, i64) -> i32,
    get_media_devices: unsafe extern "C" fn(*mut NtgMediaDevices) -> i32,
    media_devices_free: unsafe extern "C" fn(*mut NtgMediaDevices),
    get_protocol: unsafe extern "C" fn(*mut NtgProtocol) -> i32,
    protocol_free: unsafe extern "C" fn(*mut NtgProtocol),
    on_signaling_data: unsafe extern "C" fn(*mut c_void, SignalingCb, *mut c_void) -> i32,
    on_connection_change: unsafe extern "C" fn(*mut c_void, ConnectionCb, *mut c_void) -> i32,
    on_frames: unsafe extern "C" fn(*mut c_void, FramesCb, *mut c_void) -> i32,
    bytes_free: unsafe extern "C" fn(*mut c_void),
    auth_params_free: unsafe extern "C" fn(*mut NtgAuthParams),
    ptr: *mut c_void,
}

// 动态库句柄与函数指针只读共享。
unsafe impl Send for NtgApi {}
unsafe impl Sync for NtgApi {}

static API: OnceLock<Result<NtgApi, String>> = OnceLock::new();
static INSTANCE: Mutex<Option<usize>> = Mutex::new(None);
static PROTOCOL: OnceLock<Vec<String>> = OnceLock::new();

fn load_library() -> Result<*mut c_void, String> {
    let mut candidates: Vec<PathBuf> = Vec::new();
    if let Ok(p) = std::env::var("NAGIGRAM_NTGCALLS_LIB") {
        if !p.trim().is_empty() {
            candidates.push(PathBuf::from(p));
        }
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            #[cfg(target_os = "windows")]
            {
                candidates.push(dir.join("ntgcalls.dll"));
                candidates.push(dir.join("lib").join("ntgcalls.dll"));
                candidates.push(dir.join("lib").join("nagigram").join("ntgcalls.dll"));
            }
            #[cfg(not(target_os = "windows"))]
            {
                candidates.push(dir.join("libntgcalls.so"));
                candidates.push(dir.join("lib").join("libntgcalls.so"));
                candidates.push(dir.join("..").join("lib").join("nagigram").join("libntgcalls.so"));
                candidates.push(dir.to_path_buf());
            }
        }
    }
    #[cfg(target_os = "windows")]
    {
        candidates.push(PathBuf::from(r"D:\Nagigram\dist\ntg_win_shared\lib\ntgcalls.dll"));
    }
    #[cfg(not(target_os = "windows"))]
    {
        candidates.push(PathBuf::from("libntgcalls.so"));
    }
    let mut last = String::new();
    for path in candidates {
        match unsafe { open_library(&path) } {
            Ok(handle) => return Ok(handle),
            Err(e) => last = e,
        }
    }
    Err(format!("无法加载通话媒体引擎：{last}"))
}

#[cfg(target_os = "windows")]
unsafe fn open_library(path: &PathBuf) -> Result<*mut c_void, String> {
    use std::os::windows::ffi::OsStrExt;
    #[link(name = "kernel32")]
    extern "system" {
        fn LoadLibraryW(name: *const u16) -> *mut c_void;
    }
    if !path.exists() {
        return Err(format!("{} 不存在", path.display()));
    }
    let wide: Vec<u16> = path.as_os_str().encode_wide().chain(Some(0)).collect();
    let handle = unsafe { LoadLibraryW(wide.as_ptr()) };
    if handle.is_null() {
        Err(format!("{} 加载失败", path.display()))
    } else {
        Ok(handle)
    }
}

#[cfg(not(target_os = "windows"))]
unsafe fn open_library(path: &PathBuf) -> Result<*mut c_void, String> {
    #[link(name = "dl")]
    extern "C" {
        fn dlopen(filename: *const c_char, flag: c_int) -> *mut c_void;
    }
    const RTLD_NOW: c_int = 2;
    let s = CString::new(path.to_string_lossy().as_ref()).map_err(|_| "路径无效".to_string())?;
    let handle = unsafe { dlopen(s.as_ptr(), RTLD_NOW) };
    if handle.is_null() {
        Err(format!("{} 加载失败", path.display()))
    } else {
        Ok(handle)
    }
}

#[cfg(target_os = "windows")]
unsafe fn symbol(lib: *mut c_void, name: &str) -> Result<*mut c_void, String> {
    #[link(name = "kernel32")]
    extern "system" {
        fn GetProcAddress(module: *mut c_void, name: *const c_char) -> *mut c_void;
    }
    let cname = CString::new(name).map_err(|_| "符号名无效".to_string())?;
    let p = unsafe { GetProcAddress(lib, cname.as_ptr()) };
    if p.is_null() {
        Err(format!("缺少符号 {name}"))
    } else {
        Ok(p)
    }
}

#[cfg(not(target_os = "windows"))]
unsafe fn symbol(lib: *mut c_void, name: &str) -> Result<*mut c_void, String> {
    #[link(name = "dl")]
    extern "C" {
        fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
    }
    let cname = CString::new(name).map_err(|_| "符号名无效".to_string())?;
    let p = unsafe { dlsym(lib, cname.as_ptr()) };
    if p.is_null() {
        Err(format!("缺少符号 {name}"))
    } else {
        Ok(p)
    }
}

impl NtgApi {
    fn load() -> Result<NtgApi, String> {
        let lib = load_library()?;
        macro_rules! sym {
            ($name:literal, $ty:ty) => {{
                let p = unsafe { symbol(lib, $name)? };
                unsafe { std::mem::transmute::<*mut c_void, $ty>(p) }
            }};
        }
        Ok(NtgApi {
            _lib: lib,
            instance_create: sym!("ntg_instance_create", unsafe extern "C" fn() -> *mut c_void),
            instance_destroy: sym!(
                "ntg_instance_destroy",
                unsafe extern "C" fn(*mut c_void)
            ),
            last_error: sym!(
                "ntg_last_error",
                unsafe extern "C" fn() -> *const c_char
            ),
            create_p2p_call: sym!(
                "ntg_create_p2p_call",
                unsafe extern "C" fn(*mut c_void, i64) -> i32
            ),
            init_exchange: sym!(
                "ntg_init_exchange",
                unsafe extern "C" fn(
                    *mut c_void, i64, NtgDhConfig, *const u8, usize, *mut *mut u8, *mut usize,
                ) -> i32
            ),
            exchange_keys: sym!(
                "ntg_exchange_keys",
                unsafe extern "C" fn(
                    *mut c_void, i64, *const u8, usize, i64, *mut NtgAuthParams,
                ) -> i32
            ),
            connect_p2p: sym!(
                "ntg_connect_p2p",
                unsafe extern "C" fn(
                    *mut c_void, i64, *const NtgRtcServer, usize, *const *const c_char, usize,
                    bool, *const c_char,
                ) -> i32
            ),
            set_stream_sources: sym!(
                "ntg_set_stream_sources",
                unsafe extern "C" fn(*mut c_void, i64, i32, NtgMediaDescription) -> i32
            ),
            send_signaling_data: sym!(
                "ntg_send_signaling_data",
                unsafe extern "C" fn(*mut c_void, i64, *const u8, usize) -> i32
            ),
            mute: sym!(
                "ntg_mute",
                unsafe extern "C" fn(*mut c_void, i64, *mut bool) -> i32
            ),
            unmute: sym!(
                "ntg_unmute",
                unsafe extern "C" fn(*mut c_void, i64, *mut bool) -> i32
            ),
            stop: sym!
                ("ntg_stop", unsafe extern "C" fn(*mut c_void, i64) -> i32),
            get_media_devices: sym!(
                "ntg_get_media_devices",
                unsafe extern "C" fn(*mut NtgMediaDevices) -> i32
            ),
            media_devices_free: sym!(
                "ntg_media_devices_free",
                unsafe extern "C" fn(*mut NtgMediaDevices)
            ),
            get_protocol: sym!(
                "ntg_get_protocol",
                unsafe extern "C" fn(*mut NtgProtocol) -> i32
            ),
            protocol_free: sym!(
                "ntg_protocol_free",
                unsafe extern "C" fn(*mut NtgProtocol)
            ),
            on_signaling_data: sym!(
                "ntg_on_signaling_data_callback",
                unsafe extern "C" fn(*mut c_void, SignalingCb, *mut c_void) -> i32
            ),
            on_connection_change: sym!(
                "ntg_on_connection_change_callback",
                unsafe extern "C" fn(*mut c_void, ConnectionCb, *mut c_void) -> i32
            ),
            on_frames: sym!(
                "ntg_on_frames_callback",
                unsafe extern "C" fn(*mut c_void, FramesCb, *mut c_void) -> i32
            ),
            bytes_free: sym!(
                "ntg_bytes_free",
                unsafe extern "C" fn(*mut c_void)
            ),
            auth_params_free: sym!(
                "ntg_auth_params_free",
                unsafe extern "C" fn(*mut NtgAuthParams)
            ),
            ptr: lib,
        })
    }

    fn error(&self, code: i32, fallback: &str) -> String {
        let msg = unsafe {
            let p = (self.last_error)();
            if p.is_null() {
                String::new()
            } else {
                CStr::from_ptr(p).to_string_lossy().to_string()
            }
        };
        if msg.is_empty() {
            format!("{fallback} ({code})")
        } else {
            format!("{msg} ({code})")
        }
    }
}

fn api() -> Result<&'static NtgApi, String> {
    API.get_or_init(NtgApi::load)
        .as_ref()
        .map_err(|e| e.clone())
}

pub fn available() -> Result<(), String> {
    api().map(|_| ())
}

fn handle_to_ptr(handle: i64) -> *mut c_void {
    handle as usize as *mut c_void
}

extern "C" fn on_signaling(
    _inst: *mut c_void,
    chat_id: i64,
    data: *const u8,
    data_len: usize,
    user_data: *mut c_void,
) {
    let handle = user_data as usize as i64;
    if handle == 0 || data.is_null() || data_len == 0 {
        return;
    }
    let bytes = unsafe { std::slice::from_raw_parts(data, data_len) };
    let mut hex = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        hex.push_str(&format!("{b:02x}"));
    }
    crate::enqueue_event(
        handle,
        Json::obj(vec![
            ("@type", "updateCallEngine".into()),
            ("event", "signaling".into()),
            ("user_id", chat_id.into()),
            ("data_hex", hex.into()),
        ]),
    );
}

extern "C" fn on_connection(
    _inst: *mut c_void,
    chat_id: i64,
    info: NtgConnectionInfo,
    user_data: *mut c_void,
) {
    let handle = user_data as usize as i64;
    if handle == 0 {
        return;
    }
    crate::enqueue_event(
        handle,
        Json::obj(vec![
            ("@type", "updateCallEngine".into()),
            ("event", "connection".into()),
            ("user_id", chat_id.into()),
            ("state", info.state.into()),
            ("kind", info.kind.into()),
        ]),
    );
}

static LAST_FRAME_MS: AtomicU64 = AtomicU64::new(0);

fn now_millis() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

fn clamp_byte(v: i32) -> u8 {
    if v < 0 {
        0
    } else if v > 255 {
        255
    } else {
        v as u8
    }
}

/// 把 ntgcalls 输出的 I420 帧转成 RGBA，并按帧旋转信息调整输出方向。
fn i420_to_rgba(data: &[u8], width: usize, height: usize, rotation: i32) -> Option<(Vec<u8>, usize, usize)> {
    if width == 0 || height == 0 {
        return None;
    }
    let y_size = width * height;
    let chroma_w = (width + 1) / 2;
    let chroma_h = (height + 1) / 2;
    let uv_size = chroma_w * chroma_h;
    if data.len() < y_size + uv_size * 2 {
        return None;
    }
    let (out_w, out_h) = if rotation == 1 || rotation == 3 {
        (height, width)
    } else {
        (width, height)
    };
    let mut out = vec![0u8; out_w * out_h * 4];
    for oy in 0..out_h {
        for ox in 0..out_w {
            let (sx, sy) = match rotation {
                1 => (oy, height - 1 - ox),
                2 => (width - 1 - ox, height - 1 - oy),
                3 => (width - 1 - oy, ox),
                _ => (ox, oy),
            };
            let y = data[sy * width + sx] as i32;
            let cx = sx / 2;
            let cy = sy / 2;
            let u = data[y_size + cy * chroma_w + cx] as i32;
            let v = data[y_size + uv_size + cy * chroma_w + cx] as i32;
            let c = y - 16;
            let d = u - 128;
            let e = v - 128;
            let idx = (oy * out_w + ox) * 4;
            out[idx] = clamp_byte((298 * c + 409 * e + 128) >> 8);
            out[idx + 1] = clamp_byte((298 * c - 100 * d - 208 * e + 128) >> 8);
            out[idx + 2] = clamp_byte((298 * c + 516 * d + 128) >> 8);
            out[idx + 3] = 255;
        }
    }
    Some((out, out_w, out_h))
}

fn base64_encode(data: &[u8]) -> String {
    const TABLE: &[u8; 64] =
        b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity((data.len() + 2) / 3 * 4);
    let mut i = 0;
    while i < data.len() {
        let b0 = data[i] as u32;
        let b1 = if i + 1 < data.len() { data[i + 1] as u32 } else { 0 };
        let b2 = if i + 2 < data.len() { data[i + 2] as u32 } else { 0 };
        let n = (b0 << 16) | (b1 << 8) | b2;
        out.push(TABLE[((n >> 18) & 63) as usize] as char);
        out.push(TABLE[((n >> 12) & 63) as usize] as char);
        if i + 1 < data.len() {
            out.push(TABLE[((n >> 6) & 63) as usize] as char);
        } else {
            out.push('=');
        }
        if i + 2 < data.len() {
            out.push(TABLE[(n & 63) as usize] as char);
        } else {
            out.push('=');
        }
        i += 3;
    }
    out
}

extern "C" fn on_frames(
    _inst: *mut c_void,
    chat_id: i64,
    mode: i32,
    device: i32,
    frames: *const NtgFrame,
    frames_len: usize,
    user_data: *mut c_void,
) {
    // 只把对端摄像头解码后的远端画面送给界面；0=采集 1=播放，2=摄像头。
    if mode != 1 || device != 2 || frames.is_null() || frames_len == 0 {
        return;
    }
    let handle = user_data as usize as i64;
    if handle == 0 {
        return;
    }
    let now = now_millis();
    let prev = LAST_FRAME_MS.load(Ordering::Relaxed);
    if now.saturating_sub(prev) < 130 {
        return;
    }
    if LAST_FRAME_MS
        .compare_exchange(prev, now, Ordering::Relaxed, Ordering::Relaxed)
        .is_err()
    {
        return;
    }
    for i in 0..frames_len {
        let frame = unsafe { &*frames.add(i) };
        let fd = frame.frame_data;
        // 2 = NTG_CODEC_I420
        if fd.codec != 2 || frame.data.is_null() || fd.width == 0 || fd.height == 0 {
            continue;
        }
        let len = frame.data_len;
        let bytes = unsafe { std::slice::from_raw_parts(frame.data, len) };
        let Some((rgba, out_w, out_h)) =
            i420_to_rgba(bytes, fd.width as usize, fd.height as usize, fd.rotation)
        else {
            continue;
        };
        crate::enqueue_event(
            handle,
            Json::obj(vec![
                ("@type", "updateCallEngine".into()),
                ("event", "frame".into()),
                ("user_id", chat_id.into()),
                ("width", out_w.into()),
                ("height", out_h.into()),
                ("pixels_b64", base64_encode(&rgba).into()),
            ]),
        );
        break;
    }
}

fn ensure_instance(handle: i64) -> Result<*mut c_void, String> {
    let api = api()?;
    let mut guard = INSTANCE.lock().map_err(|_| "通话引擎锁失效".to_string())?;
    let inst = match *guard {
        Some(addr) => addr as *mut c_void,
        None => {
            let created = unsafe { (api.instance_create)() };
            if created.is_null() {
                return Err("创建通话媒体引擎失败".to_string());
            }
            *guard = Some(created as usize);
            unsafe {
                (api.on_signaling_data)(created, on_signaling, handle_to_ptr(handle));
                (api.on_connection_change)(created, on_connection, handle_to_ptr(handle));
                (api.on_frames)(created, on_frames, handle_to_ptr(handle));
            }
            created
        }
    };
    // 账号切换或重新登录后，回调需要指向当前事件句柄。
    unsafe {
        (api.on_signaling_data)(inst, on_signaling, handle_to_ptr(handle));
        (api.on_connection_change)(inst, on_connection, handle_to_ptr(handle));
        (api.on_frames)(inst, on_frames, handle_to_ptr(handle));
    }
    Ok(inst)
}

pub fn shutdown() {
    let Ok(api) = api() else { return };
    let Ok(mut guard) = INSTANCE.lock() else { return };
    if let Some(addr) = guard.take() {
        unsafe { (api.instance_destroy)(addr as *mut c_void) };
    }
}

pub fn protocol_versions() -> Vec<String> {
    PROTOCOL
        .get_or_init(|| {
            let Ok(api) = api() else {
                return Vec::new();
            };
            let mut out = NtgProtocol {
                min_layer: 0,
                max_layer: 0,
                udp_p2p: false,
                udp_reflector: false,
                library_versions: ptr::null_mut(),
                library_versions_len: 0,
            };
            let res = unsafe { (api.get_protocol)(&mut out) };
            if res != 0 || out.library_versions.is_null() {
                return Vec::new();
            }
            let mut versions = Vec::new();
            for i in 0..out.library_versions_len {
                let p = unsafe { *out.library_versions.add(i) };
                if p.is_null() {
                    continue;
                }
                versions.push(unsafe { CStr::from_ptr(p) }.to_string_lossy().to_string());
            }
            unsafe { (api.protocol_free)(&mut out) };
            versions
        })
        .clone()
}

pub fn create_call(handle: i64, user_id: i64) -> Result<(), String> {
    let api = api()?;
    let inst = ensure_instance(handle)?;
    let res = unsafe { (api.create_p2p_call)(inst, user_id) };
    if res == 0 {
        Ok(())
    } else {
        Err(api.error(res, "创建通话失败"))
    }
}

pub fn init_exchange(
    handle: i64,
    user_id: i64,
    g: i32,
    p: &[u8],
    random: &[u8],
    ga_hash: Option<&[u8]>,
) -> Result<Vec<u8>, String> {
    let api = api()?;
    let inst = ensure_instance(handle)?;
    let mut p_buf = p.to_vec();
    let mut r_buf = random.to_vec();
    let cfg = NtgDhConfig {
        g,
        p: p_buf.as_mut_ptr(),
        p_len: p_buf.len(),
        random: r_buf.as_mut_ptr(),
        random_len: r_buf.len(),
    };
    let (hash_ptr, hash_len) = match ga_hash {
        Some(h) if !h.is_empty() => (h.as_ptr(), h.len()),
        _ => (ptr::null(), 0),
    };
    let mut out: *mut u8 = ptr::null_mut();
    let mut out_len: usize = 0;
    let res = unsafe {
        (api.init_exchange)(
            inst,
            user_id,
            cfg,
            hash_ptr,
            hash_len,
            &mut out,
            &mut out_len,
        )
    };
    if res != 0 {
        return Err(api.error(res, "初始化通话密钥失败"));
    }
    let data = if out.is_null() || out_len == 0 {
        Vec::new()
    } else {
        unsafe { std::slice::from_raw_parts(out, out_len) }.to_vec()
    };
    if !out.is_null() {
        unsafe { (api.bytes_free)(out as *mut c_void) };
    }
    if data.is_empty() {
        Err("媒体引擎返回了空的公钥".to_string())
    } else {
        Ok(data)
    }
}

pub fn exchange_keys(
    handle: i64,
    user_id: i64,
    g_a_or_b: &[u8],
    fingerprint: i64,
) -> Result<(i64, Vec<u8>), String> {
    let api = api()?;
    let inst = ensure_instance(handle)?;
    let mut out = NtgAuthParams {
        key_fingerprint: 0,
        g_a_or_b: ptr::null_mut(),
        g_a_or_b_len: 0,
    };
    let res = unsafe {
        (api.exchange_keys)(
            inst,
            user_id,
            g_a_or_b.as_ptr(),
            g_a_or_b.len(),
            fingerprint,
            &mut out,
        )
    };
    if res != 0 {
        return Err(api.error(res, "计算通话密钥失败"));
    }
    let key = if out.g_a_or_b.is_null() || out.g_a_or_b_len == 0 {
        Vec::new()
    } else {
        unsafe { std::slice::from_raw_parts(out.g_a_or_b, out.g_a_or_b_len) }.to_vec()
    };
    let fp = out.key_fingerprint;
    unsafe { (api.auth_params_free)(&mut out) };
    Ok((fp, key))
}

pub fn set_audio(handle: i64, user_id: i64, video: bool) -> Result<(), String> {
    let api = api()?;
    let inst = ensure_instance(handle)?;
    let mut devices = NtgMediaDevices {
        microphone: ptr::null_mut(),
        microphone_len: 0,
        speaker: ptr::null_mut(),
        speaker_len: 0,
        camera: ptr::null_mut(),
        camera_len: 0,
        screen: ptr::null_mut(),
        screen_len: 0,
    };
    let res = unsafe { (api.get_media_devices)(&mut devices) };
    if res != 0 {
        return Err(api.error(res, "枚举音视频设备失败"));
    }
    let mic = first_device_metadata(devices.microphone, devices.microphone_len);
    let speaker = first_device_metadata(devices.speaker, devices.speaker_len);
    let camera = first_device_metadata(devices.camera, devices.camera_len);
    unsafe { (api.media_devices_free)(&mut devices) };

    let mic = mic.ok_or_else(|| "未找到可用的麦克风".to_string())?;
    let speaker = speaker.ok_or_else(|| "未找到可用的扬声器".to_string())?;
    if video && camera.is_none() {
        return Err("未找到可用的摄像头".to_string());
    }
    let mic_c = CString::new(mic).map_err(|_| "麦克风名称无效".to_string())?;
    let spk_c = CString::new(speaker).map_err(|_| "扬声器名称无效".to_string())?;
    let mut mic_desc = NtgAudioDescription {
        media_source: 3, // NTG_MEDIA_SOURCE_DEVICE
        sample_rate: 48_000,
        channel_count: 2,
        input: mic_c.as_ptr() as *mut c_char,
        keep_open: true,
        bitrate: ptr::null_mut(),
        format: ptr::null_mut(),
        max_delay_ms: ptr::null_mut(),
    };
    let mut speaker_desc = NtgAudioDescription {
        media_source: 3,
        sample_rate: 48_000,
        channel_count: 2,
        input: spk_c.as_ptr() as *mut c_char,
        keep_open: true,
        bitrate: ptr::null_mut(),
        format: ptr::null_mut(),
        max_delay_ms: ptr::null_mut(),
    };
    let mut cam_c: Option<CString> = None;
    let mut cam_desc = NtgVideoDescription {
        media_source: 3,
        width: 640,
        height: 480,
        fps: 30,
        input: ptr::null_mut(),
        keep_open: true,
        format: ptr::null_mut(),
        decoder: ptr::null_mut(),
        encoder: ptr::null_mut(),
        hdr: ptr::null_mut(),
        adaptive_fps: ptr::null_mut(),
    };
    if video {
        if let Some(meta) = camera {
            if let Ok(c) = CString::new(meta) {
                cam_desc.input = c.as_ptr() as *mut c_char;
                cam_c = Some(c);
            }
        }
    }
    let _ = cam_c;
    // 远端摄像头以 External 媒体源接收，ntgcalls 会把解码帧缩放到 240×180 后回调给 Rust。
    let mut cam_ext = NtgVideoDescription {
        media_source: 5,
        width: 240,
        height: 180,
        fps: 30,
        input: ptr::null_mut(),
        keep_open: true,
        format: ptr::null_mut(),
        decoder: ptr::null_mut(),
        encoder: ptr::null_mut(),
        hdr: ptr::null_mut(),
        adaptive_fps: ptr::null_mut(),
    };
    let capture = NtgMediaDescription {
        microphone: &mut mic_desc,
        speaker: ptr::null_mut(),
        camera: if video && !cam_desc.input.is_null() {
            &mut cam_desc
        } else {
            ptr::null_mut()
        },
        screen: ptr::null_mut(),
    };
    let res = unsafe { (api.set_stream_sources)(inst, user_id, 0, capture) };
    if res != 0 {
        return Err(api.error(res, "设置麦克风失败"));
    }
    let playback = NtgMediaDescription {
        microphone: ptr::null_mut(),
        speaker: &mut speaker_desc,
        camera: if video { &mut cam_ext } else { ptr::null_mut() },
        screen: ptr::null_mut(),
    };
    let res = unsafe { (api.set_stream_sources)(inst, user_id, 1, playback) };
    if res != 0 {
        return Err(api.error(res, "设置扬声器失败"));
    }
    Ok(())
}

fn first_device_metadata(list: *mut NtgDeviceInfo, len: usize) -> Option<String> {
    if list.is_null() || len == 0 {
        return None;
    }
    for i in 0..len {
        let d = unsafe { &*list.add(i) };
        if d.metadata.is_null() {
            continue;
        }
        let meta = unsafe { CStr::from_ptr(d.metadata) }.to_string_lossy().to_string();
        if !meta.is_empty() {
            return Some(meta);
        }
        if !d.name.is_null() {
            let name = unsafe { CStr::from_ptr(d.name) }.to_string_lossy().to_string();
            if !name.is_empty() {
                return Some(name);
            }
        }
    }
    None
}

pub fn connect(handle: i64, user_id: i64, connections: &[Json], p2p_allowed: bool) -> Result<(), String> {
    let api = api()?;
    let inst = ensure_instance(handle)?;
    let mut keep_strings: Vec<CString> = Vec::new();
    let mut keep_tags: Vec<Vec<u8>> = Vec::new();
    let mut servers: Vec<NtgRtcServer> = Vec::new();
    for c in connections {
        let get_str = |k: &str| -> String { c.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string() };
        let ip = get_str("ip");
        if ip.is_empty() && get_str("ipv6").is_empty() {
            continue;
        }
        let ipv4 = CString::new(ip).unwrap_or_default();
        let ipv6 = CString::new(get_str("ipv6")).unwrap_or_default();
        let username = CString::new(get_str("username")).unwrap_or_default();
        let password = CString::new(get_str("password")).unwrap_or_default();
        let mut tag = hex_bytes(&get_str("peer_tag"));
        let server = NtgRtcServer {
            id: c.get("id").and_then(|v| v.as_i64()).unwrap_or(0).max(0) as u64,
            ipv4: ipv4.as_ptr() as *mut c_char,
            ipv6: ipv6.as_ptr() as *mut c_char,
            port: c.get("port").and_then(|v| v.as_i64()).unwrap_or(0).max(0) as u16,
            username: username.as_ptr() as *mut c_char,
            password: password.as_ptr() as *mut c_char,
            turn: c.get("turn").and_then(|v| v.as_bool()).unwrap_or(false),
            stun: c.get("stun").and_then(|v| v.as_bool()).unwrap_or(false),
            tcp: c.get("tcp").and_then(|v| v.as_bool()).unwrap_or(false),
            peer_tag: if tag.is_empty() { ptr::null_mut() } else { tag.as_mut_ptr() },
            peer_tag_len: tag.len(),
        };
        keep_strings.push(ipv4);
        keep_strings.push(ipv6);
        keep_strings.push(username);
        keep_strings.push(password);
        keep_tags.push(tag);
        servers.push(server);
    }
    let mut version_strings: Vec<CString> = Vec::new();
    for v in protocol_versions() {
        if let Ok(c) = CString::new(v) {
            version_strings.push(c);
        }
    }
    if version_strings.is_empty() {
        version_strings.push(CString::new("9.0.0").unwrap());
        version_strings.push(CString::new("8.0.0").unwrap());
    }
    let version_ptrs: Vec<*const c_char> = version_strings.iter().map(|v| v.as_ptr()).collect();
    let res = unsafe {
        (api.connect_p2p)(
            inst,
            user_id,
            if servers.is_empty() { ptr::null() } else { servers.as_ptr() },
            servers.len(),
            version_ptrs.as_ptr(),
            version_ptrs.len(),
            p2p_allowed,
            ptr::null(),
        )
    };
    if res != 0 {
        return Err(api.error(res, "连接通话服务器失败"));
    }
    Ok(())
}

pub fn send_signaling(handle: i64, user_id: i64, data: &[u8]) -> Result<(), String> {
    let api = api()?;
    let inst = ensure_instance(handle)?;
    let res = unsafe { (api.send_signaling_data)(inst, user_id, data.as_ptr(), data.len()) };
    if res == 0 {
        Ok(())
    } else {
        Err(api.error(res, "发送通话信令失败"))
    }
}

pub fn mute(handle: i64, user_id: i64) -> Result<(), String> {
    let api = api()?;
    let inst = ensure_instance(handle)?;
    let mut out = false;
    let res = unsafe { (api.mute)(inst, user_id, &mut out) };
    if res == 0 {
        Ok(())
    } else {
        Err(api.error(res, "静音失败"))
    }
}

pub fn unmute(handle: i64, user_id: i64) -> Result<(), String> {
    let api = api()?;
    let inst = ensure_instance(handle)?;
    let mut out = false;
    let res = unsafe { (api.unmute)(inst, user_id, &mut out) };
    if res == 0 {
        Ok(())
    } else {
        Err(api.error(res, "取消静音失败"))
    }
}

pub fn stop(handle: i64, user_id: i64) -> Result<(), String> {
    let api = api()?;
    let inst = ensure_instance(handle)?;
    let res = unsafe { (api.stop)(inst, user_id) };
    if res == 0 {
        Ok(())
    } else {
        Err(api.error(res, "停止通话媒体失败"))
    }
}

fn hex_bytes(s: &str) -> Vec<u8> {
    let clean: Vec<u8> = s.bytes().filter(|b| b.is_ascii_hexdigit()).collect();
    let mut out = Vec::with_capacity(clean.len() / 2);
    let mut i = 0;
    while i + 1 < clean.len() {
        let hi = (clean[i] as char).to_digit(16).unwrap_or(0) as u8;
        let lo = (clean[i + 1] as char).to_digit(16).unwrap_or(0) as u8;
        out.push((hi << 4) | lo);
        i += 2;
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn engine_loads_and_reports_protocol_when_library_present() {
        if available().is_err() {
            return;
        }
        let versions = protocol_versions();
        assert!(!versions.is_empty(), "ntgcalls 应返回协议版本列表");
    }

    #[test]
    fn engine_computes_g_a_hash_with_group14() {
        if available().is_err() {
            return;
        }
        const P_HEX: &str = "\
FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E08\
8A67CC74020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B\
302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9\
A637ED6B0BFF5CB6F406B7EDEE386BFB5A899FA5AE9F24117C4B1FE6\
49286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8\
FD24CF5F83655D23DCA3AD961C62F356208552BB9ED529077096966D\
670C354E4ABC9804F1746C08CA18217C32905E462E36CE3BE39E772C\
180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF695581718\
3995497CEA956AE515D2261898FA051015728E5A8AACAA68FFFFFFFF\
FFFFFFFF";
        let p = hex_bytes(P_HEX);
        let random: Vec<u8> = (0..256).map(|i| (i as u8).wrapping_mul(17)).collect();
        let user_id = 990_000_001i64;
        create_call(1, user_id).expect("创建测试通话失败");
        let hash = init_exchange(1, user_id, 2, &p, &random, None).expect("初始化 DH 失败");
        assert_eq!(hash.len(), 32, "主叫首包应为 g_a 的 SHA-256 承诺");
        // ntgcalls 会用系统随机数重采样私钥，因此用 Rust 参考实现扮演被叫核对最终指纹。
        let mut callee_random = random.clone();
        callee_random[0] ^= 0x5a;
        let callee_cfg = crate::calls::CallDhConfig { g: 2, p: p.clone(), random: callee_random };
        let callee = crate::calls::CalleeDh::new(callee_cfg, &hash).unwrap();
        let (fp, g_a) = exchange_keys(1, user_id, callee.g_b(), 0).expect("exchange_keys 失败");
        let (_, fp_ref) = callee.compute_key(&g_a, &hash).unwrap();
        assert_eq!(fp, fp_ref);
        let audio = set_audio(1, user_id, false);
        eprintln!("set_audio result: {audio:?}");
        assert!(audio.is_ok(), "设置音频源失败：{audio:?}");
        let _ = stop(1, user_id);
        shutdown();
    }
}
