import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 消息翻译：
/// - 未配置自定义地址时，依次尝试 clients5（dict-chrome-ex 接口）与 translate.googleapis（gtx 接口）；
/// - 配置了自定义地址时，只走 `$base/translate_a/single`（gtx 兼容格式，方便自建反代）。
/// 翻译会把消息文本发送给所选的第三方服务，设置页有提示。
class Translator {
  static const defaultBase = 'https://translate.googleapis.com';
  static const clients5Base = 'https://clients5.google.com';

  static const languages = <String, String>{
    'zh-CN': '简体中文',
    'zh-TW': '繁體中文',
    'en': 'English',
    'ja': '日本語',
    'ko': '한국어',
    'ru': 'Русский',
    'fr': 'Français',
    'de': 'Deutsch',
    'es': 'Español',
  };

  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  static Future<String> translate({
    required String text,
    required String targetLang,
    String endpoint = '',
  }) async {
    final trimmed = endpoint.trim();
    if (trimmed.isNotEmpty) {
      var base = trimmed;
      if (base.endsWith('/')) base = base.substring(0, base.length - 1);
      return _translateGtx(text: text, targetLang: targetLang, base: base);
    }

    final errors = <String>[];
    try {
      return await _translateClients5(text: text, targetLang: targetLang);
    } catch (e) {
      errors.add(_clean(e));
    }
    try {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      return await _translateGtx(text: text, targetLang: targetLang, base: defaultBase);
    } catch (e) {
      errors.add(_clean(e));
    }
    throw Exception(errors.join('；'));
  }

  static String _clean(Object e) => e.toString().replaceFirst('Exception: ', '');

  static Future<String> _translateClients5({required String text, required String targetLang}) async {
    final uri = Uri.parse('$clients5Base/translate_a/t').replace(queryParameters: {
      'client': 'dict-chrome-ex',
      'sl': 'auto',
      'tl': targetLang,
      'q': text,
    });
    final data = await _getJson(uri);
    final sb = StringBuffer();
    if (data is List && data.isNotEmpty) {
      final first = data.first;
      if (first is List && first.isNotEmpty && first.first is String) {
        sb.write(first.first as String);
      } else if (first is List) {
        for (final seg in first) {
          if (seg is List && seg.isNotEmpty && seg.first is String) {
            sb.write(seg.first as String);
          }
        }
      }
    }
    final out = sb.toString().trim();
    if (out.isEmpty) throw Exception('翻译结果为空');
    return out;
  }

  static Future<String> _translateGtx({
    required String text,
    required String targetLang,
    required String base,
  }) async {
    Uri uri;
    try {
      uri = Uri.parse('$base/translate_a/single').replace(queryParameters: {
        'client': 'gtx',
        'sl': 'auto',
        'tl': targetLang,
        'dt': 't',
        'q': text,
      });
    } catch (_) {
      throw Exception('翻译服务地址格式不正确');
    }
    final data = await _getJson(uri);
    final sb = StringBuffer();
    if (data is List && data.isNotEmpty) {
      final first = data.first;
      if (first is List) {
        for (final seg in first) {
          if (seg is List && seg.isNotEmpty && seg.first is String) {
            sb.write(seg.first as String);
          }
        }
      }
    }
    final out = sb.toString().trim();
    if (out.isEmpty) throw Exception('翻译结果为空');
    return out;
  }

  static Future<dynamic> _getJson(Uri uri) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 12));
      req.headers.set(HttpHeaders.userAgentHeader, _ua);
      req.headers.set(HttpHeaders.acceptHeader, '*/*');
      final res = await req.close().timeout(const Duration(seconds: 20));
      final body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 20));
      if (res.statusCode == 429) {
        throw Exception('翻译服务限流 · HTTP 429 · 请稍后重试或在设置里填写自定义翻译服务地址');
      }
      if (res.statusCode != 200) {
        throw Exception('翻译服务返回 HTTP ${res.statusCode}');
      }
      return jsonDecode(body);
    } on TimeoutException {
      throw Exception('翻译超时，请检查网络或在设置里填写自定义翻译服务地址');
    } on SocketException catch (e) {
      throw Exception('无法连接翻译服务：${e.message}');
    } on HandshakeException catch (_) {
      throw Exception('翻译服务 TLS 握手失败，请检查网络或自定义服务地址');
    } finally {
      client.close(force: true);
    }
  }
}