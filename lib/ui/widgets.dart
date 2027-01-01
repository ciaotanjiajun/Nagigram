import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'theme.dart';
import 'touch_feedback.dart';

/// 会话/账号头像：有真实头像文件时显示图片，否则按名字取确定性颜色 + 首字母。
class CircleAvatarName extends StatelessWidget {
  const CircleAvatarName({
    super.key,
    required this.name,
    this.size = 48,
    this.imagePath = '',
  });

  final String name;
  final double size;
  final String imagePath;

  @override
  Widget build(BuildContext context) {
    final display = name.trim().isEmpty ? '?' : name.trim();
    final initial = actualFirstRune(display);
    final hasImage = imagePath.isNotEmpty && File(imagePath).existsSync();
    final fallback = Text(
      initial.toUpperCase(),
      style: TextStyle(
        color: Colors.white,
        fontSize: size * 0.4,
        fontWeight: FontWeight.w700,
        height: 1,
      ),
    );
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      clipBehavior: hasImage ? Clip.antiAlias : Clip.none,
      decoration: BoxDecoration(
        color: avatarColorFor(display),
        shape: BoxShape.circle,
      ),
      child: hasImage
          ? Image.file(
              File(imagePath),
              width: size,
              height: size,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (context, error, stack) => fallback,
            )
          : fallback,
    );
  }
}

String actualFirstRune(String s) {
  if (s.isEmpty) return '?';
  return String.fromCharCode(s.runes.first);
}

/// 一级页面统一标题行：标题固定从左上 24 · 18 开始，行高 70，
/// 右侧操作区距屏幕右侧 16，让聊天 · 联系人 · 发现 · 我的保持同一位置。
class AppPageHeader extends StatelessWidget {
  const AppPageHeader({
    super.key,
    required this.title,
    this.trailing = const <Widget>[],
  });

  static const double height = 70;
  static const EdgeInsets padding = EdgeInsets.fromLTRB(24, 18, 16, 10);
  static const TextStyle titleStyle = TextStyle(
    fontSize: 24,
    fontWeight: FontWeight.w800,
  );

  final String title;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: Padding(
        padding: padding,
        child: Row(
          children: [
            Text(title, style: titleStyle),
            const Spacer(),
            ...trailing,
          ],
        ),
      ),
    );
  }
}

/// 设置页 / 隐私页的圆角分组卡片。
class SectionCard extends StatelessWidget {
  const SectionCard({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    required this.child,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 20),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer.withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, size: 20, color: scheme.onPrimaryContainer),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (subtitle != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          subtitle!,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (trailing != null) trailing!,
            ],
          ),
          const SizedBox(height: 16),
          child,
        ],
      ),
    );
  }
}

/// 基于官方 Material [TabBar] 的分段页签。
///
/// 外观仍保持单条胶囊轨道与主题色指示块，但指示器滑动、点击反馈和
/// 无障碍语义全部交给官方组件，不再自绘滑块。
class SlidingTabBar extends StatefulWidget {
  const SlidingTabBar({
    super.key,
    required this.tabs,
    required this.index,
    required this.onChanged,
    this.height = 40,
    this.trackColor,
    this.thumbColor,
  });

  final List<String> tabs;
  final int index;
  final ValueChanged<int> onChanged;
  final double height;
  final Color? trackColor;
  final Color? thumbColor;

  @override
  State<SlidingTabBar> createState() => _SlidingTabBarState();
}

class _SlidingTabBarState extends State<SlidingTabBar>
    with SingleTickerProviderStateMixin {
  TabController? _controller;

  int get _safeIndex =>
      widget.tabs.isEmpty ? 0 : widget.index.clamp(0, widget.tabs.length - 1);

  @override
  void initState() {
    super.initState();
    _createController();
  }

  void _createController() {
    final n = widget.tabs.length;
    if (n == 0) {
      _controller = null;
      return;
    }
    _controller = TabController(
      length: n,
      vsync: this,
      initialIndex: _safeIndex,
      animationDuration: const Duration(milliseconds: 220),
    );
  }

  @override
  void didUpdateWidget(covariant SlidingTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.tabs.length != oldWidget.tabs.length) {
      _controller?.dispose();
      _createController();
      return;
    }
    final controller = _controller;
    if (controller != null && controller.index != _safeIndex) {
      controller.animateTo(_safeIndex);
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (widget.tabs.isEmpty) return const SizedBox.shrink();
    final radius = 14.0;
    const pad = 4.0;
    final tabHeight = widget.height - pad * 2;
    return Container(
      height: widget.height,
      decoration: BoxDecoration(
        color:
            widget.trackColor ??
            scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(pad),
        child: TabBar(
          controller: _controller,
          isScrollable: false,
          labelPadding: const EdgeInsets.symmetric(horizontal: 2),
          dividerColor: Colors.transparent,
          dividerHeight: 0,
          indicatorSize: TabBarIndicatorSize.tab,
          indicatorPadding: EdgeInsets.zero,
          indicatorWeight: 0,
          indicator: BoxDecoration(
            color: widget.thumbColor ?? scheme.primaryContainer,
            borderRadius: BorderRadius.circular(radius - pad),
          ),
          labelColor: scheme.onPrimaryContainer,
          unselectedLabelColor: scheme.onSurfaceVariant,
          labelStyle: const TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
          ),
          unselectedLabelStyle: const TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
          ),
          overlayColor: const WidgetStatePropertyAll(Colors.transparent),
          splashFactory: NoSplash.splashFactory,
          splashBorderRadius: BorderRadius.circular(radius - pad),
          onTap: (i) {
            if (i != _safeIndex) {
              unawaited(TouchFeedback.selection());
              widget.onChanged(i);
            }
          },
          tabs: [
            for (final label in widget.tabs)
              Tab(
                height: tabHeight,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    softWrap: false,
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 让 PageView 的一级页签页在切走之后保持存活，不丢已加载内容与滚动位置。
class KeepAlivePage extends StatefulWidget {
  const KeepAlivePage({super.key, required this.child});

  final Widget child;

  @override
  State<KeepAlivePage> createState() => _KeepAlivePageState();
}

class _KeepAlivePageState extends State<KeepAlivePage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

/// 一级主页页签和页面内部横向切换之间共享的边界快照。
///
/// 子页签自己消费未到边界的横滑；到达首尾后再由外层切换一级页签。
class SwipeEdgeHandle {
  int index = 0;
  int length = 1;
  bool active = false;

  void update({required int index, required int length, bool active = true}) {
    this.index = index;
    this.length = length;
    this.active = active;
  }
}

/// 与 Music 操控逻辑一致的底层横滑监听：不参与滚动手势竞争，只在抬手时
/// 判定水平位移 ≥ 64、且水平明显大于垂直，向左回调 1、向右回调 -1。
class HorizontalSwipeListener extends StatefulWidget {
  const HorizontalSwipeListener({
    super.key,
    required this.child,
    required this.onSwipe,
    this.enabled = true,
    this.onSwipeStart,
    this.ignoreMouse = true,
  });

  final Widget child;

  /// 左滑（下一项）传 1，右滑（上一项）传 -1。
  final ValueChanged<int> onSwipe;
  final bool enabled;

  /// 指针落下时记录当前内部页签边界，抬手时用于判断是否由内部消费。
  final VoidCallback? onSwipeStart;
  final bool ignoreMouse;

  @override
  State<HorizontalSwipeListener> createState() =>
      _HorizontalSwipeListenerState();
}

class _HorizontalSwipeListenerState extends State<HorizontalSwipeListener> {
  int? _pointer;
  Offset? _start;

  void _onPointerDown(PointerDownEvent e) {
    if (!widget.enabled || _pointer != null) return;
    if (widget.ignoreMouse && e.kind == PointerDeviceKind.mouse) return;
    _pointer = e.pointer;
    _start = e.position;
    widget.onSwipeStart?.call();
  }

  void _onPointerUp(PointerUpEvent e) {
    if (e.pointer != _pointer) return;
    _pointer = null;
    final start = _start;
    _start = null;
    if (!widget.enabled || start == null) return;
    final dx = e.position.dx - start.dx;
    final dy = e.position.dy - start.dy;
    if (dx.abs() < 64 || dx.abs() < dy.abs() * 1.5) return;
    widget.onSwipe(dx < 0 ? 1 : -1);
  }

  void _onPointerCancel(PointerCancelEvent e) {
    if (e.pointer != _pointer) return;
    _pointer = null;
    _start = null;
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerCancel,
      child: widget.child,
    );
  }
}

/// 带左侧图标的多行输入框：图标与首行文字同高对齐，不再按整个多行输入框高度居中。
class MultilineIconTextField extends StatelessWidget {
  const MultilineIconTextField({
    super.key,
    required this.controller,
    required this.labelText,
    required this.icon,
    this.minLines = 2,
    this.maxLines = 4,
    this.autofocus = false,
  });

  final TextEditingController controller;
  final String labelText;
  final IconData icon;
  final int minLines;
  final int maxLines;
  final bool autofocus;

  /// 与 InputDecoration 的 prefixIcon 保持相同的横向占位：48 图标区 + 4 间距。
  static const double _contentStart = 52;
  static const double _iconStart = 12;
  static const double _contentTop = 14;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // 图标与输入框首行文字中心对齐：首行顶部等于 contentPadding.top。
    final bodyStyle = theme.textTheme.bodyLarge;
    final lineHeight =
        MediaQuery.textScalerOf(context).scale(bodyStyle?.fontSize ?? 16) *
        (bodyStyle?.height ?? 1.5);
    var iconTop = _contentTop;
    if (lineHeight > 24) {
      iconTop += (lineHeight - 24) / 2;
    }
    return Stack(
      children: [
        TextField(
          controller: controller,
          minLines: minLines,
          maxLines: maxLines,
          autofocus: autofocus,
          decoration: InputDecoration(
            labelText: labelText,
            alignLabelWithHint: true,
            contentPadding: const EdgeInsetsDirectional.only(
              start: _contentStart,
              end: 16,
              top: _contentTop,
              bottom: 14,
            ),
          ),
        ),
        PositionedDirectional(
          start: _iconStart,
          top: iconTop,
          child: IgnorePointer(
            child: Icon(icon, size: 24, color: scheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}

/// 下一阶段功能的占位页（明确标注未实现，避免误导）。
class PlaceholderPage extends StatelessWidget {
  const PlaceholderPage({
    super.key,
    required this.icon,
    required this.title,
    required this.desc,
    required this.bullets,
  });

  final IconData icon;
  final String title;
  final String desc;
  final List<String> bullets;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: const EdgeInsets.all(40),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Icon(icon, size: 32, color: scheme.onPrimaryContainer),
              ),
              const SizedBox(height: 24),
              Row(
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.tertiaryContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '下一阶段',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: scheme.onTertiaryContainer,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                desc,
                style: TextStyle(
                  fontSize: 15,
                  height: 1.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 20),
              for (final b in bullets)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 7),
                        child: Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            color: scheme.primary,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          b,
                          style: const TextStyle(fontSize: 14, height: 1.45),
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 12),
              Text(
                '本页为占位说明：当前 MVP 先打通登录、会话、收发、翻译、广告过滤与隐私检测。',
                style: TextStyle(
                  fontSize: 12.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
