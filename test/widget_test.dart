import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/models.dart';
import 'package:telegram_client/core/qr_code.dart';

void main() {
  group('messageTextFromContent', () {
    test('messageText', () {
      final text = messageTextFromContent({
        '@type': 'messageText',
        'text': {'@type': 'formattedText', 'text': 'hello', 'entities': []},
      });
      expect(text, 'hello');
    });

    test('messagePhoto with caption', () {
      final text = messageTextFromContent({
        '@type': 'messagePhoto',
        'caption': {'@type': 'formattedText', 'text': '晚霞', 'entities': []},
      });
      expect(text, '[图片] 晚霞');
    });

    test('messageSticker / unknown', () {
      expect(messageTextFromContent({'@type': 'messageSticker'}), '[贴纸]');
      expect(messageTextFromContent({'@type': 'messageCustomThing'}), '[系统消息]');
    });

    test('service messages use Chinese text', () {
      expect(
        messageTextFromContent({
          '@type': 'messageChatChangeTitle',
          'title': '摸鱼群',
        }),
        '群组名称改为「摸鱼群」',
      );
      expect(
        messageTextFromContent({'@type': 'messageChatJoinByLink'}),
        '通过链接加入群组',
      );
      expect(
        messageTextFromContent({
          '@type': 'messageChatAddMembers',
          'member_user_ids': [1, 2],
        }),
        '有成员加入群组',
      );
    });
  });

  group('TgChat.fromRaw', () {
    test('parses supergroup channel + main position', () {
      final chat = TgChat.fromRaw({
        'id': 42,
        'title': 'News',
        'type': {'@type': 'chatTypeSupergroup', 'supergroup_id': 7, 'is_channel': true},
        'unread_count': 3,
        'last_message': {
          'id': 99,
          'date': 1700000000,
          'content': {
            '@type': 'messageText',
            'text': {'@type': 'formattedText', 'text': 'hi', 'entities': []},
          },
        },
        'positions': [
          {
            '@type': 'chatPosition',
            'list': {'@type': 'chatListMain'},
            'order': 123,
            'is_pinned': true,
          }
        ],
      });
      expect(chat.id, 42);
      expect(chat.isChannel, isTrue);
      expect(chat.unreadCount, 3);
      expect(chat.lastText, 'hi');
      expect(chat.pinned, isTrue);
      expect(chat.inMainList, isTrue);
      expect(chat.order, 123);
    });

    test('parses chat photo small file id', () {
      final chat = TgChat.fromRaw({
        'id': 43,
        'title': 'Alice',
        'type': {'@type': 'chatTypePrivate', 'user_id': 8},
        'photo': {
          '@type': 'chatPhotoInfo',
          'small': {'id': 501, 'size': 1000},
          'big': {'id': 502, 'size': 4000},
        },
      });
      expect(chat.photoFileId, 501);
      expect(chat.photoPath, isEmpty);
    });
  });

  group('TgMessage.fromRaw photo', () {
    Map<String, dynamic> photoMsg({bool downloaded = true}) => {
          'id': 9,
          'chat_id': 3,
          'is_outgoing': false,
          'date': 1700000100,
          'content': {
            '@type': 'messagePhoto',
            'caption': {'@type': 'formattedText', 'text': '晚霞', 'entities': []},
            'photo': {
              '@type': 'photo',
              'sizes': [
                {
                  'width': 90,
                  'height': 50,
                  'photo': {'id': 11, 'local': {'is_downloading_completed': false, 'path': ''}},
                },
                {
                  'width': 960,
                  'height': 540,
                  'photo': {
                    'id': 12,
                    'local': {
                      'is_downloading_completed': downloaded,
                      'path': downloaded ? r'C:\data\photo_12.jpg' : '',
                    },
                  },
                },
              ],
            },
          },
        };

    test('picks largest size and reads local path', () {
      final m = TgMessage.fromRaw(photoMsg());
      expect(m.isPhoto, isTrue);
      expect(m.photoFileId, 12);
      expect(m.photoPath, r'C:\data\photo_12.jpg');
      expect(m.caption, '晚霞');
      expect(m.text, '[图片] 晚霞');
      expect(m.translatableText, '晚霞');
    });

    test('not downloaded yet keeps file id, empty path', () {
      final m = TgMessage.fromRaw(photoMsg(downloaded: false));
      expect(m.isPhoto, isTrue);
      expect(m.photoFileId, 12);
      expect(m.photoPath, '');
    });

    test('photo without sizes degrades to text', () {
      final m = TgMessage.fromRaw({
        'id': 10,
        'chat_id': 3,
        'date': 1,
        'content': {'@type': 'messagePhoto', 'photo': {'@type': 'photo', 'sizes': []}},
      });
      expect(m.isPhoto, isFalse);
      expect(m.text, '[图片]');
    });

    test('text message translatableText is text', () {
      final m = TgMessage.fromRaw({
        'id': 11,
        'chat_id': 1,
        'date': 1,
        'content': {
          '@type': 'messageText',
          'text': {'@type': 'formattedText', 'text': 'hello', 'entities': []},
        },
      });
      expect(m.isPhoto, isFalse);
      expect(m.caption, 'hello');
      expect(m.translatableText, 'hello');
    });
  });

  group('TgMessage.fromRaw document', () {
    test('parses file name, size, id, local path and caption', () {
      final m = TgMessage.fromRaw({
        'id': 21,
        'chat_id': 1,
        'date': 1700000200,
        'content': {
          '@type': 'messageDocument',
          'caption': {'@type': 'formattedText', 'text': '架构笔记', 'entities': []},
          'document': {
            '@type': 'document',
            'file_name': 'notes.pdf',
            'document': {
              '@type': 'file',
              'id': 77,
              'size': 2048,
              'local': {'is_downloading_completed': true, 'path': r'C:\data\notes.pdf'},
            },
          },
        },
      });
      expect(m.isDocument, isTrue);
      expect(m.isPhoto, isFalse);
      expect(m.docFileId, 77);
      expect(m.docName, 'notes.pdf');
      expect(m.docSize, 2048);
      expect(m.docPath, r'C:\data\notes.pdf');
      expect(m.caption, '架构笔记');
      expect(m.text, '[文件] 架构笔记');
      expect(m.translatableText, '架构笔记');
    });

    test('document without caption uses file name as text, expected_size fallback', () {
      final m = TgMessage.fromRaw({
        'id': 22,
        'chat_id': 1,
        'date': 1700000201,
        'content': {
          '@type': 'messageDocument',
          'document': {
            '@type': 'document',
            'file_name': 'a.bin',
            'document': {
              '@type': 'file',
              'id': 5,
              'expected_size': 99,
              'local': {'is_downloading_completed': false, 'path': ''},
            },
          },
        },
      });
      expect(m.isDocument, isTrue);
      expect(m.docSize, 99);
      expect(m.docPath, '');
      expect(m.caption, '');
      expect(m.text, '[文件] a.bin');
      expect(m.translatableText, '');
    });

    test('document without file info degrades to text placeholder', () {
      final m = TgMessage.fromRaw({
        'id': 23,
        'chat_id': 1,
        'date': 1,
        'content': {
          '@type': 'messageDocument',
          'document': {'@type': 'document', 'file_name': 'broken.zip'},
        },
      });
      expect(m.isDocument, isFalse);
      expect(m.text, '[文件] broken.zip');
    });
  });

  group('TgMessage.fromRaw voice / video / sticker', () {
    test('voice note parses duration, size, id, local path', () {
      final m = TgMessage.fromRaw({
        'id': 31,
        'chat_id': 1,
        'date': 1700000300,
        'content': {
          '@type': 'messageVoiceNote',
          'voice_note': {
            '@type': 'voiceNote',
            'duration': 7,
            'voice': {
              '@type': 'voice',
              'id': 88,
              'size': 4096,
              'local': {'is_downloading_completed': true, 'path': r'C:\data\voice.ogg'},
            },
          },
        },
      });
      expect(m.isVoice, isTrue);
      expect(m.voiceFileId, 88);
      expect(m.voiceDuration, 7);
      expect(m.voiceSize, 4096);
      expect(m.voicePath, r'C:\data\voice.ogg');
      expect(m.text, '[语音]');
      expect(m.translatableText, '');
      expect(m.isPhoto, isFalse);
    });

    test('video parses name, duration, size and caption', () {
      final m = TgMessage.fromRaw({
        'id': 32,
        'chat_id': 3,
        'date': 1700000301,
        'content': {
          '@type': 'messageVideo',
          'caption': {'@type': 'formattedText', 'text': '功能速览', 'entities': []},
          'video': {
            '@type': 'video',
            'file_name': 'clip.mp4',
            'duration': 42,
            'video': {
              '@type': 'file',
              'id': 66,
              'expected_size': 123456,
              'local': {'is_downloading_completed': false, 'path': ''},
            },
            'thumbnail': {
              'file': {
                'id': 67,
                'local': {'is_downloading_completed': true, 'path': r'C:\data\clip_thumb.jpg'},
              },
            },
          },
        },
      });
      expect(m.isVideo, isTrue);
      expect(m.videoFileId, 66);
      expect(m.videoThumbFileId, 67);
      expect(m.videoThumbPath, r'C:\data\clip_thumb.jpg');
      expect(m.videoName, 'clip.mp4');
      expect(m.videoDuration, 42);
      expect(m.videoSize, 123456);
      expect(m.videoPath, '');
      expect(m.text, '[视频] 功能速览');
      expect(m.translatableText, '功能速览');
    });

    test('sticker prefers thumbnail, falls back to sticker file, no translation', () {
      final withThumb = TgMessage.fromRaw({
        'id': 33,
        'chat_id': 2,
        'date': 1700000302,
        'content': {
          '@type': 'messageSticker',
          'sticker': {
            '@type': 'sticker',
            'emoji': '🐱',
            'thumbnail': {
              'file': {'id': 55, 'local': {'is_downloading_completed': true, 'path': r'C:\data\s.webp'}},
            },
            'sticker': {'id': 56},
          },
        },
      });
      expect(withThumb.isSticker, isTrue);
      expect(withThumb.stickerFileId, 55);
      expect(withThumb.stickerEmoji, '🐱');
      expect(withThumb.stickerPath, r'C:\data\s.webp');
      expect(withThumb.text, '[贴纸]');
      expect(withThumb.translatableText, '[贴纸]');

      final noThumb = TgMessage.fromRaw({
        'id': 34,
        'chat_id': 2,
        'date': 1700000303,
        'content': {
          '@type': 'messageSticker',
          'sticker': {
            '@type': 'sticker',
            'sticker': {'id': 57, 'local': {'is_downloading_completed': false, 'path': ''}},
          },
        },
      });
      expect(noThumb.isSticker, isTrue);
      expect(noThumb.stickerFileId, 57);
      expect(noThumb.stickerPath, '');
    });

    test('formatDuration', () {
      expect(formatDuration(0), '0:00');
      expect(formatDuration(7), '0:07');
      expect(formatDuration(125), '2:05');
    });
  });

  test('formatChatListTime empty for 0', () {
    expect(formatChatListTime(0), '');
  });

  group('QrCode', () {
    test('version 1 for short text with finder / timing / dark module', () {
      final qr = QrCode.encodeText('HELLO');
      expect(qr.version, 1);
      expect(qr.size, 21);
      // 三个 7×7 定位图形：外圈深色、第二圈浅色、中心 3×3 深色
      for (final origin in [
        [0, 0],
        [qr.size - 7, 0],
        [0, qr.size - 7],
      ]) {
        final ox = origin[0];
        final oy = origin[1];
        for (int dy = 0; dy < 7; dy++) {
          for (int dx = 0; dx < 7; dx++) {
            final d = dx == 0 || dx == 6 || dy == 0 || dy == 6 || (dx >= 2 && dx <= 4 && dy >= 2 && dy <= 4);
            expect(qr.isDark(ox + dx, oy + dy), d, reason: 'finder ($ox,$oy) + ($dx,$dy)');
          }
        }
      }
      // 分隔符一圈全是浅色
      for (int i = 0; i < 8; i++) {
        expect(qr.isDark(7, i), isFalse);
        expect(qr.isDark(i, 7), isFalse);
        expect(qr.isDark(qr.size - 8, i), isFalse);
        expect(qr.isDark(i, qr.size - 8), isFalse);
      }
      // 时序图形：第 6 行 / 第 6 列交替
      for (int i = 8; i < qr.size - 8; i++) {
        expect(qr.isDark(i, 6), i.isEven, reason: 'timing row $i');
        expect(qr.isDark(6, i), i.isEven, reason: 'timing col $i');
      }
      // 固定深色模块
      expect(qr.isDark(8, qr.size - 8), isTrue);
    });

    test('picks the smallest version that fits byte capacity', () {
      expect(QrCode.encodeText('x' * 14).version, 1); // v1-M 字节容量 14
      expect(QrCode.encodeText('x' * 15).version, 2);
      final link = 'tg://login?token=${'A' * 48}'; // 67 字节 → v5-M（容量 84）
      final qr = QrCode.encodeText(link);
      expect(qr.version, 5);
      expect(qr.size, 37);
      expect(QrCode.encodeText('x' * 362).version, 14); // v14-M 字节容量 362
      expect(QrCode.encodeText('x' * 412).version, 15); // v15-M 字节容量 412
      expect(() => QrCode.encodeText('x' * 413), throwsArgumentError);
    });

    test('mask is one of 0..7 and format info copies agree', () {
      final qr = QrCode.encodeText('tg://login?token=TmFnaWdyYW1fRGVtb19RckxvZ2luX1Rva2VuXzIwMjYxMjI0');
      expect(qr.mask, inInclusiveRange(0, 7));
      // 第一份格式信息（围绕左上定位图形）与第二份（右上 + 左下）逐位一致
      final a = <bool>[];
      for (int i = 0; i <= 5; i++) {
        a.add(qr.isDark(8, i));
      }
      a.add(qr.isDark(8, 7));
      a.add(qr.isDark(8, 8));
      a.add(qr.isDark(7, 8));
      for (int i = 9; i < 15; i++) {
        a.add(qr.isDark(14 - i, 8));
      }
      final b = <bool>[];
      for (int i = 0; i < 8; i++) {
        b.add(qr.isDark(qr.size - 1 - i, 8));
      }
      for (int i = 8; i < 15; i++) {
        b.add(qr.isDark(8, qr.size - 15 + i));
      }
      expect(b, a);
    });
  });
}