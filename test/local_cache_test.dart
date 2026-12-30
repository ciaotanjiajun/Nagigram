import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/local_cache.dart';
import 'package:telegram_client/core/models.dart';

Map<String, dynamic> _rawMessage() => <String, dynamic>{
  'id': 101,
  'chat_id': 7,
  'is_outgoing': false,
  'date': 1767000000,
  'content': {
    '@type': 'messageText',
    'text': {'@type': 'formattedText', 'text': '本地缓存测试', 'entities': []},
  },
};

void main() {
  test('会话缓存往返保留列表摘要与账号信息', () {
    final snapshot = CachedChats(
      meId: 42,
      meName: 'Rinagi',
      mePhone: '+8613800138000',
      mePhotoFileId: 9,
      mePhotoPath: '/data/me.jpg',
      userNames: {42: 'Rinagi', 43: '好友'},
      chats: [
        TgChat(
          id: 7,
          title: '好友',
          type: 'private',
          lastText: '晚上见',
          lastDate: 1767000000,
          unreadCount: 3,
          pinned: true,
          isMuted: true,
          isMarkedAsUnread: true,
          order: 123456,
          lastMessageId: 101,
          photoFileId: 8,
          photoPath: '/data/avatar.jpg',
          notificationSettings: {'mute_for': 60},
        ),
        TgChat(id: -1009, title: '群组', type: 'group', isArchived: true),
      ],
    );
    final decoded = decodeChatCache(encodeChatCache(snapshot));
    expect(decoded, isNotNull);
    expect(decoded!.meId, 42);
    expect(decoded.meName, 'Rinagi');
    expect(decoded.userNames[43], '好友');
    expect(decoded.chats.length, 2);
    final chat = decoded.chats.first;
    expect(chat.id, 7);
    expect(chat.title, '好友');
    expect(chat.lastText, '晚上见');
    expect(chat.lastDate, 1767000000);
    expect(chat.unreadCount, 3);
    expect(chat.pinned, isTrue);
    expect(chat.isMuted, isTrue);
    expect(chat.isMarkedAsUnread, isTrue);
    expect(chat.order, 123456);
    expect(chat.photoPath, '/data/avatar.jpg');
    expect(chat.notificationSettings['mute_for'], 60);
    expect(decoded.chats[1].isArchived, isTrue);
  });

  test('消息缓存保留原始内容、本地路径与翻译', () {
    final original = TgMessage.fromRaw(_rawMessage());
    expect(original.text, '本地缓存测试');
    original.photoPath = '/data/photo.jpg';
    original.translation = 'Local cache test';
    original.editDate = 1767000100;
    original.isPinned = true;

    final decoded = decodeMessageCache(encodeMessageCache([original]));
    expect(decoded.length, 1);
    final m = decoded.first;
    expect(m.id, 101);
    expect(m.chatId, 7);
    expect(m.text, '本地缓存测试');
    expect(m.photoPath, '/data/photo.jpg');
    expect(m.translation, 'Local cache test');
    expect(m.editDate, 1767000100);
    expect(m.isPinned, isTrue);
    expect(m.rawSource, isNotNull);
  });

  test('本地缓存文件写入读取与登出清理', () async {
    final dir = Directory.systemTemp.createTempSync('nagigram_cache_test_');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final store = LocalCacheStore(dir.path);
    expect(store.hasAuthKey, isFalse);
    File('${dir.path}${Platform.pathSeparator}mtproto_auth.bin')
        .writeAsBytesSync([1, 2, 3]);
    expect(store.hasAuthKey, isTrue);

    final encodedChats = encodeChatCache(
      CachedChats(
        meId: 1,
        meName: 'A',
        mePhone: '',
        mePhotoFileId: 0,
        mePhotoPath: '',
        userNames: const {},
        chats: [TgChat(id: 2, title: 'B', type: 'private')],
      ),
    );
    store.writeChats(encodedChats);
    store.writeMessages(
      2,
      encodeMessageCache([TgMessage.fromRaw(_rawMessage())]),
    );
    await store.flush();
    expect(store.hasMessageFile(2), isTrue);
    expect(store.readChatsSync(), encodedChats);
    expect(store.readMessagesSync(2).single.text, '本地缓存测试');
    final allCached = store.readAllCachedMessagesSync();
    expect(allCached.length, 1);
    expect(allCached.single.chatId, 7);
    expect(allCached.single.text, '本地缓存测试');

    await store.clear();
    expect(store.readChatsSync(), isNull);
    expect(store.hasMessageFile(2), isFalse);
    expect(store.readMessagesSync(2), isEmpty);
    expect(store.readAllCachedMessagesSync(), isEmpty);
    // 清理界面缓存不能删除 Rust 核心保存的登录密钥。
    expect(store.hasAuthKey, isTrue);
  });
}
