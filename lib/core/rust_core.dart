import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

/// Rust 核心 telegram_core.dll 的 FFI 绑定。
/// 所有跨边界字符串统一 UTF-8 + NUL 结尾，内存由 Rust 侧的 tg_alloc / tg_free_* 管理。
class RustCore {
  RustCore._(this._lib) {
    _init = _lib.lookupFunction<Int32 Function(Pointer<Uint8>), int Function(Pointer<Uint8>)>('tg_init');
    _version = _lib.lookupFunction<Pointer<Uint8> Function(), Pointer<Uint8> Function()>('tg_core_version');
    _alloc = _lib.lookupFunction<Pointer<Uint8> Function(IntPtr), Pointer<Uint8> Function(int)>('tg_alloc');
    _freeBuf = _lib.lookupFunction<Void Function(Pointer<Uint8>, IntPtr), void Function(Pointer<Uint8>, int)>('tg_free_buf');
    _freeString = _lib.lookupFunction<Void Function(Pointer<Uint8>), void Function(Pointer<Uint8>)>('tg_free_string');
    _configSet = _lib.lookupFunction<Int32 Function(Pointer<Uint8>, Pointer<Uint8>), int Function(Pointer<Uint8>, Pointer<Uint8>)>('tg_config_set');
    _getConfig = _lib.lookupFunction<Pointer<Uint8> Function(), Pointer<Uint8> Function()>('tg_get_config');
    _adblockCheck = _lib.lookupFunction<Int32 Function(Pointer<Uint8>), int Function(Pointer<Uint8>)>('tg_adblock_check');
    _accountCreate = _lib.lookupFunction<Int64 Function(Int64, Pointer<Uint8>, Pointer<Uint8>), int Function(int, Pointer<Uint8>, Pointer<Uint8>)>('tg_account_create');
    _setClientIdentity = _lib.lookupFunction<
      Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>),
      int Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>)
    >('tg_set_client_identity');
    _accountSend = _lib.lookupFunction<Int32 Function(Int64, Pointer<Uint8>), int Function(int, Pointer<Uint8>)>('tg_account_send');
    _accountDestroy = _lib.lookupFunction<Int32 Function(Int64), int Function(int)>('tg_account_destroy');
    _accountCount = _lib.lookupFunction<Int32 Function(), int Function()>('tg_account_count');
    _pollEvents = _lib.lookupFunction<Pointer<Uint8> Function(), Pointer<Uint8> Function()>('tg_poll_events');
    _tdlibAvailable = _lib.lookupFunction<Int32 Function(), int Function()>('tg_tdlib_available');
    _lastError = _lib.lookupFunction<Pointer<Uint8> Function(), Pointer<Uint8> Function()>('tg_last_error');
    _log = _lib.lookupFunction<Void Function(Pointer<Uint8>), void Function(Pointer<Uint8>)>('tg_log');
    _setWindowTitle = _lib.lookupFunction<Int32 Function(Pointer<Uint8>), int Function(Pointer<Uint8>)>('tg_set_window_title');
    _setLibDir = _lib.lookupFunction<Int32 Function(Pointer<Uint8>), int Function(Pointer<Uint8>)>('tg_set_lib_dir');
    _pushYuvFrame = _lib.lookupFunction<
      Int32 Function(Int64, Int64, Int32, Int32, Pointer<Uint8>, IntPtr),
      int Function(int, int, int, int, Pointer<Uint8>, int)
    >('tg_call_push_yuv_frame');
  }

  final DynamicLibrary _lib;
  static RustCore? _instance;

  /// 仅用于演示模式与单元测试：不加载动态库，也不绑定任何原生符号。
  RustCore.inert() : _lib = DynamicLibrary.process();

  late final int Function(Pointer<Uint8>) _init;
  late final Pointer<Uint8> Function() _version;
  late final Pointer<Uint8> Function(int) _alloc;
  late final void Function(Pointer<Uint8>, int) _freeBuf;
  late final void Function(Pointer<Uint8>) _freeString;
  late final int Function(Pointer<Uint8>, Pointer<Uint8>) _configSet;
  late final Pointer<Uint8> Function() _getConfig;
  late final int Function(Pointer<Uint8>) _adblockCheck;
  late final int Function(int, Pointer<Uint8>, Pointer<Uint8>) _accountCreate;
  late final int Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>) _setClientIdentity;
  late final int Function(int, Pointer<Uint8>) _accountSend;
  late final int Function(int) _accountDestroy;
  late final int Function() _accountCount;
  late final Pointer<Uint8> Function() _pollEvents;
  late final int Function() _tdlibAvailable;
  late final Pointer<Uint8> Function() _lastError;
  late final void Function(Pointer<Uint8>) _log;
  late final int Function(Pointer<Uint8>) _setWindowTitle;
  late final int Function(Pointer<Uint8>) _setLibDir;
  late final int Function(int, int, int, int, Pointer<Uint8>, int) _pushYuvFrame;

  Timer? _pollTimer;
  void Function(int handle, Map<String, dynamic> data)? _onEvent;

  /// 按平台定位并加载 Rust 核心：
  /// Windows 为 telegram_core.dll（优先环境变量 TG_CORE_DLL，其次 exe 同目录）；
  /// Linux 为 libtelegram_core.so（bundle 根目录或 lib/）；Android 从 APK jniLibs 按名字加载。
  static RustCore load() {
    if (_instance != null) return _instance!;
    final envPath = Platform.environment['TG_CORE_DLL'];
    final libName = Platform.isWindows ? 'telegram_core.dll' : 'libtelegram_core.so';
    final candidates = <String>[];
    if (envPath != null && envPath.isNotEmpty) candidates.add(envPath);
    if (Platform.isAndroid) {
      candidates.add(libName);
    } else {
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      final sep = Platform.pathSeparator;
      candidates.add('$exeDir$sep$libName');
      candidates.add('$exeDir${sep}lib$sep$libName');
      candidates.add('${Directory.current.path}$sep$libName');
      candidates.add('${Directory.current.path}${sep}lib$sep$libName');
      if (Platform.isWindows) {
        candidates.add('${Directory.current.path}${sep}程序$sep$libName');
        candidates.add('D:\\Telegram\\程序\\telegram_core.dll');
      }
    }
    for (final c in candidates) {
      final looksLikeName = !c.contains('/') && !c.contains('\\') && !c.contains(':');
      if (!looksLikeName && !File(c).existsSync()) continue;
      try {
        _instance = RustCore._(DynamicLibrary.open(c));
        return _instance!;
      } catch (_) {
        // 尝试下一个候选
      }
    }
    throw StateError('找不到 $libName · 可设置环境变量 TG_CORE_DLL');
  }

  String get version => _readString(_version());
  bool get tdlibAvailable => _tdlibAvailable() == 1;
  int get accountCount => _accountCount();

  int init(String dataDir) => _withUtf8(dataDir, (p) => _init(p));

  String lastError() => _readOwned(_lastError());

  void log(String message) {
    _withUtf8(message, (p) {
      _log(p);
      return 0;
    });
  }

  /// 修改当前窗口标题；窗口尚未创建时返回 false，可稍后重试。
  bool setWindowTitle(String title) {
    return _withUtf8(title, (p) => _setWindowTitle(p)) == 1;
  }

  /// 指定 tdjson 所在目录（Android 传 nativeLibraryDir；桌面端可省略）。
  int setLibDir(String dir) {
    return _withUtf8(dir, (p) => _setLibDir(p));
  }

  int configSet(String key, String value) {
    return _withUtf8(key, (k) {
      return _withUtf8(value, (v) => _configSet(k, v));
    });
  }

  Map<String, String> getConfig() {
    final raw = _readOwned(_getConfig());
    try {
      final m = jsonDecode(raw);
      if (m is Map) {
        return m.map((k, v) => MapEntry(k.toString(), v?.toString() ?? ''));
      }
    } catch (_) {}
    return <String, String>{};
  }

  bool adblockCheck(String text) {
    if (text.isEmpty) return false;
    return _withUtf8(text, (p) => _adblockCheck(p)) == 1;
  }

  int accountCreate(int apiId, String apiHash, String accountKey) {
    return _withUtf8(apiHash, (h) {
      return _withUtf8(accountKey, (k) => _accountCreate(apiId, h, k));
    });
  }

  int setClientIdentity(String deviceModel, String systemVersion, String applicationVersion) {
    return _withUtf8(deviceModel, (m) {
      return _withUtf8(systemVersion, (s) {
        return _withUtf8(applicationVersion, (v) => _setClientIdentity(m, s, v));
      });
    });
  }

  int accountSend(int handle, String request) {
    return _withUtf8(request, (p) => _accountSend(handle, p));
  }

  int accountDestroy(int handle) => _accountDestroy(handle);

  /// 启动事件轮询（30ms 一次，每轮最多 400 条）。
  void startPolling(void Function(int handle, Map<String, dynamic> data) onEvent, {int intervalMs = 30}) {
    _onEvent = onEvent;
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(Duration(milliseconds: intervalMs), (_) => _drainEvents());
  }

  void stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _onEvent = null;
  }

  void _drainEvents() {
    final cb = _onEvent;
    if (cb == null) return;
    for (var round = 0; round < 4; round++) {
      final ptr = _pollEvents();
      final raw = _readOwned(ptr);
      if (raw.isEmpty || raw == '[]') break;
      dynamic decoded;
      try {
        decoded = jsonDecode(raw);
      } catch (_) {
        continue;
      }
      if (decoded is List) {
        for (final item in decoded) {
          if (item is Map && item['h'] is num && item['d'] is Map) {
            try {
              cb((item['h'] as num).toInt(), Map<String, dynamic>.from(item['d'] as Map));
            } catch (e, st) {
              // 单条事件解析或回调失败不能中断事件轮询，更不能让异常逃出 Timer 回调。
              log('event dispatch failed: $e\n$st');
            }
          }
        }
        if (decoded.length < 400) break;
      } else {
        break;
      }
    }
  }

  T _withUtf8<T>(String s, T Function(Pointer<Uint8>) fn) {
    final bytes = utf8.encode(s);
    final len = bytes.length + 1;
    final ptr = _alloc(len);
    if (ptr == nullptr) throw StateError('tg_alloc 失败');
    final list = ptr.asTypedList(len);
    list.setAll(0, bytes);
    list[bytes.length] = 0;
    try {
      return fn(ptr);
    } finally {
      _freeBuf(ptr, len);
    }
  }

  String _readString(Pointer<Uint8> p) {
    if (p == nullptr) return '';
    var len = 0;
    while (p[len] != 0) {
      len++;
    }
    return utf8.decode(p.asTypedList(len), allowMalformed: true);
  }

  String _readOwned(Pointer<Uint8> p) {
    if (p == nullptr) return '';
    final s = _readString(p);
    _freeString(p);
    return s;
  }

  /// 把系统摄像头桥接的一帧原始 YUV 画面送入 Rust 通话引擎，由 Rust 完成转 RGBA 与旋转。
  bool callPushYuvFrame(int handle, int userId, int width, int height, Uint8List yuv) {
    if (handle == 0 || userId == 0 || width <= 0 || height <= 0 || yuv.isEmpty) {
      return false;
    }
    final ptr = _alloc(yuv.length);
    if (ptr.address == 0) return false;
    try {
      ptr.asTypedList(yuv.length).setAll(0, yuv);
      return _pushYuvFrame(handle, userId, width, height, ptr, yuv.length) == 0;
    } finally {
      _freeBuf(ptr, yuv.length);
    }
  }
}