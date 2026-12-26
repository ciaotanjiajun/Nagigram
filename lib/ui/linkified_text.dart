import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../core/link_text.dart';
import '../core/update_checker.dart';

typedef ExternalLinkOpener = Future<bool> Function(String url);

/// 支持点击链接的正文文本：消息正文、媒体说明文字、频道帖子正文共用。
class LinkifiedText extends StatefulWidget {
  const LinkifiedText(
    this.text, {
    super.key,
    this.style,
    this.links = const [],
    this.maxLines,
    this.overflow,
    this.opener,
  });

  final String text;
  final TextStyle? style;

  /// 来自消息文本实体的链接；为空时自动识别正文里的网址。
  final List<TextLink> links;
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
    if (!isAllowedExternalUrl(url)) return;
    final opener = widget.opener ?? openExternalUrl;
    await opener(url);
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
      spans.add(TextSpan(
        text: widget.text.substring(link.start, link.end),
        style: linkStyle,
        recognizer: recognizer,
        mouseCursor: SystemMouseCursors.click,
      ));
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