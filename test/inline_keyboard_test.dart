import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/models.dart';
import 'package:telegram_client/core/rust_core.dart';
import 'package:telegram_client/core/td_account.dart';

Map<String, dynamic> _keyboardMessage({String text = '搜索结果'}) => {
  'id': 88,
  'chat_id': 7,
  'is_outgoing': false,
  'date': 1767000000,
  'content': {
    '@type': 'messageText',
    'text': {'@type': 'formattedText', 'text': text, 'entities': []},
  },
  'reply_markup': {
    '@type': 'replyMarkupInlineKeyboard',
    'rows': [
      [
        {
          'text': '群组',
          'type': {
            '@type': 'inlineKeyboardButtonTypeCallback',
            'data': 'c2VhcmNoOmdyb3Vw',
          },
        },
        {
          'text': '频道',
          'type': {
            '@type': 'inlineKeyboardButtonTypeCallback',
            'data': 'c2VhcmNoOmNoYW5uZWw=',
          },
        },
      ],
      [
        {
          'text': 'OK游戏中心',
          'type': {
            '@type': 'inlineKeyboardButtonTypeUrl',
            'url': 'https://t.me/okgamecenter',
          },
        },
        {
          'text': '下一页',
          'type': {
            '@type': 'inlineKeyboardButtonTypeCallback',
            'data': 'bmV4dDoy',
          },
        },
      ],
      [
        {
          'text': '打开用户',
          'type': {'@type': 'inlineKeyboardButtonTypeUser', 'user_id': 123456},
        },
        {
          'text': '复制号码',
          'type': {
            '@type': 'inlineKeyboardButtonTypeCopyText',
            'text': '+86 138 0013 8000',
          },
        },
        {
          'text': '已停用',
          'type': {'@type': 'inlineKeyboardButtonTypeDisabled'},
        },
      ],
    ],
  },
};

void main() {
  group('消息内联键盘解析', () {
    test('解析 reply_markupInlineKeyboard 的行、URL 与回调按钮', () {
      final m = TgMessage.fromRaw(_keyboardMessage());
      expect(m.text, '搜索结果');
      expect(m.hasInlineKeyboard, isTrue);
      expect(m.inlineKeyboard.length, 3);

      expect(m.inlineKeyboard[0].length, 2);
      expect(m.inlineKeyboard[0][0].text, '群组');
      expect(m.inlineKeyboard[0][0].kind, TgInlineButtonKind.callback);
      expect(m.inlineKeyboard[0][0].data, 'c2VhcmNoOmdyb3Vw');
      expect(m.inlineKeyboard[0][0].isCallback, isTrue);
      expect(m.inlineKeyboard[0][0].opensUrl, isFalse);

      expect(m.inlineKeyboard[1][0].text, 'OK游戏中心');
      expect(m.inlineKeyboard[1][0].kind, TgInlineButtonKind.url);
      expect(m.inlineKeyboard[1][0].url, 'https://t.me/okgamecenter');
      expect(m.inlineKeyboard[1][0].opensUrl, isTrue);

      expect(m.inlineKeyboard[2][0].kind, TgInlineButtonKind.user);
      expect(m.inlineKeyboard[2][0].userId, 123456);
      expect(m.inlineKeyboard[2][1].kind, TgInlineButtonKind.copyText);
      expect(m.inlineKeyboard[2][1].copyText, '+86 138 0013 8000');
      expect(m.inlineKeyboard[2][2].kind, TgInlineButtonKind.disabled);
      expect(m.inlineKeyboard[2][2].isInteractive, isFalse);
    });

    test('解析登录链接、WebApp、游戏、带密码回调与 SwitchInline', () {
      final rows = parseInlineKeyboardReplyMarkup({
        '@type': 'replyMarkupInlineKeyboard',
        'rows': [
          [
            {
              'text': '登录',
              'type': {
                '@type': 'inlineKeyboardButtonTypeLoginUrl',
                'url': 'https://example.com/login',
              },
            },
            {
              'text': '网页应用',
              'type': {
                '@type': 'inlineKeyboardButtonTypeWebApp',
                'url': 'https://example.com/app',
              },
            },
          ],
          [
            {
              'text': '游戏',
              'type': {'@type': 'inlineKeyboardButtonTypeCallbackGame'},
            },
            {
              'text': '密码回调',
              'type': {
                '@type': 'inlineKeyboardButtonTypeCallbackWithPassword',
                'data': 'cGFzcw==',
              },
            },
            {
              'text': '分享',
              'type': {
                '@type': 'inlineKeyboardButtonTypeSwitchInline',
                'query': 'hello',
              },
            },
          ],
        ],
      });
      expect(rows[0][0].kind, TgInlineButtonKind.url);
      expect(rows[0][1].kind, TgInlineButtonKind.url);
      expect(rows[1][0].kind, TgInlineButtonKind.callbackGame);
      expect(rows[1][1].kind, TgInlineButtonKind.callbackWithPassword);
      expect(rows[1][2].kind, TgInlineButtonKind.switchInline);
      expect(rows[1][2].query, 'hello');
    });

    test('没有键盘或非内联键盘时为空', () {
      final plain = TgMessage.fromRaw({
        'id': 1,
        'chat_id': 2,
        'date': 3,
        'content': {
          '@type': 'messageText',
          'text': {'@type': 'formattedText', 'text': 'hi', 'entities': []},
        },
      });
      expect(plain.hasInlineKeyboard, isFalse);
      expect(
        parseInlineKeyboardReplyMarkup({'@type': 'replyMarkupRemoveKeyboard'}),
        isEmpty,
      );
      expect(parseInlineKeyboardReplyMarkup(null), isEmpty);
    });

    test('回调 payload 使用 TDLib 对应类型并原样回传 base64 data', () {
      const callback = TgInlineButton(
        text: '下一页',
        kind: TgInlineButtonKind.callback,
        data: 'bmV4dDoy',
      );
      expect(callbackQueryPayloadFor(callback), {
        '@type': 'callbackQueryPayloadData',
        'data': 'bmV4dDoy',
      });

      const password = TgInlineButton(
        text: '密码',
        kind: TgInlineButtonKind.callbackWithPassword,
        data: 'cGFzcw==',
      );
      expect(callbackQueryPayloadFor(password, password: '123456'), {
        '@type': 'callbackQueryPayloadDataWithPassword',
        'password': '123456',
        'data': 'cGFzcw==',
      });

      const game = TgInlineButton(
        text: '游戏',
        kind: TgInlineButtonKind.callbackGame,
        gameShortName: 'tetris',
      );
      expect(callbackQueryPayloadFor(game), {
        '@type': 'callbackQueryPayloadGame',
        'game_short_name': 'tetris',
      });
    });

    test('updateMessageEdited 同步机器人编辑后的新内联键盘', () {
      final acc = TdAccount(RustCore.inert());
      acc.demo = true;
      final m = TgMessage.fromRaw(_keyboardMessage());
      acc.messages[7] = [m];

      acc.handleEvent({
        '@type': 'updateMessageEdited',
        'chat_id': 7,
        'message_id': 88,
        'edit_date': 1767000010,
        'reply_markup': {
          '@type': 'replyMarkupInlineKeyboard',
          'rows': [
            [
              {
                'text': '上一页',
                'type': {
                  '@type': 'inlineKeyboardButtonTypeCallback',
                  'data': 'cHJldg==',
                },
              },
              {
                'text': '下一页',
                'type': {
                  '@type': 'inlineKeyboardButtonTypeCallback',
                  'data': 'bmV4dA==',
                },
              },
            ],
          ],
        },
      });

      expect(m.editDate, 1767000010);
      expect(m.inlineKeyboard.length, 1);
      expect(m.inlineKeyboard.first.map((b) => b.text).toList(), [
        '上一页',
        '下一页',
      ]);
      expect(m.inlineKeyboard.first.first.data, 'cHJldg==');

      acc.handleEvent({
        '@type': 'updateMessageEdited',
        'chat_id': 7,
        'message_id': 88,
        'edit_date': 1767000020,
        'reply_markup': null,
      });
      expect(m.inlineKeyboard, isEmpty);
      acc.dispose();
    });
  });
}
