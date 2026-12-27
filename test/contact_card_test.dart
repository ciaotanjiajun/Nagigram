import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/models.dart';

void main() {
  group('联系人名片消息', () {
    test('解析 messageContact 的姓名、手机号与用户 id', () {
      final message = TgMessage.fromRaw({
        'id': 501,
        'chat_id': 1,
        'is_outgoing': false,
        'date': 1767000000,
        'content': {
          '@type': 'messageContact',
          'contact': {
            '@type': 'contact',
            'phone_number': '+86 138 0013 8000',
            'first_name': 'Carol',
            'last_name': 'Wang',
            'vcard': '',
            'user_id': 880002,
          },
        },
      });
      expect(message.isContact, isTrue);
      expect(message.contact!.userId, 880002);
      expect(message.contact!.firstName, 'Carol');
      expect(message.contact!.lastName, 'Wang');
      expect(message.contact!.phoneNumber, '+86 138 0013 8000');
      expect(message.text, '[联系人] Carol Wang');
      expect(message.translatableText, isEmpty);
      expect(message.canEditText, isFalse);
      expect(message.actionPreview, 'Carol Wang\n+86 138 0013 8000');
    });

    test('没有姓名时标题退回手机号，空名片仍标记为联系人', () {
      final phoneOnly = TgMessage.fromRaw({
        'id': 502,
        'chat_id': 1,
        'is_outgoing': true,
        'date': 1767000001,
        'content': {
          '@type': 'messageContact',
          'contact': {
            '@type': 'contact',
            'phone_number': '+8613800138000',
            'first_name': '',
            'last_name': '',
            'vcard': '',
            'user_id': 0,
          },
        },
      });
      expect(phoneOnly.isContact, isTrue);
      expect(phoneOnly.contact!.displayLabel, '+8613800138000');
      expect(phoneOnly.text, '[联系人] +8613800138000');

      final empty = TgMessage.fromRaw({
        'id': 503,
        'chat_id': 1,
        'is_outgoing': false,
        'date': 1767000002,
        'content': {'@type': 'messageContact', 'contact': <String, dynamic>{}},
      });
      expect(empty.isContact, isTrue);
      expect(empty.contact!.copyText, '[联系人]');
      expect(empty.text, '[联系人]');
    });

    test('普通文本消息不受联系人名片字段影响', () {
      final message = TgMessage.fromRaw({
        'id': 504,
        'chat_id': 1,
        'is_outgoing': true,
        'date': 1767000003,
        'content': {
          '@type': 'messageText',
          'text': {'@type': 'formattedText', 'text': '你好', 'entities': []},
        },
      });
      expect(message.isContact, isFalse);
      expect(message.actionPreview, '你好');
      expect(message.canEditText, isTrue);
    });

    test('会话列表最后一条消息预览显示联系人姓名', () {
      expect(
        messageTextFromContent({
          '@type': 'messageContact',
          'contact': {
            '@type': 'contact',
            'phone_number': '+8613800138000',
            'first_name': 'Carol',
            'last_name': 'Wang',
            'user_id': 880002,
          },
        }),
        '[联系人] Carol Wang',
      );
    });
  });
}
