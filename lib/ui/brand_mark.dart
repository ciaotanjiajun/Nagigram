import 'package:flutter/material.dart';

/// 应用内品牌标识：圆角容器 + 主题动态着色的官方纸飞机。
///
/// 几何与母版一致，圆角为边长的 22.65%。不再直接展示带固定浅紫底色的
/// `app_icon.png`，从而在浅色、深色与动态取色下都保持协调，也避免外层再套
/// 一次 `ClipRRect` 把圆角裁小、纸飞机显得偏小。
///
/// 方形使用 [ColorScheme.primaryContainer] 背景与
/// [ColorScheme.onSurfaceVariant] 前景；圆形设置标识与 Music 一致，改用
/// [ColorScheme.surfaceContainerHighest] 中性圆底与 [ColorScheme.primary]
/// 主题色前景，与同页其他设置图标保持同一规格。
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 26, this.circle = false});

  /// 正方形边长（逻辑像素）。
  final double size;

  /// 为 true 时使用正圆形底座（设置页统一要求，和同页其他设置图标形状一致）。
  final bool circle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final background =
        circle ? scheme.surfaceContainerHighest : scheme.primaryContainer;
    final foreground = circle ? scheme.primary : scheme.onSurfaceVariant;
    final borderRadius = circle ? null : BorderRadius.circular(size * 0.2265);
    return Semantics(
      label: 'Nagigram',
      image: true,
      child: SizedBox(
        width: size,
        height: size,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: background,
            borderRadius: borderRadius,
            shape: circle ? BoxShape.circle : BoxShape.rectangle,
          ),
          child: circle
              ? ClipOval(child: _plane(foreground))
              : ClipRRect(borderRadius: borderRadius!, child: _plane(foreground)),
        ),
      ),
    );
  }

  Widget _plane(Color foreground) {
    return ColorFiltered(
      colorFilter: ColorFilter.mode(
        foreground,
        BlendMode.srcIn,
      ),
      child: Image.asset(
        'assets/brand_plane.png',
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
        errorBuilder: (_, __, ___) => Icon(
          Icons.send_rounded,
          size: size * 0.62,
          color: foreground,
        ),
      ),
    );
  }
}