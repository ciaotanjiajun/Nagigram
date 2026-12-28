import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/models.dart';

void main() {
  group('TgMessage 消息操作字段', () {
    test('解析回复目标、编辑时间与置顶状态', () {
      final m = TgMessage.fromRaw({
        'id': 21,
        'chat_id': 7,
        'is_outgoing': true,
        'date': 1700000100,
        'edit_date': 1700000120,
        'is_pinned': true,
        'reply_to': {
          '@type': 'messageReplyToMessage',
          'message_id': 15,
          'chat_id': 7,
        },
        'content': {
          '@type': 'messageText',
          'text': {'@type': 'formattedText', 'text': '已编辑内容', 'entities': []},
        },
      });
      expect(m.replyToMessageId, 15);
      expect(m.editDate, 1700000120);
      expect(m.isEdited, isTrue);
      expect(m.isPinned, isTrue);
      expect(m.canEditText, isTrue);
      expect(m.actionPreview, '已编辑内容');
    });

    test('解析 reply_to 内嵌原消息内容、引用片段与来源作者', () {
      final quoted = TgMessage.fromRaw({
        'id': 25,
        'chat_id': 7,
        'is_outgoing': false,
        'date': 1700000150,
        'reply_to': {
          '@type': 'messageReplyToMessage',
          'chat_id': 7,
          'message_id': 18,
          'quote': {
            '@type': 'textQuote',
            'text': {
              '@type': 'formattedText',
              'text': '引用的原消息片段',
              'entities': [],
            },
            'position': 0,
            'is_manual': true,
          },
          'origin': {
            '@type': 'messageOriginUser',
            'sender_user_id': 88,
            'origin_send_date': 1700000000,
          },
          'content': {
            '@type': 'messageText',
            'text': {'@type': 'formattedText', 'text': '原消息正文', 'entities': []},
          },
        },
        'content': {
          '@type': 'messageText',
          'text': {'@type': 'formattedText', 'text': '回复内容', 'entities': []},
        },
      });
      expect(quoted.replyToMessageId, 18);
      expect(quoted.replyQuoteText, '引用的原消息片段');
      expect(quoted.replyPreviewText, '原消息正文');
      expect(quoted.embeddedReplyPreview, '引用的原消息片段');
      expect(quoted.replyOriginUserId, 88);
      expect(quoted.replyOriginChatId, 0);
      final olderTarget = TgMessage(
        id: 18,
        chatId: 7,
        isOutgoing: false,
        date: 1700000000,
        text: '已加载到的原消息',
      );
      expect(quoted.replyPreviewFor(olderTarget), '引用的原消息片段');
      expect(quoted.replyPreviewFor(null), '引用的原消息片段');

      final embedded = TgMessage.fromRaw({
        'id': 26,
        'chat_id': 7,
        'is_outgoing': false,
        'date': 1700000160,
        'reply_to': {
          '@type': 'messageReplyToMessage',
          'chat_id': 7,
          'message_id': 19,
          'origin': {
            '@type': 'messageOriginChannel',
            'chat_id': -1001234,
            'message_id': 19,
            'author_signature': '编辑署名',
          },
          'content': {
            '@type': 'messagePhoto',
            'caption': {'@type': 'formattedText', 'text': '晚霞', 'entities': []},
            'photo': {'@type': 'photo', 'sizes': []},
          },
        },
        'content': {
          '@type': 'messageText',
          'text': {'@type': 'formattedText', 'text': '回复图片', 'entities': []},
        },
      });
      expect(embedded.embeddedReplyPreview, '[图片] 晚霞');
      expect(embedded.replyOriginChatId, -1001234);
      expect(embedded.replyOriginSignature, '编辑署名');
      final loadedTarget = TgMessage(
        id: 19,
        chatId: 7,
        isOutgoing: false,
        date: 1700000000,
        text: '已加载消息',
      );
      expect(embedded.replyPreviewFor(loadedTarget), '[图片] 晚霞');
      expect(embedded.replyPreviewFor(null), '[图片] 晚霞');
    });

    test('普通收到的媒体消息不可编辑，预览回退到类型占位', () {
      final m = TgMessage.fromRaw({
        'id': 22,
        'chat_id': 7,
        'is_outgoing': false,
        'date': 1700000200,
        'content': {
          '@type': 'messagePhoto',
          'caption': {'@type': 'formattedText', 'text': '晚霞', 'entities': []},
          'photo': {
            '@type': 'photo',
            'sizes': [
              {
                'width': 640,
                'height': 480,
                'photo': {
                  'id': 99,
                  'local': {'is_downloading_completed': true, 'path': 'x.jpg'},
                },
              },
            ],
          },
        },
      });
      expect(m.canEditText, isFalse);
      expect(m.actionPreview, '晚霞');

      final sticker = TgMessage(
        id: 23,
        chatId: 7,
        isOutgoing: false,
        date: 1700000300,
        text: '[贴纸]',
        isSticker: true,
      );
      expect(sticker.actionPreview, '[贴纸]');
      expect(sticker.replyToMessageId, 0);
      expect(sticker.isEdited, isFalse);
      expect(sticker.isPinned, isFalse);
    });

    test('updateFromContent 同步编辑后的正文', () {
      final m = TgMessage(
        id: 24,
        chatId: 7,
        isOutgoing: true,
        date: 1700000400,
        text: '旧文本',
      );
      m.updateFromContent({
        '@type': 'messageText',
        'text': {'@type': 'formattedText', 'text': '新文本', 'entities': []},
      });
      expect(m.text, '新文本');
      expect(m.caption, '新文本');
    });
  });
}
