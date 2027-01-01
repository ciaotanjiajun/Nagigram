import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/link_text.dart';
import 'package:telegram_client/core/models.dart';
import 'package:telegram_client/core/telegram_link.dart';

TelegramLinkTarget? parse(String url) => parseTelegramLinkTarget(url);

void main() {
  group('parseTelegramLinkTarget', () {
    test('解析公开用户名与频道帖子链接', () {
      final a = parse('https://t.me/telegram')!;
      expect(a.username, 'telegram');
      expect(a.messageId, isNull);
      final b = parse('https://t.me/channel_name/123?single')!;
      expect(b.username, 'channel_name');
      expect(b.messageId, 123);
      final c = parse('https://telegram.me/durov/55')!;
      expect(c.username, 'durov');
      expect(c.messageId, 55);
      final s = parse('https://t.me/s/telegram/321')!;
      expect(s.username, 'telegram');
      expect(s.messageId, 321);
      final bare = parse('t.me/channel_name/88')!;
      expect(bare.username, 'channel_name');
      expect(bare.messageId, 88);
      final bareHost = parse('www.t.me/channel_name')!;
      expect(bareHost.username, 'channel_name');
      expect(bareHost.messageId, isNull);
    });

    test('解析私有频道帖子链接为 -100 频道 id', () {
      final a = parse('https://t.me/c/1234567890/77')!;
      expect(a.chatId, -1001234567890);
      expect(a.messageId, 77);
      final b = parse('tg://privatepost?channel=1234567890&post=77')!;
      expect(b.chatId, -1001234567890);
      expect(b.messageId, 77);
    });

    test('解析邀请链接与 tg:// 深链', () {
      final a = parse('https://t.me/+AbCd_123-xyz')!;
      expect(a.inviteHash, 'AbCd_123-xyz');
      expect(a.isInviteLink, isTrue);
      final b = parse('https://t.me/joinchat/AbCdEf')!;
      expect(b.inviteHash, 'AbCdEf');
      final c = parse('tg://resolve?domain=nagigram&post=42')!;
      expect(c.username, 'nagigram');
      expect(c.messageId, 42);
      final d = parse('tg://openmessage?chat_id=-1001234567890&message_id=9')!;
      expect(d.chatId, -1001234567890);
      expect(d.messageId, 9);
      final e = parse('tg://join?invite=Hash1234')!;
      expect(e.inviteHash, 'Hash1234');
    });

    test('解析省略双斜杠的 tg: 深链', () {
      // Telegram 官网「VIEW IN TELEGRAM」按钮实际给出的是 tg:resolve?domain=...。
      final a = parse('tg:resolve?domain=saltplayerupdate')!;
      expect(a.username, 'saltplayerupdate');
      expect(a.messageId, isNull);
      final b = parse('tg:resolve?domain=saltplayerupdate&post=88')!;
      expect(b.username, 'saltplayerupdate');
      expect(b.messageId, 88);
      final c = parse('tg:openmessage?chat_id=-1001234567890&message_id=9')!;
      expect(c.chatId, -1001234567890);
      expect(c.messageId, 9);
      final d = parse('tg:join?invite=Hash1234')!;
      expect(d.inviteHash, 'Hash1234');
      final e = parse('tg:privatepost?channel=1234567890&post=77')!;
      expect(e.chatId, -1001234567890);
      expect(e.messageId, 77);
    });

    test('拒绝普通网站与危险协议', () {
      expect(parse('https://example.com/telegram'), isNull);
      expect(parse('mailto:dev@example.com'), isNull);
      expect(parse('javascript:alert(1)'), isNull);
      expect(parse('https://t.me/c/abc/1'), isNull);
      expect(parse('https://t.me/telegram/not-a-number'), isNull);
      expect(
        parse('https://t.me/share/url?url=https%3A%2F%2Fexample.com'),
        isNull,
      );
      expect(parse('https://t.me/addstickers/PackName'), isNull);
    });
  });

  group('parseTelegramLoginLink', () {
    test('识别电脑端登录二维码链接并统一为 tg://login', () {
      expect(
        parseTelegramLoginLink('tg://login?token=AQGv5C9abc_D-123'),
        'tg://login?token=AQGv5C9abc_D-123',
      );
      expect(
        parseTelegramLoginLink('tg:login?token=abc123'),
        'tg://login?token=abc123',
      );
      expect(
        parseTelegramLoginLink('https://t.me/login?token=xyz%3D'),
        'tg://login?token=xyz%3D',
      );
      expect(
        parseTelegramLoginLink('  https://telegram.me/login?token=abc  '),
        'tg://login?token=abc',
      );
    });

    test('拒绝缺少令牌的登录链接与普通聊天链接', () {
      expect(parseTelegramLoginLink('tg://login'), isNull);
      expect(parseTelegramLoginLink('tg://login?token='), isNull);
      expect(parseTelegramLoginLink('https://t.me/login'), isNull);
      expect(parseTelegramLoginLink('https://example.com/login?token=abc'), isNull);
      expect(parseTelegramLoginLink('https://t.me/saltplayerupdate'), isNull);
      expect(parseTelegramLoginLink('tg://resolve?domain=saltplayerupdate'), isNull);
    });
  });

  test('内联键盘回调按钮保留 base64 数据，机器人编辑消息后可替换或移除键盘', () {
    final m = TgMessage.fromRaw({
      'id': 21,
      'chat_id': 20,
      'is_outgoing': false,
      'date': 100,
      'reply_markup': {
        '@type': 'replyMarkupInlineKeyboard',
        'rows': [
          [
            {
              '@type': 'inlineKeyboardButton',
              'text': '下一页',
              'type': {
                '@type': 'inlineKeyboardButtonTypeCallback',
                'data': 'bmV4dF9wYWdl',
              },
            },
          ],
        ],
      },
      'content': {
        '@type': 'messageText',
        'text': {'text': '第一页', 'entities': []},
      },
    });
    expect(m.inlineKeyboard.single.single.kind, TgInlineButtonKind.callback);
    expect(m.inlineKeyboard.single.single.data, 'bmV4dF9wYWdl');
    m.applyReplyMarkup({
      '@type': 'replyMarkupInlineKeyboard',
      'rows': [
        [
          {
            '@type': 'inlineKeyboardButton',
            'text': '第二页',
            'type': {
              '@type': 'inlineKeyboardButtonTypeCallback',
              'data': 'cGFnZV90d28=',
            },
          },
        ],
      ],
    });
    expect(m.inlineKeyboard.single.single.data, 'cGFnZV90d28=');
    m.applyReplyMarkup(null);
    expect(m.hasInlineKeyboard, isFalse);
  });

  test('TgMessage.fromRaw 解析 web_page 链接预览，无正文时用标题兜底', () {
    final msg = TgMessage.fromRaw({
      'id': 10,
      'chat_id': 20,
      'is_outgoing': false,
      'date': 100,
      'content': {
        '@type': 'messageText',
        'text': {'text': '', 'entities': []},
        'web_page': {
          '@type': 'webPage',
          'url': 'https://t.me/telegram/123',
          'display_url': 't.me/telegram/123',
          'site_name': 'Telegram',
          'title': '频道帖子标题',
          'description': '帖子简介',
        },
      },
    });
    expect(msg.hasWebPage, isTrue);
    expect(msg.webPageUrl, 'https://t.me/telegram/123');
    expect(msg.webPageDisplayUrl, 't.me/telegram/123');
    expect(msg.webPageTitle, '频道帖子标题');
    expect(msg.webPageDescription, '帖子简介');
    expect(msg.webPageLabel, 't.me/telegram/123');
    expect(msg.text, '频道帖子标题');
  });

  test('TgMessage.fromRaw 解析新版 TDLib link_preview 与 formattedText 描述', () {
    final msg = TgMessage.fromRaw({
      'id': 12,
      'chat_id': 20,
      'is_outgoing': false,
      'date': 100,
      'content': {
        '@type': 'messageText',
        'text': {'@type': 'formattedText', 'text': '', 'entities': []},
        'link_preview': {
          '@type': 'linkPreview',
          'url': 'https://t.me/cosbika/999',
          'display_url': 't.me/cosbika/999',
          'site_name': 'Telegram',
          'title': '频道里的帖子',
          'description': {
            '@type': 'formattedText',
            'text': '预览描述里的 #标签',
            'entities': [],
          },
          'type': {'@type': 'linkPreviewTypeMessage'},
        },
      },
    });
    expect(msg.hasWebPage, isTrue);
    expect(msg.webPageUrl, 'https://t.me/cosbika/999');
    expect(msg.webPageTitle, '频道里的帖子');
    expect(msg.webPageDescription, '预览描述里的 #标签');
    expect(msg.text, '频道里的帖子');
  });

  test('TgMessage.fromRaw 把 messageAnimation 映射为可下载视频', () {
    final msg = TgMessage.fromRaw({
      'id': 11,
      'chat_id': 20,
      'is_outgoing': false,
      'date': 100,
      'content': {
        '@type': 'messageAnimation',
        'caption': {'text': '动图说明', 'entities': []},
        'animation': {
          'duration': 4,
          'width': 320,
          'height': 240,
          'file_name': 'clip.mp4',
          'animation': {
            'id': 88,
            'size': 12345,
            'local': {'is_downloading_completed': false},
          },
        },
      },
    });
    expect(msg.isVideo, isTrue);
    expect(msg.videoFileId, 88);
    expect(msg.videoName, 'clip.mp4');
    expect(msg.videoDuration, 4);
    expect(msg.caption, '动图说明');
  });

  test('resolveLinks 同时保留显式实体链接与自动识别的裸链接', () {
    const text = '关注 @nagigram 或打开 t.me/telegram/123';
    final mention = TextLink(
      start: text.indexOf('@nagigram'),
      end: text.indexOf('@nagigram') + '@nagigram'.length,
      url: 'https://t.me/nagigram',
      label: '@nagigram',
    );
    final links = resolveLinks(text, [mention]);
    expect(links.map((l) => l.url).toList(), [
      'https://t.me/nagigram',
      'https://t.me/telegram/123',
    ]);
  });
}
