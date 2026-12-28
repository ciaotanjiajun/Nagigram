import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/models.dart';

void main() {
  group('TgChat 会话管理字段', () {
    test('解析归档位置、静音与手动未读', () {
      final chat = TgChat.fromRaw({
        'id': 77,
        'title': 'Archived',
        'type': {'@type': 'chatTypePrivate', 'user_id': 9},
        'is_marked_as_unread': true,
        'notification_settings': {
          '@type': 'chatNotificationSettings',
          'use_default_mute_for': false,
          'mute_for': 315360000,
          'sound_id': 1,
        },
        'positions': [
          {
            '@type': 'chatPosition',
            'list': {'@type': 'chatListArchive'},
            'order': 88,
            'is_pinned': false,
          },
        ],
        'chat_lists': [
          {'@type': 'chatListArchive'},
        ],
      });
      expect(chat.isArchived, isTrue);
      expect(chat.inMainList, isFalse);
      expect(chat.isMuted, isTrue);
      expect(chat.isMarkedAsUnread, isTrue);
      expect(chat.hasUnread, isTrue);
      expect(chat.notificationSettings['mute_for'], 315360000);
    });

    test('主列表普通会话不误判归档或静音', () {
      final chat = TgChat.fromRaw({
        'id': 78,
        'title': 'Main',
        'type': {'@type': 'chatTypePrivate', 'user_id': 10},
        'notification_settings': {
          '@type': 'chatNotificationSettings',
          'use_default_mute_for': true,
          'mute_for': 0,
        },
        'positions': [
          {
            '@type': 'chatPosition',
            'list': {'@type': 'chatListMain'},
            'order': 120,
            'is_pinned': true,
          },
        ],
        'chat_lists': [
          {'@type': 'chatListMain'},
        ],
      });
      expect(chat.isArchived, isFalse);
      expect(chat.inMainList, isTrue);
      expect(chat.isMuted, isFalse);
      expect(chat.hasUnread, isFalse);
      expect(chat.pinned, isTrue);
    });
  });

  group('会话列表筛选与归档分离', () {
    final mainPinned = TgChat(
      id: 1,
      title: 'Alice',
      type: 'private',
      pinned: true,
      order: 100,
      unreadCount: 2,
    );
    final mainUnread = TgChat(
      id: 2,
      title: 'Rust 中文社区',
      type: 'group',
      order: 80,
      isMarkedAsUnread: true,
    );
    final archive = TgChat(
      id: 3,
      title: '旧频道',
      type: 'channel',
      order: 90,
      isArchived: true,
      inMainList: false,
    );

    test('主列表排除已归档会话并保留置顶优先', () {
      final list = sortChatList([mainUnread, archive, mainPinned]);
      expect(list.map((c) => c.id), [1, 2]);
      expect(list.first.pinned, isTrue);
    });

    test('已归档列表只返回归档会话', () {
      final list = sortChatList([
        mainUnread,
        archive,
        mainPinned,
      ], archived: true);
      expect(list.map((c) => c.id), [3]);
    });

    test('未读筛选包含手动标记未读且支持类型与关键词', () {
      expect(chatMatchesFilter(mainUnread, 'unread'), isTrue);
      expect(chatMatchesFilter(mainPinned, 'unread'), isTrue);
      expect(chatMatchesFilter(mainPinned, 'private'), isTrue);
      expect(chatMatchesFilter(mainPinned, 'group'), isFalse);
      expect(
        sortChatList(
          [mainPinned, mainUnread],
          query: 'rust',
          filter: 'unread',
        ).single.id,
        2,
      );
    });
  });
}
