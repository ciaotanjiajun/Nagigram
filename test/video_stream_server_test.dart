import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/video_stream_server.dart';

void main() {
  tearDown(() async {
    VideoStreamServer.instance.onRequestOffset = null;
    await VideoStreamServer.instance.close();
  });

  test('文件尾部 moov 区间已落盘时可以立即起播，无需等待前缀下载完', () async {
    final dir = await Directory.systemTemp.createTemp('nagigram_video_stream_');
    final data = List<int>.generate(200, (i) => i % 251);
    final file = File('${dir.path}${Platform.pathSeparator}tail.mp4');
    await file.writeAsBytes(data, flush: true);
    try {
      final server = VideoStreamServer.instance;
      final url = await server.urlFor(
        fileId: 4201,
        path: file.path,
        totalBytes: data.length,
        availableBytes: 0,
        completed: false,
      );
      server.markRange(4201, 150, 50);
      final client = HttpClient();
      try {
        final request = await client.getUrl(Uri.parse(url));
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=150-199');
        final response = await request.close();
        expect(response.statusCode, HttpStatus.partialContent);
        expect(
          response.headers.value(HttpHeaders.contentRangeHeader),
          'bytes 150-199/200',
        );
        final received = await response.fold<List<int>>(
          <int>[],
          (all, chunk) => all..addAll(chunk),
        );
        expect(received, data.sublist(150));
      } finally {
        client.close(force: true);
      }
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('前缀按 updateFile 进度持续写出，等待续传时不反复切 offset', () async {
    final dir = await Directory.systemTemp.createTemp('nagigram_video_stream_');
    final data = List<int>.generate(300, (i) => (i * 7) % 256);
    final file = File('${dir.path}${Platform.pathSeparator}prefix.mp4');
    await file.writeAsBytes(data, flush: true);
    try {
      final server = VideoStreamServer.instance;
      final requested = <int>[];
      server.onRequestOffset = (fileId, offset) async {
        requested.add(offset);
      };
      final url = await server.urlFor(
        fileId: 4202,
        path: file.path,
        totalBytes: data.length,
        availableBytes: 60,
        completed: false,
        downloadOffset: 0,
      );
      final client = HttpClient();
      try {
        final request = await client.getUrl(Uri.parse(url));
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-299');
        final response = await request.close();
        expect(response.statusCode, HttpStatus.partialContent);
        final bodyFuture = response.fold<List<int>>(
          <int>[],
          (all, chunk) => all..addAll(chunk),
        );
        // 让服务端读空已落盘前缀并进入等待；此时 TDLib 原本就在从 0 继续下载，
        // 不应再收到任何切 offset 请求，否则会每 400ms 重置一次下载。
        await Future<void>.delayed(const Duration(milliseconds: 700));
        expect(requested, isEmpty);
        server.updateFile(
          fileId: 4202,
          path: file.path,
          totalBytes: data.length,
          availableBytes: 160,
          prefixBytes: 160,
          downloadOffset: 0,
          completed: false,
        );
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(requested, isEmpty);
        server.updateFile(
          fileId: 4202,
          path: file.path,
          totalBytes: data.length,
          availableBytes: data.length,
          prefixBytes: data.length,
          downloadOffset: 0,
          completed: true,
        );
        final received = await bodyFuture;
        expect(received, data);
        expect(requested, isEmpty);
      } finally {
        client.close(force: true);
      }
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('播放器跳到未缓存位置时只在请求开始时切一次目标 offset', () async {
    final dir = await Directory.systemTemp.createTemp('nagigram_video_stream_');
    final data = List<int>.generate(400, (i) => (i * 11) % 256);
    final file = File('${dir.path}${Platform.pathSeparator}seek.mp4');
    await file.writeAsBytes(data, flush: true);
    try {
      final server = VideoStreamServer.instance;
      final requested = <int>[];
      server.onRequestOffset = (fileId, offset) async {
        requested.add(offset);
      };
      final url = await server.urlFor(
        fileId: 4203,
        path: file.path,
        totalBytes: data.length,
        availableBytes: 0,
        completed: false,
        downloadOffset: 0,
      );
      final client = HttpClient();
      try {
        final request = await client.getUrl(Uri.parse(url));
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=200-399');
        final responseFuture = request.close();
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(requested, [200]);
        server.updateFile(
          fileId: 4203,
          path: file.path,
          totalBytes: data.length,
          availableBytes: 200,
          prefixBytes: 200,
          downloadOffset: 200,
          completed: true,
        );
        final response = await responseFuture;
        expect(response.statusCode, HttpStatus.partialContent);
        expect(
          response.headers.value(HttpHeaders.contentRangeHeader),
          'bytes 200-399/400',
        );
        final received = await response.fold<List<int>>(
          <int>[],
          (all, chunk) => all..addAll(chunk),
        );
        expect(received, data.sublist(200));
        expect(requested, [200]);
      } finally {
        client.close(force: true);
      }
    } finally {
      await dir.delete(recursive: true);
    }
  });
}