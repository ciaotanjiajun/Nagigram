import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'touch_feedback.dart';

/// 消息操作菜单尺寸与落点：贴着消息或「…」按钮弹出，并自动避开屏幕边缘。
const double messageMenuWidth = 204;
const double messageMenuItemHeight = 48;
const double messageMenuVerticalPadding = 14;

double messageMenuHeight(int itemCount) =>
    itemCount * messageMenuItemHeight + messageMenuVerticalPadding;

/// 菜单与锚点之间留出的间距。
const double messageMenuGap = 6;

/// 计算消息操作菜单落点：
/// - 点「…」按钮时以按钮矩形为锚，菜单右对齐并优先放在按钮上方；
/// - 长按消息时以按压点为锚，菜单水平居中并优先放在手指上方；
/// 空间不够时翻到下方，最后夹在安全边距内。
RelativeRect placeMessageMenu({
  required Size overlaySize,
  Offset? anchor,
  Rect? anchorRect,
  required int itemCount,
  double width = messageMenuWidth,
  double margin = 8,
}) {
  final height = messageMenuHeight(itemCount);
  double left;
  double top;
  if (anchorRect != null) {
    left = anchorRect.right - width;
    if (anchorRect.top - height - messageMenuGap >= margin) {
      top = anchorRect.top - height - messageMenuGap;
    } else {
      top = anchorRect.bottom + messageMenuGap;
    }
  } else {
    final point =
        anchor ?? Offset(overlaySize.width / 2, overlaySize.height / 2);
    left = point.dx - width / 2;
    if (point.dy - height - messageMenuGap - margin >= margin) {
      top = point.dy - height - messageMenuGap - margin;
    } else {
      top = point.dy + messageMenuGap + margin;
    }
  }
  final maxLeft = math.max(margin, overlaySize.width - width - margin);
  left = left.clamp(margin, maxLeft).toDouble();
  final maxTop = math.max(margin, overlaySize.height - height - margin);
  top = top.clamp(margin, maxTop).toDouble();
  return RelativeRect.fromLTRB(
    left,
    top,
    math.max(0, overlaySize.width - left - width),
    math.max(0, overlaySize.height - top - height),
  );
}

/// 一条消息操作菜单项。
class MessageActionItem {
  const MessageActionItem({
    required this.value,
    required this.label,
    required this.icon,
    this.destructive = false,
  });

  final String value;
  final String label;
  final IconData icon;
  final bool destructive;
}

/// 自绘锚定气泡菜单。
///
/// Flutter 3.50 的 [showMenu] 会给每个菜单项分别套一层 [FadeTransition]
/// 并按项错峰淡入，整张卡片看起来是一行一行出现的。这里改为整张卡片
/// 统一淡入和轻微缩放，所有菜单项作为同一张卡片同时出现。
Future<String?> showMessageActionMenu({
  required BuildContext context,
  required Size overlaySize,
  required RelativeRect position,
  required List<MessageActionItem> items,
}) {
  final maxHeight = math.max(96.0, overlaySize.height - 16);
  return showGeneralDialog<String>(
    context: context,
    useRootNavigator: false,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 140),
    transitionBuilder: (_, __, ___, child) => child,
    pageBuilder: (dialogContext, animation, secondaryAnimation) {
      final scheme = Theme.of(dialogContext).colorScheme;
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      final scale = Tween<double>(begin: 0.96, end: 1).animate(curved);
      return Stack(
        children: [
          Positioned(
            left: position.left,
            top: position.top,
            width: messageMenuWidth,
            child: FadeTransition(
              key: const ValueKey('message-action-menu-transition'),
              opacity: curved,
              child: ScaleTransition(
                scale: scale,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxHeight),
                  child: Material(
                    key: const ValueKey('message-action-menu-card'),
                    color: scheme.surfaceContainerHigh,
                    surfaceTintColor: Colors.transparent,
                    shadowColor: scheme.shadow.withValues(alpha: 0.28),
                    elevation: 8,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(
                        vertical: messageMenuVerticalPadding / 2,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final item in items)
                            Semantics(
                              button: true,
                              label: item.label,
                              child: InkWell(
                                key: ValueKey('message-action-${item.value}'),
                                enableFeedback: false,
                                onTap: TouchFeedback.onTap(
                                  () =>
                                      Navigator.of(dialogContext)
                                          .pop(item.value),
                                  haptic: item.destructive
                                      ? TouchHaptic.heavy
                                      : TouchHaptic.selection,
                                ),
                                child: SizedBox(
                                  height: messageMenuItemHeight,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(
                                          item.icon,
                                          size: 20,
                                          color: item.destructive
                                              ? scheme.error
                                              : scheme.primary,
                                        ),
                                        const SizedBox(width: 12),
                                        Text(
                                          item.label,
                                          style: TextStyle(
                                            fontSize: 14.5,
                                            fontWeight: FontWeight.w600,
                                            color: item.destructive
                                                ? scheme.error
                                                : scheme.onSurface,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}
