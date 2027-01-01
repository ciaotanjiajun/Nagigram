import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// 桌面宿主能力：托盘、关闭驻留、系统通知与未读提示。
///
/// Windows 与 Linux 的 runner 各自实现同名 MethodChannel：
/// 主机 → Dart 的方法只有 `notificationClicked`（参数 `{chatId}`）。
class DesktopHost {
  DesktopHost._();

  static final DesktopHost instance = DesktopHost._();

  static const MethodChannel _channel = MethodChannel('nagigram/desktop_host');

  static bool get isDesktop => Platform.isWindows || Platform.isLinux;

  bool _initialized = false;
  void Function(int chatId)? _onOpenChat;
  int? _pendingChatId;
  int _unread = 0;
  bool _closeToTray = true;

  Future<void> init({required void Function(int chatId) onOpenChat}) async {
    _onOpenChat = onOpenChat;
    if (!isDesktop) return;
    if (!_initialized) {
      _initialized = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'notificationClicked') {
          final args = call.arguments;
          final id = args is Map ? args['chatId'] : args;
          if (id is num && id.toInt() != 0) {
            _deliverChat(id.toInt());
          }
        }
        return null;
      });
    }
    await setCloseToTray(_closeToTray);
    unawaited(setUnreadCount(_unread));
    final pending = _pendingChatId;
    if (pending != null) _deliverChat(pending);
  }

  void _deliverChat(int chatId) {
    final handler = _onOpenChat;
    if (handler == null) {
      _pendingChatId = chatId;
      return;
    }
    _pendingChatId = null;
    handler(chatId);
  }

  Future<void> setCloseToTray(bool value) async {
    _closeToTray = value;
    if (!isDesktop) return;
    try {
      await _channel.invokeMethod('configure', <String, dynamic>{
        'closeToTray': value,
      });
    } on MissingPluginException {
      // 旧版宿主或测试环境没有该通道，忽略即可。
    } on PlatformException {
      // 宿主暂不可用时下次配置会再同步。
    }
  }

  Future<void> setUnreadCount(int count) async {
    final next = count < 0 ? 0 : count;
    if (next == _unread) return;
    _unread = next;
    if (!isDesktop) return;
    try {
      await _channel.invokeMethod('setUnreadCount', next);
    } on MissingPluginException {
      // 桌面宿主未提供托盘提示时静默跳过。
    } on PlatformException {
      // 忽略瞬时失败，后续未读变化会继续同步。
    }
  }

  Future<void> showNotification({
    required int chatId,
    required String title,
    required String body,
    String avatarPath = '',
  }) async {
    if (!isDesktop) return;
    try {
      await _channel.invokeMethod('showNotification', <String, dynamic>{
        'chatId': chatId,
        'title': title,
        'body': body,
        'avatarPath': avatarPath,
      });
    } on MissingPluginException {
      // 旧版宿主没有系统通知能力。
    } on PlatformException {
      // 通知服务不可用时不影响消息接收。
    }
  }

  Future<void> showWindow() async {
    if (!isDesktop) return;
    try {
      await _channel.invokeMethod('showWindow');
    } on MissingPluginException {
      // ignore
    } on PlatformException {
      // ignore
    }
  }
}
