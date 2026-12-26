import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 消息翻译：
/// - 未配置自定义地址时，依次尝试 clients5（dict-chrome-ex 接口）与 translate.googleapis（gtx 接口）；
/// - 配置了自定义地址时，只走 `$base/translate_a/single`（gtx 兼容格式，方便自建反代）。
/// - 翻译前会保护 Markdown 代码块、行内代码与链接地址，长文本自动分段，尽量保留原有排版。
/// 翻译会把消息文本发送给所选的第三方服务，设置页有提示。
class Translator {
  static const defaultBase = 'https://translate.googleapis.com';
  static const clients5Base = 'https://clients5.google.com';

  /// Google 翻译支持的 100+ 语言；排序把常用语言放在前面，其余按中文名排序。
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
    'ar': '阿拉伯语',
    'pt': '葡萄牙语',
    'it': '意大利语',
    'th': '泰语',
    'vi': '越南语',
    'id': '印度尼西亚语',
    'ms': '马来语',
    'hi': '印地语',
    'tr': '土耳其语',
    'nl': '荷兰语',
    'pl': '波兰语',
    'uk': '乌克兰语',
    'af': '南非荷兰语',
    'sq': '阿尔巴尼亚语',
    'am': '阿姆哈拉语',
    'hy': '亚美尼亚语',
    'as': '阿萨姆语',
    'ay': '艾马拉语',
    'az': '阿塞拜疆语',
    'bm': '班巴拉语',
    'eu': '巴斯克语',
    'be': '白俄罗斯语',
    'bn': '孟加拉语',
    'bho': '博杰普尔语',
    'bs': '波斯尼亚语',
    'bg': '保加利亚语',
    'ca': '加泰罗尼亚语',
    'ceb': '宿务语',
    'ny': '齐切瓦语',
    'co': '科西嘉语',
    'hr': '克罗地亚语',
    'cs': '捷克语',
    'da': '丹麦语',
    'dv': '迪维希语',
    'doi': '多格拉语',
    'eo': '世界语',
    'et': '爱沙尼亚语',
    'ee': '埃维语',
    'tl': '菲律宾语',
    'fi': '芬兰语',
    'fy': '弗里斯兰语',
    'gl': '加利西亚语',
    'ka': '格鲁吉亚语',
    'el': '希腊语',
    'gn': '瓜拉尼语',
    'gu': '古吉拉特语',
    'ht': '海地克里奥尔语',
    'ha': '豪萨语',
    'haw': '夏威夷语',
    'he': '希伯来语',
    'hmn': '苗语',
    'hu': '匈牙利语',
    'is': '冰岛语',
    'ig': '伊博语',
    'ilo': '伊洛卡诺语',
    'ga': '爱尔兰语',
    'jv': '爪哇语',
    'kn': '卡纳达语',
    'kk': '哈萨克语',
    'km': '高棉语',
    'rw': '卢旺达语',
    'gom': '孔卡尼语',
    'kri': '克里奥尔语',
    'ku': '库尔德语 · 库尔曼吉',
    'ckb': '库尔德语 · 索拉尼',
    'ky': '吉尔吉斯语',
    'lo': '老挝语',
    'la': '拉丁语',
    'lv': '拉脱维亚语',
    'ln': '林加拉语',
    'lt': '立陶宛语',
    'lg': '卢干达语',
    'lb': '卢森堡语',
    'mk': '马其顿语',
    'mai': '迈蒂利语',
    'mg': '马尔加什语',
    'ml': '马拉雅拉姆语',
    'mt': '马耳他语',
    'mi': '毛利语',
    'mr': '马拉地语',
    'mni': '曼尼普尔语',
    'lus': '米佐语',
    'mn': '蒙古语',
    'my': '缅甸语',
    'ne': '尼泊尔语',
    'no': '挪威语',
    'or': '奥里亚语',
    'om': '奥罗莫语',
    'ps': '普什图语',
    'fa': '波斯语',
    'pa': '旁遮普语',
    'qu': '克丘亚语',
    'ro': '罗马尼亚语',
    'sm': '萨摩亚语',
    'sa': '梵语',
    'gd': '苏格兰盖尔语',
    'nso': '北索托语',
    'sr': '塞尔维亚语',
    'st': '塞索托语',
    'sn': '修纳语',
    'sd': '信德语',
    'si': '僧伽罗语',
    'sk': '斯洛伐克语',
    'sl': '斯洛文尼亚语',
    'so': '索马里语',
    'su': '巽他语',
    'sw': '斯瓦希里语',
    'sv': '瑞典语',
    'tg': '塔吉克语',
    'ta': '泰米尔语',
    'tt': '鞑靼语',
    'te': '泰卢固语',
    'ti': '提格利尼亚语',
    'ts': '宗加语',
    'tk': '土库曼语',
    'ak': '契维语',
    'ur': '乌尔都语',
    'ug': '维吾尔语',
    'uz': '乌兹别克语',
    'cy': '威尔士语',
    'xh': '科萨语',
    'yi': '意第绪语',
    'yo': '约鲁巴语',
    'zu': '祖鲁语',
  };

  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  /// 最大单次请求文本长度（Google 免费接口对 GET 长度敏感）。
  static const int _maxChunk = 1600;

  static Future<String> translate({
    required String text,
    required String targetLang,
    String endpoint = '',
  }) async {
    final trimmedText = text.trim();
    if (trimmedText.isEmpty) return '';
    final protected = protectFormatting(trimmedText);
    final raw = await _translateRaw(
      protected.text,
      targetLang: targetLang,
      endpoint: endpoint,
    );
    return restoreFormatting(raw, protected.tokens);
  }

  static Future<String> _translateRaw(
    String text, {
    required String targetLang,
    required String endpoint,
  }) async {
    final chunks = splitForTranslation(text, _maxChunk);
    final out = <String>[];
    for (var i = 0; i < chunks.length; i++) {
      if (i > 0) {
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }
      out.add(
        await _translateChunk(
          chunks[i],
          targetLang: targetLang,
          endpoint: endpoint,
        ),
      );
    }
    return out.join();
  }

  static Future<String> _translateChunk(
    String text, {
    required String targetLang,
    required String endpoint,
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
      return await _translateGtx(
        text: text,
        targetLang: targetLang,
        base: defaultBase,
      );
    } catch (e) {
      errors.add(_clean(e));
    }
    throw Exception(errors.join('；'));
  }

  static String _clean(Object e) =>
      e.toString().replaceFirst('Exception: ', '');

  /// 翻译前把代码块、行内代码、链接 URL 替换成不会被翻译的占位符。
  static ProtectedText protectFormatting(String text) {
    final tokens = <String>[];
    var output = text;

    String hold(String value) {
      final idx = tokens.length;
      tokens.add(value);
      return 'NGTOKEN${idx}END';
    }

    // 围栏代码块（``` 或 ~~~）
    output = output.replaceAllMapped(
      RegExp(r'```[\s\S]*?```|~~~[\s\S]*?~~~'),
      (m) => hold(m.group(0)!),
    );
    // 行内代码
    output = output.replaceAllMapped(
      RegExp(r'`[^`\n]+`'),
      (m) => hold(m.group(0)!),
    );
    // URL（Markdown 链接目标与裸链接都保留原样）
    output = output.replaceAllMapped(
      RegExp(r'https?://[^\s<>()\[\]]+'),
      (m) {
        final raw = m.group(0)!;
        // 末尾常见标点不吞进去
        final trailing = RegExp(r'[.,;:!?。，；：！？]+$').firstMatch(raw);
        if (trailing == null) return hold(raw);
        final cut = raw.length - trailing.group(0)!.length;
        if (cut <= 0) return hold(raw);
        return '${hold(raw.substring(0, cut))}${trailing.group(0)}';
      },
    );
    return ProtectedText(output, tokens);
  }

  /// 把保护过的占位符还原；容忍翻译服务在占位符两侧插入空白。
  static String restoreFormatting(String translated, List<String> tokens) {
    var out = translated;
    for (var i = 0; i < tokens.length; i++) {
      final pattern = RegExp(
        'NG\\s*TOKEN\\s*$i\\s*END',
        caseSensitive: false,
      );
      out = out.replaceAll(pattern, tokens[i]);
    }
    return out;
  }

  /// 按段落 / 句子切分长文本，尽量在换行或句末断开，保持原文顺序。
  static List<String> splitForTranslation(String text, int maxLen) {
    if (text.length <= maxLen) return [text];
    final chunks = <String>[];
    var start = 0;
    while (start < text.length) {
      var end = (start + maxLen).clamp(0, text.length);
      if (end < text.length) {
        final window = text.substring(start, end);
        var cut = window.lastIndexOf('\n');
        if (cut < maxLen ~/ 3) {
          cut = _lastSentenceBreak(window);
        }
        if (cut >= maxLen ~/ 3) {
          end = start + cut + 1;
        }
      }
      chunks.add(text.substring(start, end));
      start = end;
    }
    return chunks;
  }

  static int _lastSentenceBreak(String window) {
    var best = -1;
    for (final pattern in const [
      '。',
      '！',
      '？',
      '. ',
      '! ',
      '? ',
      '；',
      '; ',
      '，',
      ', ',
      ' ',
    ]) {
      final i = window.lastIndexOf(pattern);
      if (i > best) best = i;
    }
    return best;
  }

  static Future<String> _translateClients5({
    required String text,
    required String targetLang,
  }) async {
    final uri = Uri.parse('$clients5Base/translate_a/t').replace(
      queryParameters: {
        'client': 'dict-chrome-ex',
        'sl': 'auto',
        'tl': targetLang,
        'q': text,
      },
    );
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
      uri = Uri.parse('$base/translate_a/single').replace(
        queryParameters: {
          'client': 'gtx',
          'sl': 'auto',
          'tl': targetLang,
          'dt': 't',
          'q': text,
        },
      );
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
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client
          .getUrl(uri)
          .timeout(const Duration(seconds: 12));
      req.headers.set(HttpHeaders.userAgentHeader, _ua);
      req.headers.set(HttpHeaders.acceptHeader, '*/*');
      final res = await req.close().timeout(const Duration(seconds: 20));
      final body = await res
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 20));
      if (res.statusCode == 429) {
        throw Exception(
          '翻译服务限流 · HTTP 429 · 请稍后重试或在设置里填写自定义翻译服务地址',
        );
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

/// 受保护的文本：占位符替换后的文本 + 原文片段列表。
class ProtectedText {
  const ProtectedText(this.text, this.tokens);
  final String text;
  final List<String> tokens;
}