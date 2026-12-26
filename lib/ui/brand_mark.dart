import 'package:flutter/material.dart';

/// 应用内品牌标识：圆角容器 + 主题动态着色的官方纸飞机。
///
/// 几何与母版一致：背景 [ColorScheme.primaryContainer]，前景着色为
/// [ColorScheme.onSurfaceVariant]，圆角为边长的 22.65%。不再直接展示带
/// 固定浅紫底色的 `app_icon.png`，从而在浅色、深色与动态取色下都保持协调，
/// 也避免外层再套一次 `ClipRRect` 把圆角裁小、纸飞机显得偏小。
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 26, this.circle = false});

  /// 正方形边长（逻辑像素）。
  final double size;

  /// 为 true 时使用正圆形底座（设置页统一要求，和同页其他设置图标形状一致）。
  final bool circle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final borderRadius = circle ? null : BorderRadius.circular(size * 0.2265);
    return Semantics(
      label: 'Nagigram',
      image: true,
      child: SizedBox(
        width: size,
        height: size,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: scheme.primaryContainer,
            borderRadius: borderRadius,
            shape: circle ? BoxShape.circle : BoxShape.rectangle,
          ),
          child: circle
              ? ClipOval(child: _plane(scheme))
              : ClipRRect(borderRadius: borderRadius!, child: _plane(scheme)),
        ),
      ),
    );
  }

  Widget _plane(ColorScheme scheme) {
    return ColorFiltered(
      colorFilter: ColorFilter.mode(
        scheme.onSurfaceVariant,
        BlendMode.srcIn,
      ),
      child: Image.asset(
        'assets/brand_plane.png',
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
        errorBuilder: (_, __, ___) => Icon(
          Icons.send_rounded,
          size: size * 0.62,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}