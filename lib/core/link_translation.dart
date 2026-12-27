/// 翻译时保留消息里的软链：把锚文本替换为占位符交给翻译服务，
/// 译文返回后再把原锚文本放回译文位置并重建可点击链接范围。
library;

import 'link_text.dart';

class ProtectedLinkText {
  const ProtectedLinkText({required this.text, required this.links});

  /// 已经把链接锚文本替换成 `NGLINK<n>END` 占位符的待翻译文本。
  final String text;

  /// 按占位符序号排列的原始链接，用 [restoreLinksInTranslation] 还原。
  final List<TextLink> links;
}

class LinkedTranslation {
  const LinkedTranslation({required this.text, required this.links});

  final String text;
  final List<TextLink> links;
}

final RegExp _linkTokenPattern = RegExp(
  r'NG\s*LINK\s*(\d+)\s*END',
  caseSensitive: false,
);

/// 翻译前保护所有链接锚文本（含 `textEntityTypeTextUrl` 的隐藏软链、
/// 裸网址、@用户名与 #话题），避免翻译服务改写或丢掉锚文本。
ProtectedLinkText protectLinksForTranslation(
  String text,
  List<TextLink> links,
) {
  final resolved = resolveLinks(text, links);
  if (resolved.isEmpty) return ProtectedLinkText(text: text, links: const []);
  final out = StringBuffer();
  final kept = <TextLink>[];
  var cursor = 0;
  for (final link in resolved) {
    if (link.start < cursor ||
        link.start < 0 ||
        link.end > text.length ||
        link.end <= link.start) {
      continue;
    }
    out.write(text.substring(cursor, link.start));
    final index = kept.length;
    kept.add(link);
    out.write('NGLINK${index}END');
    cursor = link.end;
  }
  out.write(text.substring(cursor));
  return ProtectedLinkText(text: out.toString(), links: kept);
}

/// 把译文中的占位符还原为原锚文本，并生成译文坐标系里的链接范围。
/// 如果翻译服务仍然丢掉或打乱了某个占位符，就把该锚文本补在译文末尾并保持可点击，
/// 保证译文正文里始终能找到并点开原链接，而不是另起一个「原文链接」区块。
LinkedTranslation restoreLinksInTranslation(
  String translated,
  List<TextLink> links,
) {
  if (links.isEmpty)
    return LinkedTranslation(text: translated, links: const []);
  final out = StringBuffer();
  final restored = <TextLink>[];
  final seen = <int>{};
  var cursor = 0;
  var outLength = 0;
  for (final match in _linkTokenPattern.allMatches(translated)) {
    if (match.start > cursor) {
      final plain = translated.substring(cursor, match.start);
      out.write(plain);
      outLength += plain.length;
    }
    final index = int.tryParse(match.group(1) ?? '');
    if (index != null && index >= 0 && index < links.length) {
      final source = links[index];
      final label = source.label.isEmpty || source.label.trim().isEmpty
          ? source.url
          : source.label;
      out.write(label);
      restored.add(
        TextLink(
          start: outLength,
          end: outLength + label.length,
          url: source.url,
          label: label,
        ),
      );
      outLength += label.length;
      seen.add(index);
    }
    cursor = match.end;
  }
  if (cursor < translated.length) {
    final tail = translated.substring(cursor);
    out.write(tail);
    outLength += tail.length;
  }
  var text = out.toString();
  for (var i = 0; i < links.length; i++) {
    if (seen.contains(i)) continue;
    final source = links[i];
    final label = source.label.isEmpty || source.label.trim().isEmpty
        ? source.url
        : source.label;
    if (text.isNotEmpty && !text.endsWith(' ') && !text.endsWith('\n')) {
      text += ' ';
      outLength += 1;
    }
    restored.add(
      TextLink(
        start: outLength,
        end: outLength + label.length,
        url: source.url,
        label: label,
      ),
    );
    text += label;
    outLength += label.length;
  }
  restored.sort((a, b) => a.start.compareTo(b.start));
  return LinkedTranslation(text: text, links: _dropOverlaps(restored));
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
