import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

/// 把 TDLib 正在下载的视频文件通过本地 HTTP 服务暴露为可拖动/可渐进播放的流。
///
/// TDLib 后台按顺序写入 `local.path`，`updateFile` 会持续推送
/// `downloaded_prefix_size`。播放器向本机 HTTP 端口请求 Range 时，
/// 这里只读取已经落盘的前缀；前缀不够时等待下一次 updateFile，再继续写出。
/// 这样不用等整个视频下载完，就能在应用内播放器里边下边播。
class VideoStreamServer {
  VideoStreamServer._();

  static final VideoStreamServer instance = VideoStreamServer._();

  HttpServer? _server;
  Future<int>? _starting;
  final Map<int, _StreamEntry> _entries = {};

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
  }) async {
    final port = await _ensurePort();
    final entry = _entries.putIfAbsent(fileId, () => _StreamEntry());
    entry.update(
      path: path,
      totalBytes: totalBytes,
      availableBytes: availableBytes,
      completed: completed,
    );
    return 'http://127.0.0.1:$port/video/$fileId';
  }

  void updateFile({
    required int fileId,
    String? path,
    int? totalBytes,
    int? availableBytes,
    bool? completed,
  }) {
    final entry = _entries[fileId];
    if (entry == null) return;
    entry.update(
      path: path,
      totalBytes: totalBytes,
      availableBytes: availableBytes,
      completed: completed,
    );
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

class _StreamEntry {
  String path = '';
  int totalBytes = 0;
  int availableBytes = 0;
  bool completed = false;
  bool failed = false;
  String? error;
  Completer<void>? _wake;

  void update({
    String? path,
    int? totalBytes,
    int? availableBytes,
    bool? completed,
  }) {
    if (path != null && path.isNotEmpty) this.path = path;
    if (totalBytes != null && totalBytes > 0) this.totalBytes = totalBytes;
    final done = completed ?? this.completed;
    if (availableBytes != null) {
      var next = availableBytes < 0 ? 0 : availableBytes;
      if (this.totalBytes > 0) next = math.min(next, this.totalBytes);
      if (next > this.availableBytes) this.availableBytes = next;
    }
    if (done) {
      this.completed = true;
      if (this.totalBytes > 0 && this.availableBytes < this.totalBytes) {
        this.availableBytes = this.totalBytes;
      }
      failed = false;
      error = null;
    }
    _notify();
  }

  void fail([String? message]) {
    failed = true;
    error = message;
    _notify();
  }

  void _notify() {
    final waiter = _wake;
    _wake = null;
    if (waiter != null && !waiter.isCompleted) waiter.complete();
  }

  Future<void> _waitChange(Duration timeout) async {
    final waiter = _wake ??= Completer<void>();
    await waiter.future.timeout(timeout, onTimeout: () {});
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
    await response.flush();

    final targetEnd = totalBytes > 0 ? end : -1;
    var position = start;
    RandomAccessFile? raf;
    try {
      while (true) {
        if (failed) break;
        if (targetEnd >= 0 && position > targetEnd) break;

        var available = availableBytes;
        var fileLength = 0;
        if (path.isNotEmpty) {
          final file = File(path);
          if (await file.exists()) {
            if (raf == null) raf = await file.open(mode: FileMode.read);
            fileLength = await raf.length();
            if (completed && fileLength > available) available = fileLength;
            if (available > fileLength) available = fileLength;
          }
        }
        if (raf != null && position < available) {
          final remaining = targetEnd >= 0
              ? targetEnd - position + 1
              : available - position;
          final want = math.min(
            math.min(remaining, available - position),
            256 * 1024,
          );
          if (want > 0) {
            await raf.setPosition(position);
            final bytes = await raf.read(want);
            if (bytes.isEmpty) {
              await Future<void>.delayed(const Duration(milliseconds: 30));
              continue;
            }
            response.add(bytes);
            await response.flush();
            position += bytes.length;
            continue;
          }
        }
        if (completed) {
          if (targetEnd < 0) break;
          final expectedLength = targetEnd + 1;
          if (fileLength >= expectedLength) break;
          if (targetEnd >= 0 && position > targetEnd) break;
        }
        await _waitChange(const Duration(seconds: 1));
      }
    } finally {
      await raf?.close();
    }
    try {
      await response.close();
    } catch (_) {}
  }
}