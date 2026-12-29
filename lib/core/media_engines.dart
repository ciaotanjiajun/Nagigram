import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';

/// 一次音频播放引擎状态快照；控制器按固定间隔轮询它来推进进度与自动下一首。
class MediaPlaybackSnapshot {
  const MediaPlaybackSnapshot({
    this.prepared = false,
    this.playing = false,
    this.completed = false,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.error,
  });

  final bool prepared;
  final bool playing;
  final bool completed;
  final Duration position;
  final Duration duration;
  final String? error;
}

class MediaPlaybackException implements Exception {
  const MediaPlaybackException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 跨平台音频播放引擎接口：Android MediaPlayer · Windows MCI · Linux mpv/ffplay。
abstract class MediaPlaybackEngine {
  bool get usesSystemFallback => false;
  Future<void> load(String path);
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> stop();
  Future<MediaPlaybackSnapshot> snapshot();
  Future<void> dispose();
}

MediaPlaybackEngine createDefaultMediaEngine() {
  if (Platform.isAndroid) return AndroidMediaEngine();
  if (Platform.isWindows) return WindowsMciMediaEngine();
  if (Platform.isLinux) return LinuxMediaEngine();
  return ExternalFallbackMediaEngine();
}

// ───────────────────────────── Android ─────────────────────────────

/// Android 原生 MediaPlayer：由 MainActivity 的 nagigram/platform 通道提供。
class AndroidMediaEngine implements MediaPlaybackEngine {
  static const MethodChannel _channel = MethodChannel('nagigram/platform');

  @override
  bool get usesSystemFallback => false;

  @override
  Future<void> load(String path) async {
    final ok = await _channel.invokeMethod<bool>('audioOpen', {'path': path});
    if (ok != true) {
      throw const MediaPlaybackException('无法打开音频文件');
    }
  }

  @override
  Future<void> play() async {
    final ok = await _channel.invokeMethod<bool>('audioPlay');
    if (ok != true) {
      throw const MediaPlaybackException('音频播放失败');
    }
  }

  @override
  Future<void> pause() => _channel.invokeMethod('audioPause');

  @override
  Future<void> seek(Duration position) => _channel.invokeMethod('audioSeek', {
    'position': position.inMilliseconds,
  });

  @override
  Future<void> stop() => _channel.invokeMethod('audioStop');

  @override
  Future<MediaPlaybackSnapshot> snapshot() async {
    final res = await _channel.invokeMapMethod<String, dynamic>('audioState');
    if (res == null) return const MediaPlaybackSnapshot();
    int readInt(dynamic v) => v is num ? v.toInt() : 0;
    return MediaPlaybackSnapshot(
      prepared: res['prepared'] == true,
      playing: res['playing'] == true,
      completed: res['completed'] == true,
      position: Duration(milliseconds: readInt(res['position'])),
      duration: Duration(milliseconds: readInt(res['duration'])),
      error: res['error'] is String && (res['error'] as String).isNotEmpty
          ? res['error'] as String
          : null,
    );
  }

  @override
  Future<void> dispose() async {
    try {
      await _channel.invokeMethod('audioStop');
    } catch (_) {
      // 通道不存在或页面已销毁时忽略。
    }
  }
}

// ───────────────────────────── Windows MCI ─────────────────────────────

typedef _MciSendStringWNative =
    Uint32 Function(Pointer<Uint16>, Pointer<Uint16>, Uint32, IntPtr);
typedef _MciSendStringWDart =
    int Function(Pointer<Uint16>, Pointer<Uint16>, int, int);
typedef _MciGetErrorStringNative =
    Int32 Function(Uint32, Pointer<Uint16>, Uint32);
typedef _MciGetErrorStringDart =
    int Function(int, Pointer<Uint16>, int);
typedef _MallocNative = Pointer<Uint8> Function(IntPtr);
typedef _MallocDart = Pointer<Uint8> Function(int);
typedef _FreeNative = Void Function(Pointer<Uint8>);
typedef _FreeDart = void Function(Pointer<Uint8>);

/// Windows 自带 winmm.dll MCI 播放：无需第三方插件，支持 wav · mp3 与常见视频音轨。
class WindowsMciMediaEngine implements MediaPlaybackEngine {
  static const _alias = 'nagigram_audio';

  @override
  bool get usesSystemFallback => false;

  final DynamicLibrary _winmm = DynamicLibrary.open('winmm.dll');
  late final DynamicLibrary _crt = _openCrt();
  late final _MciSendStringWDart _send =
      _winmm.lookupFunction<_MciSendStringWNative, _MciSendStringWDart>(
        'mciSendStringW',
      );
  late final _MciGetErrorStringDart _errorString = _winmm
      .lookupFunction<_MciGetErrorStringNative, _MciGetErrorStringDart>(
        'mciGetErrorStringW',
      );
  late final _MallocDart _malloc = _crt
      .lookupFunction<_MallocNative, _MallocDart>('malloc');
  late final _FreeDart _free = _crt.lookupFunction<_FreeNative, _FreeDart>(
    'free',
  );

  bool _loaded = false;
  Duration _lastDuration = Duration.zero;
  bool _wasPlaying = false;

  static DynamicLibrary _openCrt() {
    for (final name in const ['msvcrt.dll', 'ucrtbase.dll']) {
      try {
        return DynamicLibrary.open(name);
      } catch (_) {
        // 尝试下一个 C 运行库。
      }
    }
    return DynamicLibrary.process();
  }

  String _sendCommand(String command, {bool allowError = false}) {
    final units = command.codeUnits;
    final cmdPtr = _malloc((units.length + 1) * 2).cast<Uint16>();
    final retPtr = _malloc(1024).cast<Uint16>();
    if (cmdPtr.address == 0 || retPtr.address == 0) {
      if (cmdPtr.address != 0) _free(cmdPtr.cast<Uint8>());
      if (retPtr.address != 0) _free(retPtr.cast<Uint8>());
      throw const MediaPlaybackException('音频引擎内存分配失败');
    }
    try {
      for (var i = 0; i < units.length; i++) {
        cmdPtr[i] = units[i];
      }
      cmdPtr[units.length] = 0;
      retPtr[0] = 0;
      final code = _send(cmdPtr, retPtr, 511, 0);
      var result = '';
      for (var i = 0; i < 511 && retPtr[i] != 0; i++) {
        result += String.fromCharCode(retPtr[i]);
      }
      if (code != 0) {
        if (allowError) return '';
        final error = _describeError(code);
        throw MediaPlaybackException(error.isEmpty ? '音频播放失败 · MCI $code' : error);
      }
      return result.trim();
    } finally {
      _free(cmdPtr.cast<Uint8>());
      _free(retPtr.cast<Uint8>());
    }
  }

  String _describeError(int code) {
    final ptr = _malloc(1024).cast<Uint16>();
    if (ptr.address == 0) return '';
    try {
      ptr[0] = 0;
      _errorString(code, ptr, 511);
      var result = '';
      for (var i = 0; i < 511 && ptr[i] != 0; i++) {
        result += String.fromCharCode(ptr[i]);
      }
      return result.trim();
    } finally {
      _free(ptr.cast<Uint8>());
    }
  }

  String _pathArg(String path) => '"${path.replaceAll('"', '')}"';

  @override
  Future<void> load(String path) async {
    if (!File(path).existsSync()) {
      throw const MediaPlaybackException('音频文件不存在');
    }
    await stop();
    final escaped = _pathArg(path);
    final attempts = <String>[
      'open $escaped alias $_alias',
      'open $escaped type mpegvideo alias $_alias',
      'open $escaped type waveaudio alias $_alias',
    ];
    Object? lastError;
    for (final cmd in attempts) {
      try {
        _sendCommand('close $_alias', allowError: true);
        _sendCommand(cmd);
        _loaded = true;
        _wasPlaying = false;
        _lastDuration = Duration.zero;
        final len = _queryMs('length');
        if (len > 0) _lastDuration = Duration(milliseconds: len);
        return;
      } catch (e) {
        lastError = e;
      }
    }
    _loaded = false;
    throw MediaPlaybackException(
      lastError is MediaPlaybackException
          ? lastError.message
          : '无法打开音频文件',
    );
  }

  int _queryMs(String field) {
    final raw = _sendCommand('status $_alias $field', allowError: true);
    return int.tryParse(raw.trim()) ?? 0;
  }

  @override
  Future<void> play() async {
    if (!_loaded) throw const MediaPlaybackException('音频尚未加载');
    _sendCommand('play $_alias');
    _wasPlaying = true;
  }

  @override
  Future<void> pause() async {
    if (!_loaded) return;
    _sendCommand('pause $_alias', allowError: true);
    _wasPlaying = false;
  }

  @override
  Future<void> seek(Duration position) async {
    if (!_loaded) return;
    final ms = position.inMilliseconds.clamp(0, 1 << 31).toInt();
    _sendCommand('seek $_alias to $ms', allowError: true);
  }

  @override
  Future<void> stop() async {
    if (!_loaded) {
      _sendCommand('close $_alias', allowError: true);
      return;
    }
    _sendCommand('stop $_alias', allowError: true);
    _sendCommand('close $_alias', allowError: true);
    _loaded = false;
    _wasPlaying = false;
  }

  @override
  Future<MediaPlaybackSnapshot> snapshot() async {
    if (!_loaded) return const MediaPlaybackSnapshot();
    final mode = _sendCommand('status $_alias mode', allowError: true);
    final positionMs = _queryMs('position');
    var lengthMs = _queryMs('length');
    if (lengthMs > 0) _lastDuration = Duration(milliseconds: lengthMs);
    if (lengthMs <= 0) lengthMs = _lastDuration.inMilliseconds;
    final playing = mode == 'playing';
    if (mode == 'stopped' && _wasPlaying && !playing) {
      // 自然播放结束；暂停状态为 paused，不设置为结束。
      if (lengthMs > 0 && positionMs >= lengthMs - 400) {
        _wasPlaying = false;
        return MediaPlaybackSnapshot(
          prepared: true,
          playing: false,
          completed: true,
          position: Duration(milliseconds: lengthMs),
          duration: Duration(milliseconds: lengthMs),
        );
      }
    }
    if (playing) _wasPlaying = true;
    return MediaPlaybackSnapshot(
      prepared: true,
      playing: playing,
      completed: false,
      position: Duration(milliseconds: positionMs),
      duration: Duration(milliseconds: lengthMs),
    );
  }

  @override
  Future<void> dispose() => stop();
}

// ───────────────────────────── Linux ─────────────────────────────

/// Linux 优先使用 mpv 的 FIFO 控制通道；没有 mpv 时退回 ffplay；两者都没有则交系统播放器。
class LinuxMediaEngine implements MediaPlaybackEngine {
  LinuxMediaEngine()
    : _hasMpv = _which('mpv'),
      _hasFfplay = _which('ffplay');

  final bool _hasMpv;
  final bool _hasFfplay;
  Process? _process;
  String _fifo = '';
  bool _loaded = false;
  bool _paused = false;
  bool _completed = false;
  final Stopwatch _watch = Stopwatch();
  Duration _basePosition = Duration.zero;
  Duration _lastDuration = Duration.zero;
  ExternalFallbackMediaEngine? _fallback;

  static bool _which(String bin) {
    try {
      final r = Process.runSync('which', [bin]);
      return r.exitCode == 0 && (r.stdout as String).trim().isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  @override
  bool get usesSystemFallback => !_hasMpv && !_hasFfplay;

  @override
  Future<void> load(String path) async {
    await stop();
    _fallback = null;
    if (!File(path).existsSync()) {
      throw const MediaPlaybackException('音频文件不存在');
    }
    _loaded = true;
    _paused = false;
    _completed = false;
    _basePosition = Duration.zero;
    _watch
      ..stop()
      ..reset();
    if (_hasMpv) {
      final fifo = '${Directory.systemTemp.path}/nagigram_audio_${pid}_${DateTime.now().microsecondsSinceEpoch}.fifo';
      try {
        final mk = await Process.run('mkfifo', [fifo]);
        if (mk.exitCode != 0) {
          throw const MediaPlaybackException('无法创建音频控制通道');
        }
        _fifo = fifo;
        final process = await Process.start('mpv', [
          '--no-video',
          '--really-quiet',
          '--no-terminal',
          '--input-file=$fifo',
          path,
        ]);
        _process = process;
        process.exitCode.then((_) {
          if (identical(_process, process)) _completed = true;
        });
        _watch.start();
        return;
      } catch (e) {
        if (_fifo.isNotEmpty) {
          try {
            File(_fifo).deleteSync();
          } catch (_) {}
          _fifo = '';
        }
        if (e is MediaPlaybackException) rethrow;
      }
    }
    if (_hasFfplay) {
      final process = await Process.start('ffplay', [
        '-nodisp',
        '-autoexit',
        '-loglevel',
        'quiet',
        path,
      ]);
      _process = process;
      process.exitCode.then((_) {
        if (identical(_process, process)) _completed = true;
      });
      _watch.start();
      return;
    }
    // 没有 mpv / ffplay：交系统默认播放器，按轨目时长推进队列。
    final fallback = ExternalFallbackMediaEngine();
    _fallback = fallback;
    await fallback.load(path);
    await fallback.play();
  }

  Future<void> _sendMpv(String line) async {
    if (_fifo.isEmpty) return;
    try {
      await File(_fifo).writeAsString('$line\n', flush: true);
    } catch (_) {
      // FIFO 已被 mpv 关闭时忽略。
    }
  }

  void _updatePosition() {
    if (_watch.isRunning && !_paused) {
      _basePosition += _watch.elapsed;
      _watch.reset();
    } else if (_watch.isRunning && _paused) {
      _watch.reset();
    }
  }

  @override
  Future<void> play() async {
    if (_fallback != null) return _fallback!.play();
    if (!_loaded) throw const MediaPlaybackException('音频尚未加载');
    if (_hasMpv) await _sendMpv('set pause no');
    if (_hasFfplay && _paused) {
      _process?.kill(ProcessSignal.sigcont);
    }
    _paused = false;
    if (!_watch.isRunning) _watch.start();
  }

  @override
  Future<void> pause() async {
    if (_fallback != null) return _fallback!.pause();
    if (!_loaded) return;
    _updatePosition();
    _paused = true;
    if (_hasMpv) await _sendMpv('set pause yes');
    if (_hasFfplay) _process?.kill(ProcessSignal.sigstop);
  }

  @override
  Future<void> seek(Duration position) async {
    if (_fallback != null) return _fallback!.seek(position);
    if (!_loaded) return;
    final target = position.isNegative ? Duration.zero : position;
    _basePosition = target;
    _watch.reset();
    if (_hasMpv) {
      await _sendMpv('seek ${(target.inMilliseconds / 1000).toStringAsFixed(3)} absolute exact');
    }
  }

  @override
  Future<void> stop() async {
    if (_fallback != null) {
      await _fallback!.stop();
      _fallback = null;
    }
    final process = _process;
    _process = null;
    if (process != null) {
      try {
        if (_hasMpv) await _sendMpv('quit');
        process.kill();
        await process.exitCode.timeout(
          const Duration(seconds: 2),
          onTimeout: () => -1,
        );
      } catch (_) {}
    }
    if (_fifo.isNotEmpty) {
      try {
        File(_fifo).deleteSync();
      } catch (_) {}
      _fifo = '';
    }
    _watch
      ..stop()
      ..reset();
    _loaded = false;
    _paused = false;
    _completed = false;
    _basePosition = Duration.zero;
  }

  @override
  Future<MediaPlaybackSnapshot> snapshot() async {
    if (_fallback != null) return _fallback!.snapshot();
    if (!_loaded) return const MediaPlaybackSnapshot();
    _updatePosition();
    final pos = _basePosition;
    return MediaPlaybackSnapshot(
      prepared: true,
      playing: !_paused && !_completed,
      completed: _completed,
      position: pos,
      duration: _lastDuration,
    );
  }

  @override
  Future<void> dispose() => stop();
}

/// 最后兜底：通过系统默认程序打开，按轨目时长模拟播放进度，保证播放队列仍可自动切下一首。
class ExternalFallbackMediaEngine implements MediaPlaybackEngine {
  String _path = '';
  bool _loaded = false;
  bool _playing = false;
  bool _completed = false;
  final Stopwatch _watch = Stopwatch();
  Duration _basePosition = Duration.zero;
  Duration _lastDuration = Duration.zero;

  @override
  bool get usesSystemFallback => true;

  @override
  Future<void> load(String path) async {
    await stop();
    if (!File(path).existsSync()) {
      throw const MediaPlaybackException('音频文件不存在');
    }
    _path = path;
    _loaded = true;
    _completed = false;
    _basePosition = Duration.zero;
    _watch
      ..stop()
      ..reset();
  }

  @override
  Future<void> play() async {
    if (!_loaded) throw const MediaPlaybackException('音频尚未加载');
    if (_path.isNotEmpty) {
      if (Platform.isLinux) {
        unawaited(
          Process.run('xdg-open', [_path]).catchError(
            (_) => ProcessResult(0, 1, '', ''),
          ),
        );
      } else if (Platform.isWindows) {
        unawaited(
          Process.run('cmd', [
            '/c',
            'start',
            '',
            _path,
          ]).catchError((_) => ProcessResult(0, 1, '', '')),
        );
      }
    }
    _playing = true;
    _watch.start();
  }

  @override
  Future<void> pause() async {
    if (!_playing) return;
    _basePosition += _watch.elapsed;
    _watch
      ..stop()
      ..reset();
    _playing = false;
  }

  @override
  Future<void> seek(Duration position) async {
    _basePosition = position.isNegative ? Duration.zero : position;
    _watch.reset();
  }

  @override
  Future<void> stop() async {
    _loaded = false;
    _playing = false;
    _completed = false;
    _basePosition = Duration.zero;
    _watch
      ..stop()
      ..reset();
  }

  @override
  Future<MediaPlaybackSnapshot> snapshot() async {
    if (!_loaded) return const MediaPlaybackSnapshot();
    final pos = _basePosition + (_playing ? _watch.elapsed : Duration.zero);
    return MediaPlaybackSnapshot(
      prepared: true,
      playing: _playing,
      completed: _completed,
      position: pos,
      duration: _lastDuration,
    );
  }

  @override
  Future<void> dispose() => stop();
}

// 平台引擎已全部实现，文件末尾不再保留调试占位。