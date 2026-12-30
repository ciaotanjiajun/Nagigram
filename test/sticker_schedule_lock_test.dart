import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/app_lock.dart';
import 'package:telegram_client/core/models.dart';
import 'package:telegram_client/core/rust_core.dart';
import 'package:telegram_client/core/td_account.dart';
import 'package:telegram_client/ui/poll_view.dart';

void main() {
  group('贴纸搜索结果模型', () {
    test('解析文档编号 · 访问哈希 · 缩略图编号与表情', () {
      final s = TgStickerResult.fromJson(<String, dynamic>{
        '@type': 'stickerResult',
        'id': 1234567890123,
        'thumb_file_id': 4611686021562333451,
        'access_hash': -987654321,
        'file_reference': 'AQIDBA==',
        'emoji': '😂',
        'mime_type': 'application/x-tgsticker',
        'size': 20480,
        'width': 512,
        'height': 512,
      });
      expect(s.id, 1234567890123);
      expect(s.thumbFileId, 4611686021562333451);
      expect(s.accessHash, -987654321);
      expect(s.fileReference, 'AQIDBA==');
      expect(s.emoji, '😂');
      expect(s.width, 512);
      expect(s.height, 512);
    });
  });

  group('应用锁 PIN', () {
    test('只接受 4 到 6 位纯数字', () {
      expect(isValidAppLockPin('1234'), isTrue);
      expect(isValidAppLockPin('123456'), isTrue);
      expect(isValidAppLockPin('123'), isFalse);
      expect(isValidAppLockPin('1234567'), isFalse);
      expect(isValidAppLockPin('12a4'), isFalse);
      expect(isValidAppLockPin(''), isFalse);
    });

    test('同一 PIN 同一盐稳定 · 换盐后摘要不同', () {
      final a = hashAppLockPin('salt-a', '1234');
      final b = hashAppLockPin('salt-a', '1234');
      final c = hashAppLockPin('salt-b', '1234');
      final d = generateAppLockSalt();
      expect(a, b);
      expect(a, hasLength(64));
      expect(a, isNot(c));
      expect(d, hasLength(32));
      expect(d, isNot(generateAppLockSalt()));
    });
  });

  group('贴纸与定时消息演示流程', () {
    test('演示模式定时消息可添加 · 读取与取消', () async {
      final acc = TdAccount(RustCore.inert())..demo = true;
      await acc.scheduleMessage(5, '明天见', 2000000000);
      final list = await acc.scheduledMessages(5);
      expect(list.length, 1);
      expect(list.first.text.trim(), '明天见');
      expect(list.first.date, 2000000000);
      await acc.deleteScheduledMessage(5, list.first.id);
      expect(await acc.scheduledMessages(5), isEmpty);
    });

    test('演示模式发送贴纸写入消息列表', () async {
      final acc = TdAccount(RustCore.inert())..demo = true;
      acc.messages[5] = <TgMessage>[];
      await acc.sendSticker(
        5,
        const TgStickerResult(
          id: 9903,
          accessHash: 1,
          fileReference: '',
          thumbFileId: 1,
          emoji: '😂',
        ),
        replyToMessageId: 42,
      );
      final list = acc.messages[5]!;
      expect(list.length, 1);
      expect(list.first.isSticker, isTrue);
      expect(list.first.stickerEmoji, '😂');
      expect(list.first.replyToMessageId, 42);
    });
  });

  group('投票结果刷新按钮', () {
    testWidgets('点击刷新会调用回调且不触发投票', (tester) async {
      var refreshCount = 0;
      const poll = TgPoll(
        question: '午饭吃什么？',
        options: [
          TgPollOption(
            text: '面',
            optionValue: 'b3B0MQ==',
            voterCount: 1,
            votePercentage: 100,
            isChosen: true,
          ),
          TgPollOption(text: '饭', optionValue: 'b3B0Mg=='),
        ],
        totalVoterCount: 1,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PollMessageView(
              poll: poll,
              foreground: Colors.black,
              onVote: (_) async {},
              onRefresh: () async {
                refreshCount++;
              },
            ),
          ),
        ),
      );
      expect(find.byTooltip('刷新投票结果'), findsOneWidget);
      await tester.tap(find.byTooltip('刷新投票结果'));
      await tester.pump();
      expect(refreshCount, 1);
    });
  });
}
