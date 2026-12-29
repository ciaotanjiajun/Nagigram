import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

/// 把 TDLib 正在下载的视频文件通过本地 HTTP 服务暴露为可拖动/可渐进播放的流。
///
/// TDLib 支持从任意 offset 下载文件片段；播放器向本机 HTTP 端口请求 Range 时，
/// 这里只读取已经落盘的区间。前缀不够时等待下一次 updateFile，再继续写出；
/// 播放器跳到尚未下载的位置时，通过 [onRequestOffset] 让 TDLib 优先下载该位置。
/// 这样不用等整个视频下载完，就能在播放器里边下边播并拖动进度。
class VideoStreamServer {
  VideoStreamServer._();

  static final VideoStreamServer instance = VideoStreamServer._();

  HttpServer? _server;
  Future<int>? _starting;
  final Map<int, _StreamEntry> _entries = {};

  /// 播放器需要某个尚未落盘的 offset 时回调；由 TdAccount 切到该 offset 下载。
  Future<void> Function(int fileId, int offset)? onRequestOffset;

  Future<int> _ensurePort() async {
    final existing = _server;
    if (existing != null) return existing.port;
    final pending = _starting;
    if (pending != null) return pending;
    final future = () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.autoCompress = false;
      _server = server;
      server.listen(_handle, onError: (_) {});
      return server.port;
    }();
    _starting = future;
    try {
      return await future;
    } finally {
      if (identical(_starting, future)) _starting = null;
    }
  }

  Future<String> urlFor({
    required int fileId,
    required String path,
    required int totalBytes,
    required int availableBytes,
    required bool completed,
    int downloadOffset = 0,
  }) async {
    final port = await _ensurePort();
    final entry = _entries.putIfAbsent(fileId, () => _StreamEntry(fileId));
    entry.update(
      path: path,
      totalBytes: totalBytes,
      availableBytes: availableBytes,
      completed: completed,
      downloadOffset: downloadOffset,
      prefixBytes: availableBytes,
    );
    return 'http://127.0.0.1:$port/video/$fileId';
  }

  void updateFile({
    required int fileId,
    String? path,
    int? totalBytes,
    int? availableBytes,
    bool? completed,
    int? downloadOffset,
    int? prefixBytes,
  }) {
    final entry = _entries[fileId];
    if (entry == null) return;
    entry.update(
      path: path,
      totalBytes: totalBytes,
      availableBytes: availableBytes,
      completed: completed,
      downloadOffset: downloadOffset,
      prefixBytes: prefixBytes,
    );
  }

  /// 记录一段已经下载落盘的文件区间，例如预先取回的 MP4 moov 元数据。
  void markRange(int fileId, int offset, int length) {
    final entry = _entries[fileId];
    if (entry == null) return;
    entry.markRange(offset, length);
  }

  void failFile(int fileId, [String? message]) {
    _entries[fileId]?.fail(message);
  }

  Future<void> close() async {
    for (final entry in _entries.values) {
      entry.fail('服务已关闭');
    }
    _entries.clear();
    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      final segments = request.uri.pathSegments;
      if (segments.length != 2 || segments[0] != 'video') {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      final fileId = int.tryParse(segments[1]);
      final entry = fileId == null ? null : _entries[fileId];
      if (entry == null) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        await response.close();
        return;
      }
      await entry.serve(request);
    } catch (_) {
      try {
        await response.close();
      } catch (_) {}
    }
  }
}

class _ByteRange {
  _ByteRange(this.start, this.end);

  final int start;

  /// 开区间结束位置（不包含该字节）。
  final int end;
}

class _StreamEntry {
  _StreamEntry(this.fileId);

  final int fileId;
  String path = '';
  int totalBytes = 0;
  int downloadOffset = 0;
  bool completed = false;
  bool failed = false;
  String? error;
  final List<Completer<void>> _waiters = [];
  final List<_ByteRange> _ranges = [];

  void update({
    String? path,
    int? totalBytes,
    int? availableBytes,
    bool? completed,
    int? downloadOffset,
    int? prefixBytes,
  }) {
    if (path != null && path.isNotEmpty) this.path = path;
    if (totalBytes != null && totalBytes > 0) {
      this.totalBytes = totalBytes;
      _clampRanges();
    }
    final done = completed ?? this.completed;
    if (done) {
      this.completed = true;
      if (this.totalBytes > 0) {
        _ranges
          ..clear()
          ..add(_ByteRange(0, this.totalBytes));
      }
      failed = false;
      error = null;
      _notify();
      return;
    }
    if (downloadOffset != null) {
      this.downloadOffset = downloadOffset < 0 ? 0 : downloadOffset;
    }
    var prefix = prefixBytes;
    if (prefix == null && availableBytes != null && this.downloadOffset == 0) {
      prefix = availableBytes;
    }
    if (prefix != null) {
      var next = prefix < 0 ? 0 : prefix;
      if (this.totalBytes > 0) next = math.min(next, this.totalBytes);
      if (next > 0) {
        _addRange(this.downloadOffset, this.downloadOffset + next);
      }
    }
    _notify();
  }

  void markRange(int offset, int length) {
    if (length <= 0 || offset < 0) return;
    _addRange(offset, offset + length);
    _notify();
  }

  void _addRange(int start, int end) {
    if (end <= start) return;
    final s = math.max(0, start);
    var e = end;
    if (totalBytes > 0) e = math.min(e, totalBytes);
    if (e <= s) return;
    final next = <_ByteRange>[];
    var mergedStart = s;
    var mergedEnd = e;
    for (final range in _ranges) {
      if (range.end < mergedStart || range.start > mergedEnd) {
        next.add(range);
      } else {
        mergedStart = math.min(mergedStart, range.start);
        mergedEnd = math.max(mergedEnd, range.end);
      }
    }
    next.add(_ByteRange(mergedStart, mergedEnd));
    next.sort((a, b) => a.start.compareTo(b.start));
    _ranges
      ..clear()
      ..addAll(next);
  }

  void _clampRanges() {
    if (totalBytes <= 0) return;
    final next = <_ByteRange>[];
    for (final range in _ranges) {
      if (range.start >= totalBytes) continue;
      next.add(_ByteRange(range.start, math.min(range.end, totalBytes)));
    }
    _ranges
      ..clear()
      ..addAll(next);
  }

  int? _availableEndAt(int position) {
    for (final range in _ranges) {
      if (range.start <= position && position < range.end) return range.end;
    }
    return null;
  }

  void fail([String? message]) {
    failed = true;
    error = message;
    _notify();
  }

  void _notify() {
    if (_waiters.isEmpty) return;
    final waiters = List<Completer<void>>.of(_waiters);
    _waiters.clear();
    for (final waiter in waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
  }

  Future<void> _waitChange(Duration timeout) async {
    final waiter = Completer<void>();
    _waiters.add(waiter);
    try {
      await waiter.future.timeout(timeout, onTimeout: () {});
    } finally {
      _waiters.remove(waiter);
    }
  }

  Future<void> serve(HttpRequest request) async {
    final response = request.response;
    response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');

    if (totalBytes <= 0) {
      final deadline = DateTime.now().add(const Duration(seconds: 8));
      while (totalBytes <= 0 &&
          !failed &&
          !completed &&
          DateTime.now().isBefore(deadline)) {
        await _waitChange(const Duration(seconds: 1));
      }
    }
    if (failed) {
      response.statusCode = HttpStatus.badGateway;
      response.write(error ?? '视频缓存不可用');
      await response.close();
      return;
    }
    if (totalBytes <= 0 && path.isNotEmpty) {
      final file = File(path);
      if (await file.exists()) {
        final length = await file.length();
        if (length > 0) totalBytes = length;
      }
    }

    var start = 0;
    var end = totalBytes > 0 ? totalBytes - 1 : -1;
    var partial = false;
    final range = request.headers.value(HttpHeaders.rangeHeader);
    if (range != null && range.startsWith('bytes=')) {
      final spec = range.substring(6).split(',').first.trim();
      final dash = spec.indexOf('-');
      if (dash >= 0) {
        final left = spec.substring(0, dash).trim();
        final right = spec.substring(dash + 1).trim();
        final s = left.isEmpty ? null : int.tryParse(left);
        final e = right.isEmpty ? null : int.tryParse(right);
        if (s != null) {
          start = s;
          if (e != null && e >= start) end = e;
          partial = true;
        } else if (left.isEmpty && e != null && e > 0 && totalBytes > 0) {
          start = math.max(0, totalBytes - e);
          end = totalBytes - 1;
          partial = true;
        }
      }
    }
    if (totalBytes > 0) {
      end = math.min(end < 0 ? totalBytes - 1 : end, totalBytes - 1);
    }
    if (start < 0 ||
        (totalBytes > 0 && start >= totalBytes) ||
        (end >= 0 && start > end)) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      if (totalBytes > 0) {
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */$totalBytes',
        );
      }
      await response.close();
      return;
    }

    response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');
    if (partial && totalBytes > 0) {
      response.statusCode = HttpStatus.partialContent;
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/$totalBytes',
      );
      response.contentLength = end - start + 1;
    } else if (totalBytes > 0) {
      response.statusCode = HttpStatus.ok;
      response.contentLength = end >= start ? end - start + 1 : totalBytes;
    } else {
      response.statusCode = HttpStatus.ok;
    }
    if (request.method == 'HEAD') {
      await response.close();
      return;
    }
    // 只在请求开始时决定是否让 TDLib 切到目标 offset，例如拖动进度条后
    // 新 Range 请求落在尚未下载的区间。顺序播放时缓冲区读到头只需等待
    // TDLib 继续向下写，绝不能在每次等待时再次切 offset，否则会每 400ms
    // 重置一次 TDLib 下载，导致边下边播反复卡顿且始终下载不完。
    final requestCovered =
        completed ||
        _availableEndAt(start) != null ||
        (totalBytes > 0 && start >= totalBytes);
    if (!requestCovered && start != downloadOffset) {
      try {
        await VideoStreamServer.instance.onRequestOffset?.call(
          fileId,
          start,
        );
      } catch (_) {}
    }
    await response.flush();

    final targetEnd = totalBytes > 0 ? end : -1;
    var position = start;
    RandomAccessFile? raf;
    try {
      while (true) {
        if (failed) break;
        if (targetEnd >= 0 && position > targetEnd) break;

        var fileLength = 0;
        if (path.isNotEmpty) {
          final file = File(path);
          if (await file.exists()) {
            if (raf == null) raf = await file.open(mode: FileMode.read);
            fileLength = await raf.length();
          }
        }
        int? rangeEnd;
        if (completed) {
          rangeEnd = totalBytes > 0 ? totalBytes : fileLength;
        } else {
          rangeEnd = _availableEndAt(position);
        }
        if (raf != null && rangeEnd != null && position < rangeEnd) {
          if (fileLength > 0) rangeEnd = math.min(rangeEnd, fileLength);
          if (position < rangeEnd) {
            final remaining = targetEnd >= 0
                ? targetEnd - position + 1
                : rangeEnd - position;
            final want = math.min(
              math.min(remaining, rangeEnd - position),
              128 * 1024,
            );
            if (want > 0) {
              await raf.setPosition(position);
              final bytes = await raf.read(want);
              if (bytes.isEmpty) {
                await Future<void>.delayed(
                  const Duration(milliseconds: 30),
                );
                continue;
              }
              response.add(bytes);
              await response.flush();
              position += bytes.length;
              continue;
            }
          }
        }
        if (completed) {
          if (targetEnd >= 0 && position > targetEnd) break;
          if (fileLength > position) {
            continue;
          }
          if (targetEnd < 0) break;
          break;
        }
        await _waitChange(const Duration(milliseconds: 400));
      }
    } finally {
      await raf?.close();
    }
    try {
      await response.close();
    } catch (_) {}
  }
}