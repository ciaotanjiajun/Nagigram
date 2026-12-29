import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'media_engines.dart';

/// 一首可加入应用内播放队列的音频。
class PlaybackTrack {
  const PlaybackTrack({
    required this.id,
    required this.title,
    this.subtitle = '',
    this.localPath = '',
    this.duration = Duration.zero,
    this.chatId,
    this.messageId,
    this.resolvePath,
    this.onPrefetch,
  });

  final String id;
  final String title;
  final String subtitle;
  final String localPath;
  final Duration duration;
  final int? chatId;
  final int? messageId;

  /// 尚未下载时按需解析本地文件；返回 null 表示下载失败。
  final Future<String?> Function()? resolvePath;

  /// 下载加速开启时预取后续音频的回调。
  final void Function()? onPrefetch;
}

/// 跨页面共享的应用内播放控制器：单曲 · 队列 · 连续自动下一首 · 进度轮询。
class MediaPlayerController extends ChangeNotifier {
  MediaPlayerController({MediaPlaybackEngine? engine, bool autoTick = true})
    : _engine = engine ?? createDefaultMediaEngine(),
      _autoTick = autoTick;

  static final MediaPlayerController instance = MediaPlayerController();

  final MediaPlaybackEngine _engine;
  final bool _autoTick;

  final List<PlaybackTrack> _queue = [];
  int _currentIndex = -1;
  int _generation = 0;
  String _currentPath = '';
  bool _loading = false;
  bool _playing = false;
  bool _polling = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  String? _error;
  Timer? _timer;

  List<PlaybackTrack> get queue => List.unmodifiable(_queue);
  int get currentIndex => _currentIndex;
  PlaybackTrack? get current =>
      _currentIndex >= 0 && _currentIndex < _queue.length
      ? _queue[_currentIndex]
      : null;
  bool get hasTrack => current != null;
  bool get loading => _loading;
  bool get playing => _playing;
  bool get usesSystemFallback => _engine.usesSystemFallback;
  Duration get position => _position;
  Duration get duration => _duration;
  String? get error => _error;
  double get progress {
    if (_duration.inMilliseconds <= 0) return 0;
    return (_position.inMilliseconds / _duration.inMilliseconds).clamp(0.0, 1.0);
  }

  /// 用一组音轨替换播放队列并从 [startIndex] 开始播放。
  Future<void> openQueue(
    List<PlaybackTrack> tracks, {
    int startIndex = 0,
  }) async {
    if (tracks.isEmpty) return;
    _queue
      ..clear()
      ..addAll(tracks);
    final index = startIndex.clamp(0, _queue.length - 1);
    await playAt(index);
  }

  Future<void> addToQueue(List<PlaybackTrack> tracks, {bool playNow = false}) async {
    if (tracks.isEmpty) return;
    _queue.addAll(tracks);
    notifyListeners();
    if (playNow && !hasTrack) {
      await playAt(0);
    }
  }

  Future<void> playAt(int index) async {
    if (index < 0 || index >= _queue.length) return;
    final gen = ++_generation;
    final track = _queue[index];
    _currentIndex = index;
    _loading = true;
    _playing = false;
    _error = null;
    _position = Duration.zero;
    _duration = track.duration;
    _currentPath = '';
    notifyListeners();
    try {
      var path = track.localPath;
      if (path.isEmpty || !File(path).existsSync()) {
        final resolver = track.resolvePath;
        if (resolver == null) {
          throw const MediaPlaybackException('音频尚未下载');
        }
        path = (await resolver()) ?? '';
        if (gen != _generation) return;
      }
      if (path.isEmpty || !File(path).existsSync()) {
        throw const MediaPlaybackException('音频下载未完成');
      }
      await _engine.load(path);
      if (gen != _generation) return;
      _currentPath = path;
      await _engine.play();
      if (gen != _generation) return;
      _loading = false;
      _playing = true;
      notifyListeners();
      _prefetchFollowing(index);
      _startPolling();
    } catch (e) {
      if (gen != _generation) return;
      _loading = false;
      _playing = false;
      _error = e is MediaPlaybackException
          ? e.message
          : e.toString().replaceFirst('Exception: ', '');
      notifyListeners();
    }
  }

  void _prefetchFollowing(int index) {
    for (var step = 1; step <= 2; step++) {
      final i = index + step;
      if (i >= _queue.length) break;
      final next = _queue[i];
      try {
        next.onPrefetch?.call();
      } catch (_) {
        // 预取失败不影响当前播放。
      }
    }
  }

  void _startPolling() {
    _timer?.cancel();
    if (!_autoTick) return;
    _timer = Timer.periodic(const Duration(milliseconds: 400), (_) {
      unawaited(_poll());
    });
  }

  Future<void> _poll() async {
    if (_polling || !hasTrack || _loading) return;
    _polling = true;
    try {
      final snap = await _engine.snapshot();
      if (!hasTrack) return;
      if (snap.error != null && snap.error!.isNotEmpty) {
        _error = snap.error;
        _playing = false;
        notifyListeners();
        return;
      }
      if (snap.duration > Duration.zero && snap.duration != _duration) {
        _duration = snap.duration;
      }
      _position = snap.position;
      final reachedEnd =
          snap.completed ||
          (_duration > Duration.zero &&
              !snap.playing &&
              _playing &&
              snap.position >= _duration - const Duration(milliseconds: 250));
      if (reachedEnd) {
        _playing = false;
        await _advanceAfterEnd();
        return;
      }
      _playing = snap.playing;
      notifyListeners();
    } catch (_) {
      // 轮询瞬时失败等待下一轮。
    } finally {
      _polling = false;
    }
  }

  Future<void> _advanceAfterEnd() async {
    final next = _currentIndex + 1;
    if (next < _queue.length) {
      await playAt(next);
      return;
    }
    _position = _duration;
    _playing = false;
    notifyListeners();
  }

  Future<void> toggle() async {
    final track = current;
    if (track == null || _loading) return;
    if (_error != null) {
      await playAt(_currentIndex);
      return;
    }
    try {
      if (_playing) {
        await _engine.pause();
        _playing = false;
      } else {
        if (_duration > Duration.zero && _position >= _duration) {
          await _engine.seek(Duration.zero);
          _position = Duration.zero;
        }
        await _engine.play();
        _playing = true;
        _startPolling();
      }
      notifyListeners();
    } catch (e) {
      _error = e.toString().replaceFirst('Exception: ', '');
      _playing = false;
      notifyListeners();
    }
  }

  Future<void> next() async {
    if (_queue.isEmpty) return;
    final nextIndex = (_currentIndex + 1) % _queue.length;
    await playAt(nextIndex);
  }

  Future<void> previous() async {
    if (_queue.isEmpty) return;
    if (_position > const Duration(seconds: 3)) {
      await seek(Duration.zero);
      return;
    }
    final prev = _currentIndex <= 0 ? _queue.length - 1 : _currentIndex - 1;
    await playAt(prev);
  }

  Future<void> seek(Duration target) async {
    if (!hasTrack || _loading) return;
    var value = target.isNegative ? Duration.zero : target;
    if (_duration > Duration.zero && value > _duration) value = _duration;
    try {
      await _engine.seek(value);
      _position = value;
      notifyListeners();
    } catch (e) {
      _error = e.toString().replaceFirst('Exception: ', '');
      notifyListeners();
    }
  }

  Future<void> removeAt(int index) async {
    if (index < 0 || index >= _queue.length) return;
    final removingCurrent = index == _currentIndex;
    _queue.removeAt(index);
    if (_queue.isEmpty) {
      await stop();
      return;
    }
    if (index < _currentIndex) {
      _currentIndex--;
      notifyListeners();
      return;
    }
    if (removingCurrent) {
      final nextIndex = index >= _queue.length ? 0 : index;
      await playAt(nextIndex);
    } else {
      notifyListeners();
    }
  }

  Future<void> stop() async {
    ++_generation;
    _timer?.cancel();
    _timer = null;
    try {
      await _engine.stop();
    } catch (_) {}
    _queue.clear();
    _currentIndex = -1;
    _currentPath = '';
    _loading = false;
    _playing = false;
    _position = Duration.zero;
    _duration = Duration.zero;
    _error = null;
    notifyListeners();
  }

  /// 仅停止当前曲目但保留队列（用于页面或账号切换清理）。
  Future<void> pause() async {
    if (!_playing) return;
    await _engine.pause();
    _playing = false;
    notifyListeners();
  }

  String get debugCurrentPath => _currentPath;

  @override
  void dispose() {
    _timer?.cancel();
    unawaited(_engine.dispose());
    super.dispose();
  }
}