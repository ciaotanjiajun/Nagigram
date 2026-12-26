import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'telegram_link.dart';

/// 应用内 Telegram 链接路由与 Android 外链入口。
///
/// - 应用内点击 t.me / tg://：交由 HomePage 注册的处理器解析并切到对应会话；
/// - Android 外部默认打开：MainActivity 把冷启动链接放到 `takeInitialLink`，
///   运行中通过 `openDeepLink` 推给 Flutter。未登录 / 页面尚未挂载时先暂存，
///   等 HomePage attach 后自动补跳。
class TelegramLinks {
  TelegramLinks._();

  static final TelegramLinks instance = TelegramLinks._();
  static const MethodChannel _channel = MethodChannel('nagigram/platform');

  Future<bool> Function(String url)? _handler;
  String? _pending;
  bool _initialized = false;

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    if (!Platform.isAndroid) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'openDeepLink') {
        final raw = call.arguments;
        if (raw is String && raw.trim().isNotEmpty) {
          unawaited(_handleIncoming(raw));
        }
      }
      return null;
    });
    try {
      final initial = await _channel.invokeMethod<String>('takeInitialLink');
      if (initial != null && initial.trim().isNotEmpty) {
        _pending = initial.trim();
      }
    } catch (_) {
      // 旧版宿主或非 Android 环境没有该通道方法时静默忽略。
    }
  }

  Future<void> _handleIncoming(String url) async {
    if (parseTelegramLinkTarget(url) == null) return;
    final handler = _handler;
    if (handler == null) {
      _pending = url;
      return;
    }
    await handler(url);
  }

  /// HomePage 挂载后接管跳转；若启动前有暂存链接，立即处理一次。
  void attach(Future<bool> Function(String url) handler) {
    _handler = handler;
    final pending = _pending;
    _pending = null;
    if (pending != null) unawaited(handler(pending));
  }

  void detach(Future<bool> Function(String url) handler) {
    if (identical(_handler, handler)) _handler = null;
  }

  /// 应用内点击链接时调用；返回 false 表示不是 Telegram 链接或尚未挂载处理器，
  /// 调用方可以回退到系统浏览器。
  Future<bool> open(String url) async {
    if (parseTelegramLinkTarget(url) == null) return false;
    final handler = _handler;
    if (handler == null) return false;
    return await handler(url);
  }

  /// Android 上打开系统「默认打开」设置页，让用户把 t.me 链接交给 Nagigram。
  /// 其他平台没有该设置页，返回 false。
  Future<bool> openSystemDefaultSettings() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('openLinkSettings') ?? false;
    } catch (_) {
      return false;
    }
  }
}