import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/message_search.dart';
import 'package:telegram_client/core/models.dart';
import 'package:telegram_client/ui/chat_search_page.dart';
import 'package:telegram_client/ui/chat_view.dart';

void main() {
  group('会话内搜索', () {
    test('匹配正文、说明与译文并忽略大小写', () {
      final message = TgMessage(
        id: 1,
        chatId: 7,
        isOutgoing: false,
        date: 200,
        text: 'Hello Flutter',
        caption: '图片说明',
      );
      expect(messageMatchesQuery(message, 'flutter'), isTrue);
      expect(messageMatchesQuery(message, '图片'), isTrue);
      expect(messageMatchesQuery(message, '   '), isFalse);
      expect(messageMatchesQuery(message, 'telegram'), isFalse);
      message.translation = '译文里的关键词';
      expect(messageMatchesQuery(message, '关键词'), isTrue);
    });

    test('本地搜索按时间倒序并支持偏移翻页', () {
      final messages = <TgMessage>[
        TgMessage(
          id: 1,
          chatId: 7,
          isOutgoing: false,
          date: 100,
          text: 'alpha one',
        ),
        TgMessage(
          id: 2,
          chatId: 7,
          isOutgoing: false,
          date: 300,
          text: 'alpha three',
        ),
        TgMessage(
          id: 3,
          chatId: 7,
          isOutgoing: false,
          date: 200,
          text: 'alpha two',
        ),
        TgMessage(id: 4, chatId: 7, isOutgoing: false, date: 400, text: 'beta'),
      ];
      final first = searchMessagesInList(messages, 'ALPHA', limit: 2);
      expect(first.messages.map((m) => m.id), [2, 3]);
      expect(first.hasMore, isTrue);
      expect(first.nextOffset, '2');
      final second = searchMessagesInList(
        messages,
        'alpha',
        offset: first.nextOffset,
        limit: 2,
      );
      expect(second.messages.map((m) => m.id), [1]);
      expect(second.hasMore, isFalse);
    });

    test('摘要优先取译文与正文，超长截断', () {
      final message = TgMessage(
        id: 1,
        chatId: 7,
        isOutgoing: false,
        date: 100,
        text: '短文本',
      );
      expect(messageSearchSnippet(message), '短文本');
      expect(messageSearchSnippet(message, maxLength: 2), '短文…');
      message.translation = '译文内容';
      expect(messageSearchSnippet(message), '译文内容');
    });

    test('搜索结果时间按今天、今年与跨年格式化', () {
      final now = DateTime(2026, 12, 28, 16, 30);
      final today = DateTime(2026, 12, 28, 9, 5);
      final sameYear = DateTime(2026, 11, 2, 8, 7);
      final lastYear = DateTime(2025, 1, 2, 3, 4);
      expect(
        formatChatSearchTime(today.millisecondsSinceEpoch ~/ 1000, now: now),
        '09:05',
      );
      expect(
        formatChatSearchTime(sameYear.millisecondsSinceEpoch ~/ 1000, now: now),
        '11-02 08:07',
      );
      expect(
        formatChatSearchTime(lastYear.millisecondsSinceEpoch ~/ 1000, now: now),
        '2025-01-02 03:04',
      );
      expect(formatChatSearchTime(0, now: now), '');
    });
  });

  group('消息多选复制', () {
    test('按会话顺序拼接并跳过空文本', () {
      final messages = <TgMessage>[
        TgMessage(id: 1, chatId: 7, isOutgoing: false, date: 100, text: '第一条'),
        TgMessage(id: 2, chatId: 7, isOutgoing: false, date: 200, text: ''),
        TgMessage(id: 3, chatId: 7, isOutgoing: false, date: 300, text: '第三条'),
      ];
      expect(selectedMessagesCopyText(messages, {3, 2, 1}), '第一条\n\n第三条');
      expect(selectedMessagesCopyText(messages, {2}), '');
    });
  });
}
