import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/message_album.dart';
import 'package:telegram_client/core/models.dart';

TgMessage _mediaMessage({
  required int id,
  required int albumId,
  bool isVideo = true,
  bool isPhoto = false,
  int date = 100,
}) {
  return TgMessage(
    id: id,
    chatId: 7,
    isOutgoing: false,
    date: date,
    text: isVideo ? '[视频]' : '[图片]',
    isVideo: isVideo,
    isPhoto: isPhoto,
    mediaAlbumId: albumId,
  );
}

void main() {
  group('相册消息解析与分组', () {
    test('解析 media_album_id 数字与字符串', () {
      final numeric = TgMessage.fromRaw({
        'id': 1,
        'chat_id': 7,
        'is_outgoing': false,
        'date': 100,
        'media_album_id': 8801,
        'content': {
          '@type': 'messageText',
          'text': {'text': 'hi'},
        },
      });
      final text = TgMessage.fromRaw({
        'id': 2,
        'chat_id': 7,
        'is_outgoing': false,
        'date': 100,
        'media_album_id': '8801',
        'content': {
          '@type': 'messageText',
          'text': {'text': 'hi'},
        },
      });
      final plain = TgMessage.fromRaw({
        'id': 3,
        'chat_id': 7,
        'is_outgoing': false,
        'date': 100,
        'content': {
          '@type': 'messageText',
          'text': {'text': 'hi'},
        },
      });
      expect(numeric.mediaAlbumId, 8801);
      expect(text.mediaAlbumId, 8801);
      expect(plain.mediaAlbumId, 0);
    });

    test('连续且共享相册 id 的多条视频合并成一个相册项', () {
      final items = groupMessagesByAlbum([
        _mediaMessage(id: 1, albumId: 8801),
        _mediaMessage(id: 2, albumId: 8801),
        _mediaMessage(id: 3, albumId: 8801, isVideo: false, isPhoto: true),
      ]);
      expect(items.length, 1);
      expect(items.single.isAlbum, isTrue);
      expect(items.single.messages.map((m) => m.id), [1, 2, 3]);
      expect(items.single.containsId(2), isTrue);
      expect(items.single.containsId(9), isFalse);
    });

    test('不同相册、普通消息与不连续的同相册消息不混在一起', () {
      final items = groupMessagesByAlbum([
        _mediaMessage(id: 1, albumId: 8801),
        _mediaMessage(id: 2, albumId: 8801),
        TgMessage(
          id: 3,
          chatId: 7,
          isOutgoing: false,
          date: 100,
          text: '普通消息',
          mediaAlbumId: 8801,
        ),
        _mediaMessage(id: 4, albumId: 8802),
        _mediaMessage(id: 5, albumId: 8802),
        _mediaMessage(id: 6, albumId: 0),
        _mediaMessage(id: 7, albumId: 0),
      ]);
      expect(items.length, 5);
      expect(items[0].messages.map((m) => m.id), [1, 2]);
      expect(items[1].messages.map((m) => m.id), [3]);
      expect(items[2].messages.map((m) => m.id), [4, 5]);
      expect(items[3].isAlbum, isFalse);
      expect(items[4].isAlbum, isFalse);
    });

    test('只有一条的相册消息保持普通单项', () {
      final items = groupMessagesByAlbum([_mediaMessage(id: 1, albumId: 8801)]);
      expect(items.length, 1);
      expect(items.single.isAlbum, isFalse);
    });
  });
}
