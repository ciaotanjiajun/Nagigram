/// 消息正文里的可点击链接：解析 TDLib formattedText 的实体，并为纯文本自动识别网址。
library;

class TextLink {
  const TextLink({
    required this.start,
    required this.end,
    required this.url,
    required this.label,
  });

  /// 在展示文本里的 UTF-16 下标范围，[end] 不含。
  final int start;
  final int end;
  final String url;
  final String label;
}

class FormattedTextContent {
  const FormattedTextContent({required this.text, this.links = const []});

  final String text;
  final List<TextLink> links;
}

const Set<String> _allowedSchemes = {'http', 'https', 'tg', 'mailto'};

/// 只允许外链协议，拒绝 javascript:、file: 等。
bool isAllowedExternalUrl(String url) {
  final trimmed = url.trim();
  if (trimmed.isEmpty) return false;
  final uri = Uri.tryParse(trimmed);
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  if (!_allowedSchemes.contains(scheme)) return false;
  if (scheme == 'http' || scheme == 'https') return uri.host.isNotEmpty;
  if (scheme == 'mailto') return uri.path.isNotEmpty;
  return true;
}

/// 解析 TDLib 的 formattedText 对象：{text, entities}。
/// 文本会按旧逻辑 trim，并把实体范围同步平移到 trim 后的文本上。
FormattedTextContent parseFormattedText(dynamic raw, {bool trim = true}) {
  var full = '';
  final found = <TextLink>[];
  if (raw is String) {
    full = raw;
  } else if (raw is Map) {
    full = (raw['text'] as String?) ?? '';
    final entities = raw['entities'];
    if (entities is List) {
      for (final item in entities) {
        if (item is! Map) continue;
        final typeRaw = item['type'];
        if (typeRaw is! Map) continue;
        final type = typeRaw['@type'];
        final offset = item['offset'];
        final length = item['length'];
        if (type is! String || offset is! num || length is! num) continue;
        final start = offset.toInt();
        final len = length.toInt();
        if (start < 0 || len <= 0 || start + len > full.length) continue;
        final label = full.substring(start, start + len);
        String? url;
        switch (type) {
          case 'textEntityTypeTextUrl':
            final hidden = typeRaw['url'];
            if (hidden is String) url = hidden.trim();
            break;
          case 'textEntityTypeUrl':
            url = _normalizeUrl(label);
            break;
          case 'textEntityTypeEmailAddress':
            url = label.contains('@') ? 'mailto:$label' : null;
            break;
          case 'textEntityTypeMention':
            if (label.startsWith('@') && label.length > 1) {
              url = 'https://t.me/${label.substring(1)}';
            }
            break;
          case 'textEntityTypeHashtag':
            if (label.startsWith('#') && label.length > 1) {
              url = _hashtagUrl(label.substring(1));
            }
            break;
          default:
            break;
        }
        if (url == null || url.isEmpty || !isAllowedExternalUrl(url)) continue;
        found.add(TextLink(start: start, end: start + len, url: url, label: label));
      }
    }
  }

  final text = trim ? full.trim() : full;
  if (text.isEmpty) return const FormattedTextContent(text: '');
  final lead = trim ? full.indexOf(text) : 0;
  final adjusted = <TextLink>[];
  for (final link in found) {
    final start = link.start - lead;
    final end = link.end - lead;
    if (start < 0 || end > text.length || end <= start) continue;
    adjusted.add(TextLink(
      start: start,
      end: end,
      url: link.url,
      label: text.substring(start, end),
    ));
  }
  adjusted.sort((a, b) => a.start.compareTo(b.start));
  return FormattedTextContent(text: text, links: _dropOverlaps(adjusted));
}

/// 话题标签统一编码为应用内协议，由展示方决定是筛选收藏还是执行搜索。
String hashtagUrl(String tag) {
  final cleaned = tag.startsWith('#') ? tag.substring(1) : tag;
  return _hashtagUrl(cleaned);
}

String _hashtagUrl(String tag) => 'tg://hashtag?tag=${Uri.encodeQueryComponent(tag)}';

/// 从话题链接里取回话题名（不含 #），不是话题链接时返回空字符串。
String hashtagFromUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || uri.scheme.toLowerCase() != 'tg' || uri.host.toLowerCase() != 'hashtag') return '';
  final raw = uri.queryParameters['tag'] ?? '';
  return raw.trim().replaceFirst(RegExp(r'^#+'), '');
}

/// 自动识别纯文本里的网址、邮箱与 www 链接。
List<TextLink> findAutoLinks(String text) {
  if (text.isEmpty) return const [];
  final out = <TextLink>[];
  for (final match in _hashtagPattern.allMatches(text)) {
    final raw = match.group(0) ?? '';
    if (raw.length <= 1) continue;
    final start = match.start;
    if (start > 0 && !_isHashtagBoundary(text[start - 1])) continue;
    out.add(TextLink(
      start: start,
      end: start + raw.length,
      url: _hashtagUrl(raw.substring(1)),
      label: raw,
    ));
  }
  for (final match in _autoLinkPattern.allMatches(text)) {
    final raw = match.group(0) ?? '';
    if (raw.isEmpty) continue;
    final start = match.start;
    final lower = raw.toLowerCase();
    final explicit = lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.startsWith('tg://') ||
        lower.startsWith('mailto:') ||
        lower.startsWith('www.');
    if (!explicit && start > 0) {
      final prev = text[start - 1];
      if (prev == '@' || prev == '/' || prev == '.' || _isAsciiWord(prev)) continue;
    }
    final trimmed = _trimTrailing(raw);
    if (trimmed.isEmpty) continue;
    final url = _normalizeUrl(trimmed);
    if (!isAllowedExternalUrl(url)) continue;
    out.add(TextLink(
      start: start,
      end: start + trimmed.length,
      url: url,
      label: trimmed,
    ));
  }
  out.sort((a, b) => a.start.compareTo(b.start));
  return _dropOverlaps(out);
}

/// 正文渲染用：优先使用 TDLib 实体（支持隐藏链接、@用户名），并补上实体之外
/// 自动识别到的文本网址，避免同一条消息里既有 @用户名 又有裸链接时漏掉后者。
List<TextLink> resolveLinks(String text, List<TextLink> explicit) {
  final usable = explicit
      .where((l) => l.start >= 0 && l.end <= text.length && l.end > l.start && isAllowedExternalUrl(l.url))
      .toList();
  final auto = findAutoLinks(text);
  if (usable.isEmpty) return auto;
  usable.sort((a, b) => a.start.compareTo(b.start));
  final merged = _dropOverlaps(usable);
  for (final link in auto) {
    final overlaps = merged.any((m) => link.start < m.end && m.start < link.end);
    if (!overlaps) merged.add(link);
  }
  merged.sort((a, b) => a.start.compareTo(b.start));
  return _dropOverlaps(merged);
}

List<TextLink> _dropOverlaps(List<TextLink> sorted) {
  final out = <TextLink>[];
  var cursor = 0;
  for (final link in sorted) {
    if (link.start < cursor) continue;
    out.add(link);
    cursor = link.end;
  }
  return out;
}

String _normalizeUrl(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return '';
  final lower = text.toLowerCase();
  if (lower.startsWith('http://') ||
      lower.startsWith('https://') ||
      lower.startsWith('tg://') ||
      lower.startsWith('mailto:')) {
    return text;
  }
  if (RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(text)) return 'mailto:$text';
  if (lower.startsWith('www.') || _looksLikeDomain(text)) return 'https://$text';
  if (text.startsWith('@') && text.length >= 6) return 'https://t.me/${text.substring(1)}';
  return text;
}

bool _looksLikeDomain(String value) {
  final slash = value.indexOf('/');
  final host = slash >= 0 ? value.substring(0, slash) : value;
  return host.contains('.') && !host.startsWith('.') && !host.endsWith('.');
}

bool _isAsciiWord(String ch) {
  final c = ch.codeUnitAt(0);
  return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95;
}

bool _isHashtagBoundary(String ch) {
  if (ch.trim().isEmpty) return true;
  return '，。；：！？、,.!?;:()（）[]【】{}<>《》「」『』"\''.contains(ch);
}

String _trimTrailing(String raw) {
  var s = raw;
  const simple = '.,;:!?，。；：！？、…”’';
  const pairs = {
    '）': '（',
    ')': '(',
    '】': '【',
    ']': '[',
    '」': '「',
    '』': '『',
    '》': '《',
    '〉': '〈',
    '}': '{',
  };
  while (s.isNotEmpty) {
    final last = s[s.length - 1];
    if (simple.contains(last)) {
      s = s.substring(0, s.length - 1);
      continue;
    }
    final open = pairs[last];
    if (open != null) {
      final closeCount = _countChar(s, last);
      final openCount = _countChar(s, open);
      if (closeCount > openCount) {
        s = s.substring(0, s.length - 1);
        continue;
      }
    }
    break;
  }
  return s;
}

int _countChar(String text, String ch) {
  var count = 0;
  for (var i = 0; i < text.length; i++) {
    if (text[i] == ch) count++;
  }
  return count;
}

const String _urlStop = r'''[^\s<>"'，。；：！？）】」』》〉]+''';

final RegExp _hashtagPattern = RegExp(r'#[^\s#，。；：！？,.!?;:()（）\[\]【】{}<>《》「」『』]+');

final RegExp _autoLinkPattern = RegExp(
  '(?:'
  r'[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+'
  '|'
  r'@[A-Za-z][A-Za-z0-9_]{4,31}'
  '|'
  '(?:https?://|tg://|mailto:)$_urlStop'
  '|'
  'www\\.$_urlStop'
  '|'
  r'\b(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+'
  r'(?:com|org|net|io|me|cn|dev|app|co|info|xyz|top|link|site|tv|ru|de|uk|fr|jp|kr|edu|gov|gg|so|to|ly|be|ch|cc|ai|tech|online|store|shop|club|pro|vip|wiki|news|live|life|world|today|space|website|fun|ink|icu|work|art|design|blog|page|cloud|host)'
  '(?:/[^\\s<>"\'，。；：！？）】」』》〉]*)?'
  ')',
  caseSensitive: false,
);