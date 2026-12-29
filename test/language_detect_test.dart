import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/language_detect.dart';

void main() {
  group('AutoTranslateLanguage 中文目标', () {
    const target = 'zh-CN';

    bool auto(String text, [String lang = target]) =>
        AutoTranslateLanguage.shouldAutoTranslate(text: text, targetLang: lang);

    test('中文及带数字表情链接的中文不自动翻译', () {
      expect(auto('你好，今天怎么样？'), isFalse);
      expect(auto('繁体中文也要跳过'), isFalse);
      expect(auto('今晚 20:30 见 😀 @Rinagi https://example.com/a?b=1'), isFalse);
      expect(auto('看看这个 `flutter analyze` 结果。'), isFalse);
    });

    test('中文夹杂其他语言不自动翻译', () {
      expect(auto('你好 hello'), isFalse);
      expect(auto('这个 bug 明天修'), isFalse);
      expect(auto('中文 mixed with English words'), isFalse);
    });

    test('纯非系统语言自动翻译', () {
      expect(auto('Hello, how are you?'), isTrue);
      expect(auto('こんにちは世界'), isTrue);
      expect(auto('안녕하세요'), isTrue);
      expect(auto('Привет, как дела?'), isTrue);
      expect(auto('Bonjour tout le monde'), isTrue);
    });

    test('只有符号数字表情或链接不自动翻译', () {
      expect(auto('123456'), isFalse);
      expect(auto('😀😀😀'), isFalse);
      expect(auto('https://example.com'), isFalse);
      expect(auto('---'), isFalse);
    });

    test('繁体中文目标同样跳过中文与混杂文本', () {
      expect(auto('你好世界', 'zh-TW'), isFalse);
      expect(auto('你好 hello', 'zh-TW'), isFalse);
      expect(auto('Hello world', 'zh-TW'), isTrue);
    });
  });

  group('AutoTranslateLanguage 其他目标语言', () {
    bool auto(String text, String lang) =>
        AutoTranslateLanguage.shouldAutoTranslate(text: text, targetLang: lang);

    test('英语目标', () {
      expect(auto('Hello, how are you?', 'en'), isFalse);
      expect(auto('Hello bonjour', 'en'), isFalse);
      expect(auto('你好世界', 'en'), isTrue);
      expect(auto('Bonjour tout le monde', 'en'), isTrue);
      expect(auto('Merci beaucoup', 'en'), isTrue);
      expect(auto('Rinagi', 'en'), isFalse);
      expect(auto('你好 hello', 'en'), isFalse);
    });

    test('日语目标', () {
      expect(auto('こんにちは世界', 'ja'), isFalse);
      expect(auto('你好世界', 'ja'), isTrue);
      expect(auto('こんにちは hello', 'ja'), isFalse);
    });

    test('法语与俄语目标', () {
      expect(auto('Bonjour tout le monde', 'fr'), isFalse);
      expect(auto('Hello, how are you?', 'fr'), isTrue);
      expect(auto('Привет, как дела?', 'ru'), isFalse);
      expect(auto('Привіт, як справи?', 'ru'), isTrue);
      expect(auto('Hello world', 'ru'), isTrue);
    });
  });
}
