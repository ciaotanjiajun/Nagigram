import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 触摸反馈强度。桌面端自动 no-op，仅 Android / iOS 发送震动。
///
/// 与 Music 的 `lib/src/ui/touch_feedback.dart` 保持同一套语义：
/// - 页签 · 列表点击用 [selection]；
/// - 长按 · 删除等强反馈用 [heavy]；
/// - 播放等主操作使用 [medium]。
enum TouchHaptic { selection, light, medium, heavy }

/// 全应用统一的触摸反馈入口。
///
/// 系统触感反馈关闭时，Flutter 的 `HapticFeedback` 通道不会产生震动，
/// 这里也不额外申请 VIBRATE 权限绕过系统设置；视觉反馈由 InkWell 提供。
class TouchFeedback {
  TouchFeedback._();

  static bool get enabled =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  static Future<void> fire(TouchHaptic kind) async {
    if (!enabled) return;
    switch (kind) {
      case TouchHaptic.selection:
        await HapticFeedback.selectionClick();
      case TouchHaptic.light:
        await HapticFeedback.lightImpact();
      case TouchHaptic.medium:
        await HapticFeedback.mediumImpact();
      case TouchHaptic.heavy:
        await HapticFeedback.heavyImpact();
    }
  }

  static Future<void> selection() => fire(TouchHaptic.selection);
  static Future<void> light() => fire(TouchHaptic.light);
  static Future<void> medium() => fire(TouchHaptic.medium);
  static Future<void> heavy() => fire(TouchHaptic.heavy);

  /// 普通点击的震动 + 原回调。
  static VoidCallback? onTap(
    VoidCallback? callback, {
    TouchHaptic haptic = TouchHaptic.selection,
  }) {
    if (callback == null) return null;
    return () {
      unawaited(fire(haptic));
      callback();
    };
  }

  /// 带值的开关 / 选择回调。
  static ValueChanged<T>? onChanged<T>(
    ValueChanged<T>? callback, {
    TouchHaptic haptic = TouchHaptic.selection,
  }) {
    if (callback == null) return null;
    return (value) {
      unawaited(fire(haptic));
      callback(value);
    };
  }
}
