import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../core/link_text.dart';
import '../core/telegram_link.dart';
import '../core/telegram_link_service.dart';
import '../core/update_checker.dart';
import 'hashtag_search_page.dart';

typedef ExternalLinkOpener = Future<bool> Function(String url);

/// 统一打开消息里的链接：Telegram 站内链接优先走应用内会话跳转，
/// 其余地址交给系统浏览器；显式传入 [opener] 时（测试或特殊场景）只走回调。
Future<bool> openLinkUrl(
  String url, {
  ExternalLinkOpener? opener,
  int? hashtagChatId,
}) async {
  final target = url.trim();
  if (!isAllowedExternalUrl(target)) return false;
  if (opener != null) return opener(target);
  final hashtag = hashtagFromUrl(target);
  if (hashtag.isNotEmpty) {
    final opened = await HashtagSearchLauncher.open(
      hashtag,
      chatId: hashtagChatId,
    );
    if (opened) return true;
  }
  if (parseTelegramLinkTarget(target) != null) {
    final handled = await TelegramLinks.instance.open(target);
    if (handled) return true;
  }
  return openExternalUrl(target);
}

/// 支持点击链接的正文文本：消息正文、媒体说明文字、频道帖子正文共用。
class LinkifiedText extends StatefulWidget {
  const LinkifiedText(
    this.text, {
    super.key,
    this.style,
    this.links = const [],
    this.chatId,
    this.maxLines,
    this.overflow,
    this.opener,
  });

  final String text;
  final TextStyle? style;

  /// 来自消息文本实体的链接；为空时自动识别正文里的网址。
  final List<TextLink> links;

  /// 标签点击后用于提供「此聊天」页签的会话 id；与当前展示无关时可为空。
  final int? chatId;
  final int? maxLines;
  final TextOverflow? overflow;
  final ExternalLinkOpener? opener;

  @override
  State<LinkifiedText> createState() => _LinkifiedTextState();
}

class _LinkifiedTextState extends State<LinkifiedText> {
  final List<TapGestureRecognizer> _recognizers = [];

  void _clearRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _clearRecognizers();
    super.dispose();
  }

  Future<void> _open(String url) async {
    await openLinkUrl(url, opener: widget.opener, hashtagChatId: widget.chatId);
  }

  @override
  Widget build(BuildContext context) {
    _clearRecognizers();
    final links = resolveLinks(widget.text, widget.links);
    if (links.isEmpty) {
      return Text(
        widget.text,
        style: widget.style,
        maxLines: widget.maxLines,
        overflow: widget.overflow,
      );
    }

    final scheme = Theme.of(context).colorScheme;
    final base = widget.style ?? DefaultTextStyle.of(context).style;
    final linkStyle = base.copyWith(
      color: scheme.primary,
      fontWeight: FontWeight.w600,
      decoration: TextDecoration.underline,
      decorationColor: scheme.primary.withValues(alpha: 0.5),
      decorationThickness: 1.2,
    );

    final spans = <InlineSpan>[];
    var cursor = 0;
    for (final link in links) {
      if (link.start > cursor) {
        spans.add(TextSpan(text: widget.text.substring(cursor, link.start)));
      }
      final recognizer = TapGestureRecognizer()..onTap = () => _open(link.url);
      _recognizers.add(recognizer);
      spans.add(
        TextSpan(
          text: widget.text.substring(link.start, link.end),
          style: linkStyle,
          recognizer: recognizer,
          mouseCursor: SystemMouseCursors.click,
        ),
      );
      cursor = link.end;
    }
    if (cursor < widget.text.length) {
      spans.add(TextSpan(text: widget.text.substring(cursor)));
    }

    return Text.rich(
      TextSpan(style: widget.style, children: spans),
      maxLines: widget.maxLines,
      overflow: widget.overflow,
    );
  }
}
