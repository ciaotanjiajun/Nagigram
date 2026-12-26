import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/translator.dart';

void main() {
  group('Translator languages', () {
    test('supports more than 100 languages', () {
      expect(Translator.languages.length, greaterThanOrEqualTo(100));
      expect(Translator.languages['zh-CN'], '简体中文');
      expect(Translator.languages['en'], 'English');
    });
  });

  group('formatting protection', () {
    test('keeps code blocks, inline code and links intact', () {
      const text = '看看这个 `flutter analyze` 和链接 https://example.com/a?b=1 以及\n'
          '```dart\nvoid main() {}\n```\n还有 **重点** 内容。';
      final protected = Translator.protectFormatting(text);
      expect(protected.text, isNot(contains('flutter analyze')));
      expect(protected.text, isNot(contains('https://example.com')));
      expect(protected.text, isNot(contains('void main()')));
      // 模拟翻译服务只翻译普通文本并保留占位符
      final translated = protected.text.replaceFirst('看看这个', 'Look at this');
      final restored = Translator.restoreFormatting(translated, protected.tokens);
      expect(restored, contains('`flutter analyze`'));
      expect(restored, contains('https://example.com/a?b=1'));
      expect(restored, contains('```dart\nvoid main() {}\n```'));
      expect(restored, contains('**重点**'));
    });

    test('restores tokens even if spaces were inserted', () {
      final restored = Translator.restoreFormatting(
        'A NG TOKEN 0 END B',
        const ['`code`'],
      );
      expect(restored, 'A `code` B');
    });

    test('leaves trailing punctuation outside a URL token', () {
      final protected = Translator.protectFormatting('见 https://a.example/x.');
      expect(protected.tokens, ['https://a.example/x']);
      expect(protected.text, endsWith('.'));
    });
  });

  group('long text splitting', () {
    test('splits at paragraph or sentence boundaries', () {
      final text = List<String>.generate(40, (i) => '第 $i 段内容。').join('\n');
      final chunks = Translator.splitForTranslation(text, 120);
      expect(chunks.length, greaterThan(1));
      expect(chunks.join(), text);
      for (final chunk in chunks) {
        expect(chunk.length, lessThanOrEqualTo(120));
      }
    });

    test('short text stays one chunk', () {
      expect(Translator.splitForTranslation('你好', 1600), ['你好']);
    });
  });
}