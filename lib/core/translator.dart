import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'digest.dart';
import 'link_text.dart';
import 'link_translation.dart';

/// 消息翻译：
/// - 支持 Google、DeepL、Microsoft、Yandex、Lingocloud、YouDao、Sogou、Baidu 八家服务商；
/// - Google 未配置自定义地址时依次尝试 clients5 与 translate.googleapis；其余服务商按各自免费或官方接口调用；
/// - 翻译前会保护 Markdown 代码块、行内代码与链接地址，长文本自动分段，尽量保留原有排版。
/// 翻译会把消息文本发送给所选的第三方服务，设置页有提示。
class Translator {
  static const defaultBase = 'https://translate.googleapis.com';
  static const clients5Base = 'https://clients5.google.com';
  static const google = 'google';
  static const deepl = 'deepl';
  static const microsoft = 'microsoft';
  static const yandex = 'yandex';
  static const lingocloud = 'lingocloud';
  static const youdao = 'youdao';
  static const sogou = 'sogou';
  static const baidu = 'baidu';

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

  /// 最大单次请求文本长度（兼容 DeepL 匿名接口 1500 字符上限）。
  static const int _maxChunk = 1200;

  static Future<String> translate({
    required String text,
    required String targetLang,
    String endpoint = '',
    String provider = google,
    Map<String, String> credentials = const {},
  }) async {
    final trimmedText = text.trim();
    if (trimmedText.isEmpty) return '';
    final protected = protectFormatting(trimmedText);
    final raw = await _translateRaw(
      protected.text,
      targetLang: targetLang,
      endpoint: endpoint,
      provider: provider,
      credentials: credentials,
    );
    return restoreFormatting(raw, protected.tokens);
  }

  /// 翻译并保留消息里的链接与软链锚文本：锚文本用占位符保护，译文回来后
  /// 还原到原位置并重建译文坐标系的点击范围。
  static Future<LinkedTranslation> translateRich({
    required String text,
    List<TextLink> links = const [],
    required String targetLang,
    String endpoint = '',
    String provider = google,
    Map<String, String> credentials = const {},
  }) async {
    final trimmedText = text.trim();
    if (trimmedText.isEmpty)
      return const LinkedTranslation(text: '', links: []);
    final protected = protectLinksForTranslation(trimmedText, links);
    final raw = await translate(
      text: protected.text,
      targetLang: targetLang,
      endpoint: endpoint,
      provider: provider,
      credentials: credentials,
    );
    return restoreLinksInTranslation(raw, protected.links);
  }

  static Future<String> _translateRaw(
    String text, {
    required String targetLang,
    required String endpoint,
    required String provider,
    required Map<String, String> credentials,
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
          provider: provider,
          credentials: credentials,
        ),
      );
    }
    return out.join();
  }

  static Future<String> _translateChunk(
    String text, {
    required String targetLang,
    required String endpoint,
    required String provider,
    required Map<String, String> credentials,
  }) async {
    final id = provider.trim().isEmpty ? google : provider.trim();
    switch (id) {
      case deepl:
        return _translateDeepL(text: text, targetLang: targetLang);
      case microsoft:
        return _translateMicrosoft(text: text, targetLang: targetLang);
      case yandex:
        return _translateYandex(text: text, targetLang: targetLang);
      case lingocloud:
        return _translateLingocloud(
          text: text,
          targetLang: targetLang,
          credentials: credentials,
        );
      case youdao:
        return _translateYoudao(
          text: text,
          targetLang: targetLang,
          credentials: credentials,
        );
      case sogou:
        return _translateSogou(text: text, targetLang: targetLang);
      case baidu:
        return _translateBaidu(
          text: text,
          targetLang: targetLang,
          credentials: credentials,
        );
      case google:
      default:
        return _translateGoogle(
          text: text,
          targetLang: targetLang,
          endpoint: endpoint,
        );
    }
  }

  static Future<String> _translateGoogle({
    required String text,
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

  static Future<String> _translateDeepL({
    required String text,
    required String targetLang,
  }) async {
    final target = _deeplTarget(targetLang);
    final reply = await _send(
      method: 'POST',
      uri: Uri.parse('https://oneshot-free.www.deepl.com/v1/translate'),
      headers: const {
        HttpHeaders.contentTypeHeader: 'application/json',
        HttpHeaders.authorizationHeader: 'None',
      },
      body: jsonEncode({
        'text': [text],
        'target_lang': target,
        'usage_type': 'translate',
      }),
    );
    _requireOk(reply, 'DeepL');
    final data = reply.json;
    final translations = data is Map ? data['translations'] : null;
    if (translations is List && translations.isNotEmpty) {
      final first = translations.first;
      if (first is Map && first['text'] is String) {
        final out = (first['text'] as String).trim();
        if (out.isNotEmpty) return out;
      }
    }
    throw Exception('DeepL 返回内容为空');
  }

  static Future<String> _translateMicrosoft({
    required String text,
    required String targetLang,
  }) async {
    final target = _microsoftTarget(targetLang);
    final uri = Uri.https('edge.microsoft.com', '/translate/translatetext', {
      'to': target,
      'isEnterpriseClient': 'false',
    });
    final reply = await _send(
      method: 'POST',
      uri: uri,
      headers: const {HttpHeaders.contentTypeHeader: 'application/json'},
      body: jsonEncode([text]),
    );
    _requireOk(reply, 'Microsoft 翻译');
    final data = reply.json;
    if (data is List && data.isNotEmpty) {
      final first = data.first;
      final translations = first is Map ? first['translations'] : null;
      if (translations is List && translations.isNotEmpty) {
        final t = translations.first;
        if (t is Map && t['text'] is String) {
          final out = (t['text'] as String).trim();
          if (out.isNotEmpty) return out;
        }
      }
    }
    throw Exception('Microsoft 翻译返回内容为空');
  }

  static Future<String> _translateYandex({
    required String text,
    required String targetLang,
  }) async {
    final target = _yandexLang(targetLang);
    final source = await _yandexDetect(text);
    if (source == target) return text;
    final uri = Uri.https(
      'browser.translate.yandex.net',
      '/api/v1/tr.json/translate',
      {
        'srv': 'browser_video_translation',
        'lang': '$source-$target',
        'text': text,
      },
    );
    final reply = await _send(
      method: 'POST',
      uri: uri,
      headers: const {
        'Origin': 'https://youtube.com',
        HttpHeaders.refererHeader: 'https://youtube.com',
        HttpHeaders.contentTypeHeader: 'application/x-www-form-urlencoded',
      },
      body: 'maxRetryCount=2&fetchAbortTimeout=500',
    );
    _requireOk(reply, 'Yandex 翻译');
    final data = reply.json;
    final list = data is Map ? data['text'] : null;
    if (list is List && list.isNotEmpty && list.first is String) {
      final out = (list.first as String).trim();
      if (out.isNotEmpty) return out;
    }
    throw Exception('Yandex 翻译返回内容为空');
  }

  static Future<String> _yandexDetect(String text) async {
    final uri = Uri.parse(
      'https://browser.translate.yandex.net/api/v1/tr.json/detect'
      '?srv=browser_video_translation&text=${Uri.encodeQueryComponent(text)}',
    );
    final reply = await _send(
      method: 'POST',
      uri: uri,
      headers: const {
        'Origin': 'https://youtube.com',
        HttpHeaders.refererHeader: 'https://youtube.com',
      },
      body: '',
    );
    _requireOk(reply, 'Yandex 翻译');
    final data = reply.json;
    final lang = data is Map ? data['lang']?.toString().trim() : null;
    if (lang == null || lang.isEmpty) throw Exception('Yandex 翻译无法识别源语言');
    return lang.split('-').first.toLowerCase();
  }

  static Future<String> _translateSogou({
    required String text,
    required String targetLang,
  }) async {
    final to = _sogouTarget(targetLang);
    final cookies = <String, String>{};
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final home = await _send(
        method: 'GET',
        uri: Uri.parse('https://fanyi.sogou.com/text'),
        headers: const {HttpHeaders.refererHeader: 'https://fanyi.sogou.com/'},
        cookieJar: cookies,
        client: client,
      );
      _requireOk(home, '搜狗翻译');
      final sign = md5Hex('auto${to}${text}109984457');
      final uuid = _uuidV4();
      final reply = await _send(
        method: 'POST',
        uri: Uri.parse('https://fanyi.sogou.com/reventondc/translateV2'),
        headers: const {
          HttpHeaders.contentTypeHeader: 'application/json',
          'Origin': 'https://fanyi.sogou.com',
          HttpHeaders.refererHeader: 'https://fanyi.sogou.com/text',
        },
        body: jsonEncode({
          'from': 'auto',
          'to': to,
          'text': text,
          'client': 'pc',
          'fr': 'browser_pc',
          'needQc': 1,
          's': sign,
          'uuid': uuid,
          'exchange': false,
        }),
        cookieJar: cookies,
        client: client,
      );
      _requireOk(reply, '搜狗翻译');
      final data = reply.json;
      final body = data is Map ? data['data'] : null;
      final tr = body is Map ? body['translate'] : null;
      if (tr is Map) {
        final code = tr['errorCode']?.toString() ?? '0';
        if (code != '0') throw Exception('搜狗翻译失败 · 错误码 $code');
        final out = tr['dit']?.toString().trim();
        if (out != null && out.isNotEmpty) return out;
      }
      throw Exception('搜狗翻译返回内容为空');
    } finally {
      client.close(force: true);
    }
  }

  static Future<String> _translateLingocloud({
    required String text,
    required String targetLang,
    required Map<String, String> credentials,
  }) async {
    final token = (credentials['lingocloud_token'] ?? '').trim();
    if (token.isEmpty) {
      throw Exception('请先在翻译服务设置中填写 Lingocloud 的访问令牌');
    }
    final target = _caiyunTarget(targetLang);
    final reply = await _send(
      method: 'POST',
      uri: Uri.parse('https://api.interpreter.caiyunai.com/v1/translator'),
      headers: {
        HttpHeaders.contentTypeHeader: 'application/json',
        'x-authorization': 'token $token',
      },
      body: jsonEncode({
        'source': [text],
        'trans_type': 'auto2$target',
        'detect': true,
        'media': 'text',
        'request_id': 'nagigram-${DateTime.now().millisecondsSinceEpoch}',
      }),
    );
    _requireOk(reply, 'Lingocloud');
    final data = reply.json;
    final t = data is Map ? data['target'] : null;
    if (t is List && t.isNotEmpty) {
      final out = t.map((e) => e.toString()).join().trim();
      if (out.isNotEmpty) return out;
    }
    if (t is String && t.trim().isNotEmpty) return t.trim();
    final msg = data is Map ? (data['message'] ?? data['error']) : null;
    throw Exception(msg == null ? 'Lingocloud 返回内容为空' : 'Lingocloud 翻译失败：$msg');
  }

  static Future<String> _translateYoudao({
    required String text,
    required String targetLang,
    required Map<String, String> credentials,
  }) async {
    final appId = (credentials['youdao_app_id'] ?? '').trim();
    final secret = (credentials['youdao_app_secret'] ?? '').trim();
    if (appId.isEmpty || secret.isEmpty) {
      throw Exception('请先在翻译服务设置中填写有道翻译的应用 ID 与密钥');
    }
    final q = text;
    final salt = DateTime.now().millisecondsSinceEpoch.toString();
    final curtime = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
    final input = q.length <= 20
        ? q
        : '${q.substring(0, 10)}${q.length}${q.substring(q.length - 10)}';
    final sign = sha256Hex('$appId$input$salt$curtime$secret');
    final body = Uri(
      queryParameters: {
        'q': q,
        'from': 'auto',
        'to': _youdaoLang(targetLang),
        'appKey': appId,
        'salt': salt,
        'signType': 'v3',
        'curtime': curtime,
        'sign': sign,
      },
    ).query;
    final reply = await _send(
      method: 'POST',
      uri: Uri.parse('https://openapi.youdao.com/api'),
      headers: const {
        HttpHeaders.contentTypeHeader: 'application/x-www-form-urlencoded',
      },
      body: body,
    );
    _requireOk(reply, '有道翻译');
    final data = reply.json;
    if (data is Map) {
      final code = data['errorCode']?.toString() ?? '';
      if (code != '0') {
        throw Exception('有道翻译失败 · 错误码 ${code.isEmpty ? '未知' : code}');
      }
      final list = data['translation'];
      if (list is List && list.isNotEmpty) {
        final out = list.map((e) => e.toString()).join().trim();
        if (out.isNotEmpty) return out;
      }
    }
    throw Exception('有道翻译返回内容为空');
  }

  static Future<String> _translateBaidu({
    required String text,
    required String targetLang,
    required Map<String, String> credentials,
  }) async {
    final appId = (credentials['baidu_app_id'] ?? '').trim();
    final key = (credentials['baidu_app_key'] ?? '').trim();
    if (appId.isEmpty || key.isEmpty) {
      throw Exception('请先在翻译服务设置中填写百度翻译的 App ID 与密钥');
    }
    final q = text;
    final salt = DateTime.now().millisecondsSinceEpoch.toString();
    final sign = md5Hex('$appId$q$salt$key');
    final body = Uri(
      queryParameters: {
        'q': q,
        'from': 'auto',
        'to': _baiduLang(targetLang),
        'appid': appId,
        'salt': salt,
        'sign': sign,
      },
    ).query;
    final reply = await _send(
      method: 'POST',
      uri: Uri.parse('https://fanyi-api.baidu.com/api/trans/vip/translate'),
      headers: const {
        HttpHeaders.contentTypeHeader: 'application/x-www-form-urlencoded',
      },
      body: body,
    );
    _requireOk(reply, '百度翻译');
    final data = reply.json;
    if (data is Map) {
      final code = data['error_code']?.toString();
      if (code != null && code != '0' && code != '52000') {
        final msg = data['error_msg']?.toString() ?? code;
        throw Exception('百度翻译失败 · 错误码 $code · $msg');
      }
      final list = data['trans_result'];
      if (list is List && list.isNotEmpty) {
        final first = list.first;
        if (first is Map && first['dst'] is String) {
          final out = (first['dst'] as String).trim();
          if (out.isNotEmpty) return out;
        }
      }
    }
    throw Exception('百度翻译返回内容为空');
  }

  static String _deeplTarget(String lang) {
    const map = {
      'zh-CN': 'zh-Hans',
      'zh-TW': 'zh-Hant',
      'en': 'en-US',
      'pt': 'pt-BR',
      'no': 'nb',
    };
    const supported = {
      'ar',
      'bg',
      'cs',
      'da',
      'de',
      'el',
      'en-gb',
      'en-us',
      'es',
      'es-419',
      'et',
      'fi',
      'fr',
      'he',
      'hu',
      'id',
      'it',
      'ja',
      'ko',
      'lt',
      'lv',
      'nb',
      'nl',
      'pl',
      'pt-br',
      'pt-pt',
      'ro',
      'ru',
      'sk',
      'sl',
      'sv',
      'tr',
      'uk',
      'vi',
      'zh-hans',
      'zh-hant',
    };
    final target = map[lang] ?? lang.toLowerCase();
    if (!supported.contains(target.toLowerCase())) {
      throw Exception('DeepL 暂不支持该目标语言，请切换其他翻译服务商');
    }
    return target;
  }

  static String _microsoftTarget(String lang) {
    const map = {'zh-CN': 'zh-Hans', 'zh-TW': 'zh-Hant', 'no': 'nb'};
    return map[lang] ?? lang;
  }

  static String _yandexLang(String lang) {
    if (lang == 'zh-CN' || lang == 'zh-TW') return 'zh';
    return lang.split('-').first.toLowerCase();
  }

  static String _sogouTarget(String lang) {
    const map = {'zh-CN': 'zh-CHS', 'zh-TW': 'zh-CHT'};
    return map[lang] ?? lang;
  }

  static String _caiyunTarget(String lang) {
    const map = {'zh-CN': 'zh', 'zh-TW': 'zh', 'en': 'en', 'ja': 'ja'};
    final target = map[lang];
    if (target == null) {
      throw Exception('Lingocloud 暂不支持该目标语言，请切换其他翻译服务商');
    }
    return target;
  }

  static String _youdaoLang(String lang) {
    const map = {'zh-CN': 'zh-CHS', 'zh-TW': 'zh-CHT', 'ja': 'ja', 'ko': 'ko'};
    return map[lang] ?? lang;
  }

  static String _baiduLang(String lang) {
    const map = {
      'zh-CN': 'zh',
      'zh-TW': 'cht',
      'en': 'en',
      'ja': 'jp',
      'ko': 'kor',
      'fr': 'fra',
      'de': 'de',
      'es': 'spa',
      'ru': 'ru',
      'ar': 'ara',
      'pt': 'pt',
      'it': 'it',
      'th': 'th',
      'vi': 'vie',
      'id': 'id',
      'ms': 'may',
      'hi': 'hi',
      'tr': 'tr',
      'nl': 'nl',
      'pl': 'pl',
      'uk': 'uk',
      'no': 'nor',
      'sv': 'swe',
      'da': 'dan',
      'fi': 'fin',
      'cs': 'cs',
      'hu': 'hu',
      'el': 'el',
      'he': 'heb',
      'fa': 'per',
    };
    return map[lang] ?? lang;
  }

  static String _clean(Object e) =>
      e.toString().replaceFirst('Exception: ', '');

  static String _uuidV4() {
    final rnd = math.Random.secure();
    final b = List<int>.generate(16, (_) => rnd.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    String part(int start, int end) => b
        .sublist(start, end)
        .map((e) => e.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${part(0, 4)}-${part(4, 6)}-${part(6, 8)}-'
        '${part(8, 10)}-${part(10, 16)}';
  }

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
    output = output.replaceAllMapped(RegExp(r'https?://[^\s<>()\[\]]+'), (m) {
      final raw = m.group(0)!;
      // 末尾常见标点不吞进去
      final trailing = RegExp(r'[.,;:!?。，；：！？]+$').firstMatch(raw);
      if (trailing == null) return hold(raw);
      final cut = raw.length - trailing.group(0)!.length;
      if (cut <= 0) return hold(raw);
      return '${hold(raw.substring(0, cut))}${trailing.group(0)}';
    });
    return ProtectedText(output, tokens);
  }

  /// 把保护过的占位符还原；容忍翻译服务在占位符两侧插入空白。
  static String restoreFormatting(String translated, List<String> tokens) {
    var out = translated;
    for (var i = 0; i < tokens.length; i++) {
      final pattern = RegExp('NG\\s*TOKEN\\s*$i\\s*END', caseSensitive: false);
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
    final reply = await _send(method: 'GET', uri: uri);
    if (reply.statusCode != 200) {
      throw Exception('翻译服务返回 HTTP ${reply.statusCode}');
    }
    return reply.json;
  }

  static void _requireOk(_HttpReply reply, String service) {
    if (reply.statusCode < 200 || reply.statusCode >= 300) {
      throw Exception('$service 返回 HTTP ${reply.statusCode}');
    }
  }

  static Future<_HttpReply> _send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    String? body,
    Map<String, String>? cookieJar,
    HttpClient? client,
  }) async {
    final ownClient = client == null;
    final http =
        client ??
        (HttpClient()..connectionTimeout = const Duration(seconds: 10));
    try {
      final req = await http
          .openUrl(method, uri)
          .timeout(const Duration(seconds: 12));
      req.headers.set(HttpHeaders.userAgentHeader, _ua);
      req.headers.set(HttpHeaders.acceptHeader, '*/*');
      headers.forEach((k, v) => req.headers.set(k, v));
      if (cookieJar != null && cookieJar.isNotEmpty) {
        req.headers.set(
          HttpHeaders.cookieHeader,
          cookieJar.entries.map((e) => '${e.key}=${e.value}').join('; '),
        );
      }
      if (body != null) {
        final bytes = utf8.encode(body);
        req.headers.set(HttpHeaders.contentLengthHeader, bytes.length);
        req.add(bytes);
      }
      final res = await req.close().timeout(const Duration(seconds: 20));
      final text = await res
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 20));
      if (cookieJar != null) {
        for (final c in res.cookies) {
          cookieJar[c.name] = c.value;
        }
      }
      if (res.statusCode == 429) {
        throw Exception('翻译服务限流 · HTTP 429 · 请稍后重试或切换其他翻译服务商');
      }
      return _HttpReply(res.statusCode, text);
    } on TimeoutException {
      throw Exception('翻译超时，请检查网络或切换其他翻译服务商');
    } on SocketException catch (e) {
      throw Exception('无法连接翻译服务：${e.message}');
    } on HandshakeException catch (_) {
      throw Exception('翻译服务 TLS 握手失败，请检查网络或切换其他翻译服务商');
    } finally {
      if (ownClient) http.close(force: true);
    }
  }
}

class _HttpReply {
  _HttpReply(this.statusCode, this.body);

  final int statusCode;
  final String body;

  dynamic get json {
    try {
      return jsonDecode(body);
    } catch (_) {
      throw Exception('翻译服务返回了无法解析的数据');
    }
  }
}

/// 受保护的文本：占位符替换后的文本 + 原文片段列表。
class ProtectedText {
  const ProtectedText(this.text, this.tokens);
  final String text;
  final List<String> tokens;
}
