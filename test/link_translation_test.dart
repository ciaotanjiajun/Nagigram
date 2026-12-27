import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/link_text.dart';
import 'package:telegram_client/core/link_translation.dart';
import 'package:telegram_client/ui/linkified_text.dart';

void main() {
  group('translation link protection', () {
    test('keeps hidden anchor text in place and rebuilds clickable range', () {
      const text = '点击这里查看详情';
      const links = [
        TextLink(
          start: 2,
          end: 4,
          url: 'https://example.com/detail',
          label: '这里',
        ),
      ];
      final protected = protectLinksForTranslation(text, links);
      expect(protected.text, '点击NGLINK0END查看详情');
      expect(protected.links.single.url, 'https://example.com/detail');

      final restored = restoreLinksInTranslation(
        'Click NGLINK0END to view details',
        protected.links,
      );
      expect(restored.text, 'Click 这里 to view details');
      expect(restored.links, hasLength(1));
      final link = restored.links.single;
      expect(restored.text.substring(link.start, link.end), '这里');
      expect(link.url, 'https://example.com/detail');
    });

    test('restores tokens even if translator inserts spaces', () {
      const text = '打开 官网 看看';
      const links = [
        TextLink(start: 3, end: 5, url: 'https://example.com', label: '官网'),
      ];
      final protected = protectLinksForTranslation(text, links);
      expect(protected.text, '打开 NGLINK0END 看看');
      final restored = restoreLinksInTranslation(
        'Open NG LINK 0 END to check',
        protected.links,
      );
      expect(restored.text, 'Open 官网 to check');
      expect(restored.links.single.start, 'Open '.length);
    });

    test(
      'appends missing anchor text at the end instead of dropping the link',
      () {
        const text = '点击这里查看';
        const links = [
          TextLink(start: 2, end: 4, url: 'https://example.com', label: '这里'),
        ];
        final protected = protectLinksForTranslation(text, links);
        final restored = restoreLinksInTranslation(
          'Click to view',
          protected.links,
        );
        expect(restored.text, 'Click to view 这里');
        final link = restored.links.single;
        expect(restored.text.substring(link.start, link.end), '这里');
        expect(link.url, 'https://example.com');
      },
    );

    test('handles multiple links including visible URLs', () {
      const text = '看 这里 和 https://example.com/a';
      const links = [
        TextLink(start: 2, end: 4, url: 'https://hidden.example', label: '这里'),
      ];
      final protected = protectLinksForTranslation(text, links);
      expect(protected.text, '看 NGLINK0END 和 NGLINK1END');
      expect(protected.links[1].url, 'https://example.com/a');

      final restored = restoreLinksInTranslation(
        'See NGLINK0END and NGLINK1END',
        protected.links,
      );
      expect(restored.text, 'See 这里 and https://example.com/a');
      expect(restored.links, hasLength(2));
      expect(restored.links[1].url, 'https://example.com/a');
      expect(
        restored.text.substring(restored.links[1].start, restored.links[1].end),
        'https://example.com/a',
      );
    });
  });

  testWidgets(
    'translated anchor text stays tappable inside the translated sentence',
    (tester) async {
      const text = '点击这里查看详情';
      const links = [
        TextLink(
          start: 2,
          end: 4,
          url: 'https://example.com/detail',
          label: '这里',
        ),
      ];
      final protected = protectLinksForTranslation(text, links);
      final restored = restoreLinksInTranslation(
        'Click NGLINK0END to view details',
        protected.links,
      );
      String? opened;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LinkifiedText(
              restored.text,
              links: restored.links,
              opener: (url) async {
                opened = url;
                return true;
              },
            ),
          ),
        ),
      );
      expect(find.textContaining('原文链接', findRichText: true), findsNothing);
      await tester.tapOnText(find.textRange.ofSubstring('这里'));
      await tester.pump();
      expect(opened, 'https://example.com/detail');
    },
  );
}
