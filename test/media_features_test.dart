import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/media_engines.dart';
import 'package:telegram_client/core/media_player.dart';
import 'package:telegram_client/core/models.dart';
import 'package:telegram_client/core/parallel_download.dart';
import 'package:telegram_client/core/rust_core.dart';
import 'package:telegram_client/core/td_account.dart';

class _FakeEngine implements MediaPlaybackEngine {
  final List<String> loaded = [];
  int plays = 0;
  int pauses = 0;
  int stops = 0;
  Duration seeked = Duration.zero;
  bool playing = false;
  MediaPlaybackSnapshot snapshotValue = const MediaPlaybackSnapshot(
    prepared: true,
    playing: true,
    duration: Duration(seconds: 30),
    position: Duration(seconds: 4),
  );

  @override
  bool get usesSystemFallback => false;

  @override
  Future<void> load(String path) async {
    loaded.add(path);
  }

  @override
  Future<void> play() async {
    plays++;
    playing = true;
  }

  @override
  Future<void> pause() async {
    pauses++;
    playing = false;
  }

  @override
  Future<void> seek(Duration position) async {
    seeked = position;
  }

  @override
  Future<void> stop() async {
    stops++;
    playing = false;
  }

  @override
  Future<MediaPlaybackSnapshot> snapshot() async => snapshotValue;

  @override
  Future<void> dispose() async {}
}

void main() {
  group('MediaPlayerController', () {
    late Directory temp;
    late File first;
    late File second;
    late _FakeEngine engine;
    late MediaPlayerController controller;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('nagigram_player_test_');
      first = File('${temp.path}/first.wav')..writeAsBytesSync([1, 2, 3]);
      second = File('${temp.path}/second.wav')..writeAsBytesSync([4, 5, 6]);
      engine = _FakeEngine();
      controller = MediaPlayerController(engine: engine, autoTick: false);
    });

    tearDown(() async {
      await controller.stop();
      controller.dispose();
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test('打开队列后连续播放并预取后续两首', () async {
      var prefetched = 0;
      await controller.openQueue([
        PlaybackTrack(id: 'a', title: '第一首', localPath: first.path),
        PlaybackTrack(
          id: 'b',
          title: '第二首',
          localPath: second.path,
          onPrefetch: () => prefetched++,
        ),
      ]);
      expect(controller.current?.id, 'a');
      expect(controller.playing, isTrue);
      expect(engine.loaded, [first.path]);
      expect(prefetched, 1);

      await controller.next();
      expect(controller.current?.id, 'b');
      expect(engine.loaded, [first.path, second.path]);

      await controller.previous();
      expect(controller.current?.id, 'a');
    });

    test('暂停 · 恢复 · 拖动进度与移出队列', () async {
      await controller.openQueue([
        PlaybackTrack(id: 'a', title: '第一首', localPath: first.path),
        PlaybackTrack(id: 'b', title: '第二首', localPath: second.path),
      ]);
      await controller.toggle();
      expect(controller.playing, isFalse);
      expect(engine.pauses, 1);

      await controller.toggle();
      expect(controller.playing, isTrue);

      await controller.seek(const Duration(seconds: 12));
      expect(engine.seeked, const Duration(seconds: 12));
      expect(controller.position, const Duration(seconds: 12));

      await controller.removeAt(0);
      expect(controller.current?.id, 'b');
      await controller.removeAt(0);
      expect(controller.hasTrack, isFalse);
      expect(controller.queue, isEmpty);
    });

    test('轮询到播放结束自动切到下一首', () async {
      final live = MediaPlayerController(engine: engine, autoTick: true);
      await live.openQueue([
        PlaybackTrack(id: 'a', title: '第一首', localPath: first.path),
        PlaybackTrack(id: 'b', title: '第二首', localPath: second.path),
      ]);
      engine.snapshotValue = const MediaPlaybackSnapshot(
        prepared: true,
        playing: false,
        completed: true,
        duration: Duration(seconds: 30),
        position: Duration(seconds: 30),
      );
      await Future<void>.delayed(const Duration(milliseconds: 650));
      expect(live.current?.id, 'b');
      await live.stop();
      live.dispose();
    });

    test('音频未下载且无解析器时给出中文错误', () async {
      await controller.openQueue([
        PlaybackTrack(id: 'a', title: '未缓存', localPath: '${temp.path}/none.wav'),
      ]);
      expect(controller.playing, isFalse);
      expect(controller.error, '音频尚未下载');
    });
  });

  group('通话记录', () {
    test('解析 messageCall 字段并生成状态与摘要', () {
      final raw = <String, dynamic>{
        'id': 900,
        'chat_id': 5,
        'date': 1700000100,
        'is_outgoing': false,
        'content': {
          '@type': 'messageCall',
          'call': {
            'unique_id': '123456',
            'duration': 0,
            'is_video': true,
            'discard_reason': {'@type': 'callDiscardReasonMissed'},
          },
        },
      };
      final m = TgMessage.fromRaw(raw);
      expect(m.isCall, isTrue);
      expect(m.callUniqueId, 123456);
      expect(m.callIsVideo, isTrue);
      expect(m.callMissed, isTrue);
      expect(m.callKindLabel, '视频通话');
      expect(m.callStatusLabel, '未接来电');
      expect(m.callSummary, '未接来电 · 视频通话');

      final answer = TgMessage.fromRaw({
        'id': 901,
        'chat_id': 6,
        'date': 1700000200,
        'is_outgoing': true,
        'content': {
          '@type': 'messageCall',
          'call': {
            'unique_id': 88,
            'duration': 42,
            'is_video': false,
            'discard_reason': {'@type': 'callDiscardReasonHungUp'},
          },
        },
      });
      expect(answer.callStatusLabel, '已拨出');
      expect(answer.callSummary, '已拨出 · 语音通话');
    });

    test('演示账号最近通话支持全部 · 未接筛选 · 分页', () async {
      final account = TdAccount(RustCore.inert());
      account.initDemo();
      final all = await account.searchCallMessages();
      expect(all.messages, isNotEmpty);
      expect(all.messages.every((m) => m.isCall), isTrue);
      final sorted = List<TgMessage>.of(all.messages);
      sorted.sort((a, b) => b.date.compareTo(a.date));
      expect(
        all.messages.map((m) => m.id).toList(),
        sorted.map((m) => m.id).toList(),
      );

      final missed = await account.searchCallMessages(onlyMissed: true);
      expect(missed.messages.every((m) => m.callMissed), isTrue);

      final page = await account.searchCallMessages(limit: 1);
      expect(page.messages.length, 1);
      expect(page.hasMore, isTrue);
      expect(page.nextOffset, '1');
      final second = await account.searchCallMessages(
        offset: page.nextOffset,
        limit: 1,
      );
      expect(second.messages.length, 1);
      expect(second.messages.first.id, isNot(page.messages.first.id));
    });
  });

  group('downloadHttpParallel', () {
    late HttpServer server;
    late Uint8List payload;
    var rangeRequests = 0;
    var headRequests = 0;

    setUp(() async {
      payload = Uint8List.fromList(
        List<int>.generate(1300 * 1024, (i) => (i * 31 + 7) & 0xFF),
      );
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        final res = req.response;
        if (req.method == 'HEAD') {
          headRequests++;
          res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
          res.headers.contentLength = payload.length;
          await res.close();
          return;
        }
        final range = req.headers.value(HttpHeaders.rangeHeader);
        if (range != null && range.startsWith('bytes=')) {
          rangeRequests++;
          final parts = range.substring(6).split('-');
          final start = int.parse(parts[0]);
          final end = int.parse(parts[1]);
          res.statusCode = HttpStatus.partialContent;
          res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
          res.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-$end/${payload.length}',
          );
          res.headers.contentLength = end - start + 1;
          res.add(payload.sublist(start, end + 1));
          await res.close();
          return;
        }
        res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        res.headers.contentLength = payload.length;
        res.add(payload);
        await res.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test('支持 Range 时并行分片下载并合并为完整文件', () async {
      final dir = await Directory.systemTemp.createTemp('nagigram_parallel_');
      final target = File('${dir.path}/package.zip');
      var lastReceived = 0;
      var lastTotal = 0;
      try {
        await downloadHttpParallel(
          Uri.parse('http://${server.address.address}:${server.port}/p.zip'),
          target,
          connections: 4,
          expectedSize: payload.length,
          onProgress: (received, total) {
            lastReceived = received;
            lastTotal = total;
          },
        );
        expect(await target.readAsBytes(), payload);
        expect(rangeRequests, greaterThanOrEqualTo(2));
        expect(headRequests, 1);
        expect(lastReceived, payload.length);
        expect(lastTotal, payload.length);
        for (var i = 0; i < 4; i++) {
          expect(File('${target.path}.part$i').existsSync(), isFalse);
        }
      } finally {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      }
    });
  });
}
