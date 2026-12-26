import 'package:flutter/material.dart';

/// 设置页分组卡片：圆角大卡片，标题在卡片内左上角（参考音乐 App 设置页）。
class SettingsGroupCard extends StatelessWidget {
  const SettingsGroupCard({
    super.key,
    this.title,
    required this.children,
  });

  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.fromLTRB(10, 12, 10, 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.32)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
              child: Text(
                title!,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ...children,
        ],
      ),
    );
  }
}

/// 设置行：品牌色圆角图标底 + 标题 + 右侧值 / 开关 / 箭头。
class SettingsRow extends StatelessWidget {
  const SettingsRow({
    super.key,
    this.icon,
    this.iconWidget,
    this.bareIcon = false,
    required this.title,
    this.subtitle,
    this.trailing,
    this.trailingText,
    this.onTap,
    this.showChevron = false,
    this.enabled = true,
  });

  final IconData? icon;
  final Widget? iconWidget;
  final bool bareIcon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final String? trailingText;
  final VoidCallback? onTap;
  final bool showChevron;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = enabled ? scheme.onSurface : scheme.onSurface.withValues(alpha: 0.45);
    final trailingNode = <Widget>[
      if (trailingText != null && trailingText!.isNotEmpty)
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 196),
          child: Text(
            trailingText!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.right,
            style: TextStyle(
              fontSize: 13,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      if (trailing != null) trailing!,
      if (showChevron)
        Padding(
          padding: EdgeInsets.only(left: trailing != null || trailingText != null ? 4 : 0),
          child: Icon(
            Icons.chevron_right_rounded,
            size: 21,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
          ),
        ),
    ];

    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      child: Row(
        children: [
          if (icon != null || iconWidget != null) ...[
            if (bareIcon && iconWidget != null)
              iconWidget!
            else
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: scheme.secondaryContainer.withValues(
                    alpha: enabled ? 1 : 0.45,
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: iconWidget ??
                    Icon(
                      icon,
                      size: 20,
                      color: scheme.onSecondaryContainer.withValues(
                        alpha: enabled ? 1 : 0.45,
                      ),
                    ),
              ),
            const SizedBox(width: 14),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
                if (subtitle != null && subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (trailingNode.isNotEmpty) ...[
            const SizedBox(width: 10),
            Row(mainAxisSize: MainAxisSize.min, children: trailingNode),
          ],
        ],
      ),
    );

    if (onTap == null) return content;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(16),
        child: content,
      ),
    );
  }
}