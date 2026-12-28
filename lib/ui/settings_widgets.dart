import 'package:flutter/material.dart';

import 'touch_feedback.dart';

/// 设置页统一分组卡片：与音乐 App 设置页同款 tonal 卡，标题与列表共用左右 20dp 内边线。
class SettingsGroupCard extends StatelessWidget {
  const SettingsGroupCard({super.key, this.title, required this.children});

  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(12, 16, 12, 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
              child: Text(
                title!,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ...children,
        ],
      ),
    );
  }
}

/// 设置项统一的圆形图标底座：中性底 + 主题色实心图标，参考音乐 App 设置页。
class SettingsIconBox extends StatelessWidget {
  const SettingsIconBox(
    this.icon, {
    super.key,
    this.size = 38,
    this.iconSize,
    this.background,
    this.foreground,
  });

  final IconData icon;
  final double size;
  final double? iconSize;
  final Color? background;
  final Color? foreground;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: background ?? scheme.surfaceContainerHighest,
        shape: BoxShape.circle,
      ),
      child: Icon(
        icon,
        size: iconSize ?? size * 0.5,
        color: foreground ?? scheme.primary,
      ),
    );
  }
}

/// 设置行：圆形图标底座 + 标题 + 右侧值 / 开关 / 箭头。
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
    final fg = enabled
        ? scheme.onSurface
        : scheme.onSurface.withValues(alpha: 0.45);
    final trailingNode = <Widget>[
      if (trailingText != null && trailingText!.isNotEmpty)
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 196),
          child: Text(
            trailingText!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.right,
            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
          ),
        ),
      if (trailing != null) trailing!,
      if (showChevron)
        Padding(
          padding: EdgeInsets.only(
            left: trailing != null || trailingText != null ? 4 : 0,
          ),
          child: Icon(
            Icons.chevron_right_rounded,
            size: 20,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
          ),
        ),
    ];

    Widget? leading;
    if (iconWidget != null && bareIcon) {
      leading = iconWidget;
    } else if (iconWidget != null) {
      leading = Container(
        width: 38,
        height: 38,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withValues(
            alpha: enabled ? 1 : 0.45,
          ),
          shape: BoxShape.circle,
        ),
        child: iconWidget,
      );
    } else if (icon != null) {
      leading = SettingsIconBox(
        icon!,
        background: scheme.surfaceContainerHighest.withValues(
          alpha: enabled ? 1 : 0.45,
        ),
        foreground: enabled
            ? scheme.primary
            : scheme.primary.withValues(alpha: 0.45),
      );
    }

    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
      child: Row(
        children: [
          if (leading != null) ...[leading, const SizedBox(width: 14)],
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
                      fontSize: 13,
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
        enableFeedback: false,
        onTap: TouchFeedback.onTap(enabled ? onTap : null),
        borderRadius: BorderRadius.circular(16),
        child: content,
      ),
    );
  }
}
