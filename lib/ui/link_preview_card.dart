import 'package:flutter/material.dart';

import '../core/models.dart';
import 'linkified_text.dart';

/// 消息附带链接预览（TDLib `link_preview` / 旧版 `web_page`）的可点击卡片。
///
/// 收藏列表用紧凑单行样式；消息气泡与收藏详情用带标题 / 描述的卡片样式。
/// 点击统一走 [openLinkUrl]，Telegram 站内链接会在应用内打开对应频道 / 帖子。
class WebPageLinkCard extends StatelessWidget {
  const WebPageLinkCard({
    super.key,
    required this.message,
    this.foreground,
    this.compact = false,
    this.onTranslate,
  });

  final TgMessage message;
  final Color? foreground;
  final bool compact;

  /// 提供后在链接行显示「翻译网页」按钮，用于抓取外链正文并翻译。
  final VoidCallback? onTranslate;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final url = message.webPageUrl.trim();
    if (url.isEmpty) return const SizedBox.shrink();
    final fg = foreground ?? scheme.onSurface;
    final bodyText = message.translatableText.trim();
    final title = message.webPageTitle.trim();
    final desc = message.webPageDescription.trim();
    final label = message.webPageLabel.trim();
    final showTitle = !compact && title.isNotEmpty && title != bodyText;
    final showDesc = !compact && desc.isNotEmpty && desc != bodyText;
    final linkLabel = label.isEmpty ? url : label;

    if (compact) {
      return InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => openLinkUrl(url),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.link_rounded, size: 15, color: scheme.primary),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  linkLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: scheme.primary,
                    decoration: TextDecoration.underline,
                    decorationColor: scheme.primary.withValues(alpha: 0.5),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Material(
      color: fg.withValues(alpha: 0.06),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => openLinkUrl(url),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(11, 9, 11, 9),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (showTitle)
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: fg,
                  ),
                ),
              if (showDesc) ...[
                if (showTitle) const SizedBox(height: 3),
                Text(
                  desc,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.35,
                    color: fg.withValues(alpha: 0.78),
                  ),
                ),
              ],
              if (showTitle || showDesc) const SizedBox(height: 6),
              Row(
                children: [
                  Icon(Icons.link_rounded, size: 16, color: scheme.primary),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      linkLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: scheme.primary,
                        decoration: TextDecoration.underline,
                        decorationColor: scheme.primary.withValues(alpha: 0.5),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  if (onTranslate != null)
                    IconButton(
                      tooltip: '翻译网页正文',
                      onPressed: onTranslate,
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(
                        minWidth: 30,
                        minHeight: 30,
                      ),
                      padding: EdgeInsets.zero,
                      icon: Icon(
                        Icons.translate_rounded,
                        size: 17,
                        color: scheme.primary,
                      ),
                    ),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: scheme.primary,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
