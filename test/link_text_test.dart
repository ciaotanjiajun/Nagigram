import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/link_text.dart';
import 'package:telegram_client/core/models.dart';
import 'package:telegram_client/ui/linkified_text.dart';

void main() {
  group('parseFormattedText', () {
    test('收起首尾空白时同步平移实体偏移，支持隐藏链接', () {
      const full = '  看这里 https://hidden.example/path 就行';
      final fmt = parseFormattedText({
        'text': full,
        'entities': [
          {
            'offset': 2,
            'length': 3,
            'type': {'@type': 'textEntityTypeTextUrl', 'url': 'https://t.me/channel'},
          },
        ],
      });
      expect(fmt.text, '看这里 https://hidden.example/path 就行');
      expect(fmt.links, hasLength(1));
      final link = fmt.links.single;
      expect(fmt.text.substring(link.start, link.end), '看这里');
      expect(link.url, 'https://t.me/channel');
    });

    test('解析 URL、邮箱与 @用户名实体，拒绝危险协议', () {
      const full = 'A https://example.com B dev@example.com C @nagigram D';
      final fmt = parseFormattedText({
        'text': full,
        'entities': [
          {
            'offset': 2,
            'length': 19,
            'type': {'@type': 'textEntityTypeUrl'},
          },
          {
            'offset': 24,
            'length': 15,
            'type': {'@type': 'textEntityTypeEmailAddress'},
          },
          {
            'offset': 42,
            'length': 9,
            'type': {'@type': 'textEntityTypeMention'},
          },
          {
            'offset': 0,
            'length': 1,
            'type': {'@type': 'textEntityTypeTextUrl', 'url': 'javascript:alert(1)'},
          },
        ],
      });
      expect(fmt.links.map((l) => l.url).toList(), [
        'https://example.com',
        'mailto:dev@example.com',
        'https://t.me/nagigram',
      ]);
    });
  });

  group('findAutoLinks', () {
    test('识别正文里的网址并去掉中文标点', () {
      final links = findAutoLinks('仓库 https://github.com/ciaotanjiajun/Nagigram，欢迎查看。');
      expect(links, hasLength(1));
      expect(links.single.url, 'https://github.com/ciaotanjiajun/Nagigram');
      expect(links.single.label, 'https://github.com/ciaotanjiajun/Nagigram');
    });

    test('保留成对括号，去掉句末多余右括号', () {
      final links = findAutoLinks('见 (https://en.wikipedia.org/wiki/Foo_(bar)) 和 https://example.com/a)。');
      expect(links.map((l) => l.url).toList(), [
        'https://en.wikipedia.org/wiki/Foo_(bar)',
        'https://example.com/a',
      ]);
    });

    test('识别 www、裸域名、tg 链接、邮箱，带查询参数的 & 不截断', () {
      final links = findAutoLinks(
        'www.example.com/path?q=1&b=2 t.me/nagigram tg://resolve?domain=nagigram dev@example.com',
      );
      expect(links.map((l) => l.url).toList(), [
        'https://www.example.com/path?q=1&b=2',
        'https://t.me/nagigram',
        'tg://resolve?domain=nagigram',
        'mailto:dev@example.com',
      ]);
    });

    test('不把文件名当域名，拒绝危险协议', () {
      expect(findAutoLinks('文件 notes.pdf 和 report.docx'), isEmpty);
      expect(isAllowedExternalUrl('javascript:alert(1)'), isFalse);
      expect(isAllowedExternalUrl('file:///etc/passwd'), isFalse);
      expect(isAllowedExternalUrl('https://example.com'), isTrue);
    });
  });

  test('TgMessage.fromRaw 保存正文与说明文字实体链接', () {
    final msg = TgMessage.fromRaw({
      'id': 1,
      'chat_id': 2,
      'is_outgoing': false,
      'date': 100,
      'content': {
        '@type': 'messageText',
        'text': {
          'text': '文档 https://example.com/doc',
          'entities': [
            {
              'offset': 3,
              'length': 23,
              'type': {'@type': 'textEntityTypeUrl'},
            },
          ],
        },
      },
    });
    expect(msg.textLinks, hasLength(1));
    expect(msg.textLinks.single.url, 'https://example.com/doc');
    expect(msg.captionLinks, hasLength(1));
  });

  testWidgets('LinkifiedText 点击链接会回调地址', (tester) async {
    final opened = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: LinkifiedText(
          '仓库 https://github.com/ciaotanjiajun/Nagigram 欢迎',
          opener: (url) async {
            opened.add(url);
            return true;
          },
        ),
      ),
    ));
    await tester.tapOnText(find.textRange.ofSubstring('https://github.com/ciaotanjiajun/Nagigram'));
    await tester.pump();
    expect(opened, ['https://github.com/ciaotanjiajun/Nagigram']);
  });

  testWidgets('LinkifiedText 用显式实体链接而不是重复自动识别', (tester) async {
    const text = '点这里打开';
    final links = [
      const TextLink(start: 0, end: 3, url: 'https://t.me/channel', label: '点这里'),
    ];
    final opened = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: LinkifiedText(
          text,
          links: links,
          opener: (url) async {
            opened.add(url);
            return true;
          },
        ),
      ),
    ));
    final rich = tester.widget<Text>(find.byType(Text));
    final span = rich.textSpan! as TextSpan;
    final children = span.children!.cast<TextSpan>();
    expect(children.first.recognizer, isA<TapGestureRecognizer>());
    (children.first.recognizer! as TapGestureRecognizer).onTap!();
    await tester.pump();
    expect(opened, ['https://t.me/channel']);
  });
}