import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 网页正文抓取结果。
class WebArticle {
  const WebArticle({
    required this.url,
    required this.title,
    required this.siteName,
    required this.text,
    this.truncated = false,
  });

  final String url;
  final String title;
  final String siteName;
  final String text;
  final bool truncated;
}

class WebPageException implements Exception {
  const WebPageException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 规范化用户输入的网页地址，只接受 http 与 https。
String normalizeWebUrl(String input) {
  var value = input.trim();
  if (value.isEmpty) {
    throw const WebPageException('请输入网页链接');
  }
  if (!value.contains('://')) value = 'https://$value';
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.host.isEmpty ||
      (uri.scheme != 'http' && uri.scheme != 'https')) {
    throw const WebPageException('仅支持 http 或 https 网页链接');
  }
  return uri.toString();
}

/// 抓取网页并提取标题、站点名与可读正文。
///
/// 只读取 HTML 前 2 MB，优先抽取 `<article>` / `<main>`，没有时回退 `<body>`。
/// 正文按 [maxChars] 截断，避免超长页面一次翻译过于耗时。
Future<WebArticle> fetchWebArticle(
  String input, {
  HttpClient? client,
  int maxChars = 8000,
  Duration timeout = const Duration(seconds: 15),
}) async {
  final normalized = normalizeWebUrl(input);
  final uri = Uri.parse(normalized);
  final http = client ?? HttpClient();
  http.connectionTimeout = timeout;
  try {
    final request = await http.getUrl(uri).timeout(timeout);
    request.headers.set(
      HttpHeaders.userAgentHeader,
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
    );
    request.headers.set(
      HttpHeaders.acceptHeader,
      'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
    );
    request.headers.set(
      HttpHeaders.acceptLanguageHeader,
      'zh-CN,zh;q=0.9,en;q=0.8',
    );
    final response = await request.close().timeout(timeout);
    if (response.statusCode < 200 || response.statusCode >= 400) {
      await response.drain<void>().catchError((_) {});
      throw WebPageException('网页返回 HTTP ${response.statusCode}');
    }
    final contentType = response.headers.contentType;
    if (contentType != null &&
        contentType.mimeType.toLowerCase().isNotEmpty &&
        !contentType.mimeType.toLowerCase().contains('html') &&
        !contentType.mimeType.toLowerCase().contains('text')) {
      await response.drain<void>().catchError((_) {});
      throw WebPageException('该链接不是网页正文：${contentType.mimeType}');
    }
    const maxBytes = 2 * 1024 * 1024;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(timeout)) {
      if (builder.length >= maxBytes) continue;
      final remain = maxBytes - builder.length;
      if (chunk.length <= remain) {
        builder.add(chunk);
      } else {
        builder.add(chunk.sublist(0, remain));
      }
    }
    final bytes = builder.takeBytes();
    final html = _decodeHtmlBytes(bytes, contentType?.charset);
    return parseWebArticle(html, url: normalized, maxChars: maxChars);
  } on WebPageException {
    rethrow;
  } on TimeoutException {
    throw const WebPageException('网页读取超时，请检查网络后重试');
  } on SocketException catch (e) {
    throw WebPageException('无法连接网页：${e.message}');
  } on HandshakeException catch (e) {
    throw WebPageException('HTTPS 连接失败：${e.message}');
  } on HttpException catch (e) {
    throw WebPageException('网页请求失败：${e.message}');
  } finally {
    if (client == null) http.close(force: true);
  }
}

String _decodeHtmlBytes(List<int> bytes, String? charset) {
  var name = (charset ?? '').trim().toLowerCase();
  if (name.isEmpty) {
    final head = latin1.decode(
      bytes.length > 2048 ? bytes.sublist(0, 2048) : bytes,
      allowInvalid: true,
    );
    final meta = RegExp(
      r'''charset\s*=\s*["']?\s*([a-zA-Z0-9_-]+)''',
      caseSensitive: false,
    ).firstMatch(head);
    name = (meta?.group(1) ?? '').toLowerCase();
  }
  if (name == 'iso-8859-1' || name == 'latin1' || name == 'latin-1') {
    return latin1.decode(bytes, allowInvalid: true);
  }
  if (name == 'gbk' || name == 'gb2312' || name == 'gb18030') {
    // 零第三方依赖下没有 GBK 解码器，先按 UTF-8 容错读取，至少保留可识别文本。
    return utf8.decode(bytes, allowMalformed: true);
  }
  return utf8.decode(bytes, allowMalformed: true);
}

/// 从 HTML 中提取标题、站点名与正文纯文本。
WebArticle parseWebArticle(
  String html, {
  required String url,
  int maxChars = 8000,
}) {
  final cleaned = html.replaceAll(RegExp(r'<!--[\s\S]*?-->'), ' ');
  final titleTag = RegExp(
    r'<title\b[^>]*>([\s\S]*?)</title>',
    caseSensitive: false,
  ).firstMatch(cleaned);
  final ogTitle = _metaContent(cleaned, 'og:title');
  final host = Uri.tryParse(url)?.host ?? '';
  final title = _cleanInline(
    _decodeHtmlEntities(
      (ogTitle.isNotEmpty ? ogTitle : (titleTag?.group(1) ?? '')).trim(),
    ),
  );
  final siteName = _cleanInline(
    _decodeHtmlEntities(
      _metaContent(cleaned, 'og:site_name').isNotEmpty
          ? _metaContent(cleaned, 'og:site_name')
          : host,
    ),
  );
  final bodyHtml = cleaned
      .replaceAll(
        RegExp(
          r'<(script|style|noscript|svg|template|canvas)\b[\s\S]*?</\1>',
          caseSensitive: false,
        ),
        ' ',
      )
      .replaceAll(
        RegExp(
          r'<(nav|footer|header|aside|form|iframe)\b[\s\S]*?</\1>',
          caseSensitive: false,
        ),
        ' ',
      );
  final bodyMatch = RegExp(
    r'<body\b[^>]*>([\s\S]*?)</body>',
    caseSensitive: false,
  ).firstMatch(bodyHtml);
  final body = bodyMatch?.group(1) ?? bodyHtml;

  String bestText = '';
  for (final tag in const ['article', 'main']) {
    final matches = RegExp(
      '<$tag\\b[^>]*>([\\s\\S]*?)</$tag>',
      caseSensitive: false,
    ).allMatches(body);
    for (final match in matches) {
      final candidate = _htmlToText(match.group(1) ?? '');
      if (candidate.length > bestText.length) bestText = candidate;
    }
  }
  if (bestText.length < 40) {
    final bodyText = _htmlToText(body);
    if (bodyText.length > bestText.length) bestText = bodyText;
  }
  if (bestText.trim().isEmpty) {
    throw const WebPageException('未能从网页提取正文，可能需要登录或由脚本动态渲染');
  }
  final limited = limitArticleText(bestText, maxChars);
  return WebArticle(
    url: url,
    title: title.isEmpty ? host : title,
    siteName: siteName,
    text: limited.text,
    truncated: limited.truncated,
  );
}

({String text, bool truncated}) limitArticleText(String text, int maxChars) {
  final trimmed = text.trim();
  final limit = maxChars < 200 ? 200 : maxChars;
  if (trimmed.length <= limit) return (text: trimmed, truncated: false);
  var cut = trimmed.substring(0, limit);
  final boundaryWindow = (limit - 500).clamp(0, limit);
  var boundary = cut.lastIndexOf('\n');
  if (boundary < boundaryWindow) {
    boundary = cut.lastIndexOf(RegExp(r'[。！？.!?]\s*'));
  }
  if (boundary >= boundaryWindow) {
    cut = cut.substring(0, boundary + 1);
  }
  return (text: '${cut.trimRight()}…', truncated: true);
}

String _metaContent(String html, String key) {
  final lowerKey = key.toLowerCase();
  final tags = RegExp(r'<meta\b[^>]*>', caseSensitive: false).allMatches(html);
  for (final tag in tags) {
    final raw = tag.group(0) ?? '';
    final property = _attribute(raw, 'property').toLowerCase();
    final name = _attribute(raw, 'name').toLowerCase();
    if (property == lowerKey || name == lowerKey) {
      final content = _attribute(raw, 'content').trim();
      if (content.isNotEmpty) return content;
    }
  }
  return '';
}

String _attribute(String tag, String name) {
  final pattern = RegExp(
    '''$name\\s*=\\s*(?:"([^"]*)"|'([^']*)'|([^\\s>]+))''',
    caseSensitive: false,
  );
  final match = pattern.firstMatch(tag);
  if (match == null) return '';
  return match.group(1) ?? match.group(2) ?? match.group(3) ?? '';
}

String _htmlToText(String html) {
  final withBreaks = html
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(
        RegExp(
          r'</?(?:p|div|section|article|main|li|ul|ol|h[1-6]|tr|table|blockquote|pre|figure|figcaption)\b[^>]*>',
          caseSensitive: false,
        ),
        '\n',
      )
      .replaceAll(RegExp(r'<[^>]+>'), ' ');
  final decoded = _decodeHtmlEntities(withBreaks);
  final lines = <String>[];
  for (final rawLine in decoded.split('\n')) {
    final line = _cleanInline(rawLine);
    if (line.isEmpty) continue;
    if (lines.isNotEmpty && lines.last == line) continue;
    lines.add(line);
  }
  return lines.join('\n\n');
}

String _cleanInline(String value) => value
    .replaceAll('\u00a0', ' ')
    .replaceAll(RegExp(r'[ \t\f\v]+'), ' ')
    .trim();

String _decodeHtmlEntities(String input) {
  const named = <String, String>{
    'nbsp': ' ',
    'amp': '&',
    'lt': '<',
    'gt': '>',
    'quot': '"',
    'apos': "'",
    'mdash': '—',
    'ndash': '–',
    'hellip': '…',
    'middot': '·',
    'laquo': '«',
    'raquo': '»',
    'lsquo': '‘',
    'rsquo': '’',
    'ldquo': '“',
    'rdquo': '”',
    'copy': '©',
  };
  return input.replaceAllMapped(RegExp(r'&(#x?[0-9a-fA-F]+|[a-zA-Z]+);'), (
    match,
  ) {
    final body = match.group(1) ?? '';
    if (body.startsWith('#x') || body.startsWith('#X')) {
      final value = int.tryParse(body.substring(2), radix: 16);
      if (value != null && value > 0 && value <= 0x10ffff) {
        return String.fromCharCode(value);
      }
    } else if (body.startsWith('#')) {
      final value = int.tryParse(body.substring(1));
      if (value != null && value > 0 && value <= 0x10ffff) {
        return String.fromCharCode(value);
      }
    } else {
      final value = named[body.toLowerCase()];
      if (value != null) return value;
    }
    return match.group(0) ?? '';
  });
}
