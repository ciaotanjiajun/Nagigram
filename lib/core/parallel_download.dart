import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

class ParallelDownloadException implements Exception {
  const ParallelDownloadException(this.message);

  final String message;

  @override
  String toString() => message;
}

class _RangeUnsupported implements Exception {
  const _RangeUnsupported();
}

/// 并行分片下载：在服务端支持 `Accept-Ranges: bytes` 时把文件拆成多段
/// 用独立 Range 请求同时下载，最后按顺序合并；不支持 Range 时自动退回单连接。
Future<void> downloadHttpParallel(
  Uri url,
  File target, {
  int connections = 4,
  int expectedSize = 0,
  Map<String, String> headers = const {},
  Duration timeout = const Duration(seconds: 20),
  required void Function(int received, int total) onProgress,
}) async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..maxConnectionsPerHost = connections.clamp(1, 8);
  try {
    if (connections < 2) {
      await _downloadSequential(
        client,
        url,
        target,
        headers: headers,
        timeout: timeout,
        expectedSize: expectedSize,
        onProgress: onProgress,
      );
      return;
    }

    var total = expectedSize;
    var acceptRanges = false;
    try {
      final probe = await client.headUrl(url).timeout(timeout);
      probe.followRedirects = true;
      probe.maxRedirects = 5;
      _applyHeaders(probe, headers);
      final response = await probe.close().timeout(timeout);
      await response.drain<void>().catchError((_) {});
      if (response.statusCode == 200) {
        if (response.contentLength > 0) total = response.contentLength;
        acceptRanges =
            (response.headers.value(HttpHeaders.acceptRangesHeader) ?? '')
                .toLowerCase()
                .contains('bytes');
      }
    } catch (_) {
      // 探测失败时下一步会退回单连接下载。
    }

    if (!acceptRanges || total < 512 * 1024) {
      await _downloadSequential(
        client,
        url,
        target,
        headers: headers,
        timeout: timeout,
        expectedSize: total,
        onProgress: onProgress,
      );
      return;
    }

    final chunkSize = 512 * 1024;
    final workers = math.min(
      connections.clamp(2, 8),
      math.max(2, (total / chunkSize).ceil()),
    );
    final partSize = (total / workers).ceil();
    final parts = <File>[];
    for (var i = 0; i < workers; i++) {
      final start = i * partSize;
      final end = math.min(total - 1, (i + 1) * partSize - 1);
      if (start > end) break;
      parts.add(File('${target.path}.part$i'));
    }
    for (final part in parts) {
      if (part.existsSync()) part.deleteSync();
    }

    var received = 0;
    Future<void> fetchPart(int i) async {
      final start = i * partSize;
      final end = math.min(total - 1, (i + 1) * partSize - 1);
      final expected = end - start + 1;
      final request = await client.getUrl(url).timeout(timeout);
      request.followRedirects = true;
      request.maxRedirects = 5;
      _applyHeaders(request, headers);
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-$end');
      final response = await request.close().timeout(timeout);
      if (response.statusCode != 206) {
        await response.drain<void>().catchError((_) {});
        throw const _RangeUnsupported();
      }
      final sink = parts[i].openWrite();
      var got = 0;
      try {
        await for (final chunk in response.timeout(
          const Duration(seconds: 45),
        )) {
          sink.add(chunk);
          got += chunk.length;
          received += chunk.length;
          onProgress(received, total);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      if (got != expected) {
        throw ParallelDownloadException('分片下载不完整：$got/$expected');
      }
    }

    try {
      await Future.wait([for (var i = 0; i < parts.length; i++) fetchPart(i)]);
    } on _RangeUnsupported {
      for (final part in parts) {
        try {
          if (part.existsSync()) part.deleteSync();
        } catch (_) {}
      }
      await _downloadSequential(
        client,
        url,
        target,
        headers: headers,
        timeout: timeout,
        expectedSize: total,
        onProgress: onProgress,
      );
      return;
    }

    if (target.existsSync()) target.deleteSync();
    final out = target.openWrite();
    try {
      for (final part in parts) {
        if (part.existsSync()) {
          await out.addStream(part.openRead());
        }
      }
      await out.flush();
    } finally {
      await out.close();
      for (final part in parts) {
        try {
          if (part.existsSync()) part.deleteSync();
        } catch (_) {}
      }
    }
    final merged = target.lengthSync();
    if (expectedSize > 0 && merged != expectedSize) {
      throw ParallelDownloadException('合并后大小不一致：$merged/$expectedSize');
    }
    onProgress(merged, total > 0 ? total : merged);
  } finally {
    client.close(force: true);
  }
}

void _applyHeaders(HttpClientRequest request, Map<String, String> headers) {
  headers.forEach(request.headers.set);
  if (!headers.containsKey(HttpHeaders.acceptEncodingHeader)) {
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
  }
  if (!headers.containsKey(HttpHeaders.acceptHeader)) {
    request.headers.set(HttpHeaders.acceptHeader, 'application/octet-stream');
  }
}

Future<void> _downloadSequential(
  HttpClient client,
  Uri url,
  File target, {
  required Map<String, String> headers,
  required Duration timeout,
  required int expectedSize,
  required void Function(int received, int total) onProgress,
}) async {
  final request = await client.getUrl(url).timeout(timeout);
  request.followRedirects = true;
  request.maxRedirects = 5;
  _applyHeaders(request, headers);
  final response = await request.close().timeout(timeout);
  if (response.statusCode != 200) {
    await response.drain<void>().catchError((_) {});
    throw ParallelDownloadException('下载失败：HTTP ${response.statusCode}');
  }
  final contentLength = response.contentLength;
  final total = contentLength > 0 ? contentLength : expectedSize;
  final sink = target.openWrite();
  var received = 0;
  try {
    await for (final chunk in response.timeout(
      const Duration(seconds: 45),
    )) {
      sink.add(chunk);
      received += chunk.length;
      onProgress(received, total);
    }
    await sink.flush();
  } finally {
    await sink.close();
  }
}