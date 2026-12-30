import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// 当前设备 FCM 推送状态。
class FcmStatus {
  const FcmStatus({
    required this.supported,
    required this.configured,
    required this.permissionGranted,
    required this.notificationsEnabled,
  });

  final bool supported;
  final bool configured;
  final bool permissionGranted;
  final bool notificationsEnabled;

  bool get ready =>
      supported && configured && permissionGranted && notificationsEnabled;

  static const unsupported = FcmStatus(
    supported: false,
    configured: false,
    permissionGranted: false,
    notificationsEnabled: false,
  );
}

/// Android FCM 通道：读取 Token、请求通知权限、接收 Token 刷新与通知点击会话。
class FcmBridge {
  FcmBridge._();

  static final FcmBridge instance = FcmBridge._();
  static const MethodChannel _channel = MethodChannel('nagigram/fcm');

  bool _initialized = false;
  String? _token;
  int? _pendingChatId;
  void Function(String token)? _onToken;
  void Function(int chatId)? _onOpenChat;

  Future<void> init({
    required void Function(String token) onToken,
    required void Function(int chatId) onOpenChat,
  }) async {
    _onToken = onToken;
    _onOpenChat = onOpenChat;
    if (!Platform.isAndroid) return;
    if (!_initialized) {
      _initialized = true;
      _channel.setMethodCallHandler((call) async {
        switch (call.method) {
          case 'fcmTokenChanged':
            final token = call.arguments;
            if (token is String && token.trim().isNotEmpty) {
              _token = token.trim();
              _onToken?.call(_token!);
            }
            break;
          case 'openNotificationChat':
            final raw = call.arguments;
            final id = raw is num ? raw.toInt() : int.tryParse('$raw');
            if (id != null && id != 0) {
              _pendingChatId = id;
              _deliverPendingChat();
            }
            break;
        }
        return null;
      });
    }
    try {
      final chatId = await _channel.invokeMethod<int>(
        'takeInitialNotificationChat',
      );
      if (chatId != null && chatId != 0) {
        _pendingChatId = chatId;
        _deliverPendingChat();
      }
    } catch (_) {
      // 旧宿主没有 FCM 通道时静默忽略。
    }
    final status = await refreshStatus();
    if (status.configured && status.permissionGranted) {
      final token = await fetchToken();
      if (token != null) onToken(token);
    }
  }

  void _deliverPendingChat() {
    final id = _pendingChatId;
    final handler = _onOpenChat;
    if (id == null || handler == null) return;
    _pendingChatId = null;
    handler(id);
  }

  Future<FcmStatus> refreshStatus() async {
    if (!Platform.isAndroid) return FcmStatus.unsupported;
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>(
        'fcmStatus',
      );
      if (raw == null) return FcmStatus.unsupported;
      return FcmStatus(
        supported: true,
        configured: raw['configured'] == true,
        permissionGranted: raw['permissionGranted'] == true,
        notificationsEnabled: raw['notificationsEnabled'] != false,
      );
    } catch (_) {
      return FcmStatus.unsupported;
    }
  }

  Future<bool> requestPermission() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>(
            'requestNotificationPermission',
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<String?> fetchToken() async {
    if (!Platform.isAndroid) return null;
    try {
      final token = await _channel.invokeMethod<String>('getFcmToken');
      if (token != null && token.trim().isNotEmpty) {
        _token = token.trim();
        return _token;
      }
    } catch (_) {
      // 配置缺失或网络异常时返回 null。
    }
    return _token;
  }

  /// 当前设备的 256 字节推送加密密钥，供 registerDevice.secret 使用。
  Future<String?> fetchPushSecret() async {
    if (!Platform.isAndroid) return null;
    try {
      final secret = await _channel.invokeMethod<String>('getPushSecret');
      if (secret != null && secret.trim().length == 512) {
        return secret.trim().toLowerCase();
      }
    } catch (_) {
      // 旧宿主没有该方法时退回明文推送注册。
    }
    return null;
  }

  Future<void> setNotificationsEnabled(bool enabled) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('setNotificationsEnabled', {
        'enabled': enabled,
      });
    } catch (_) {
      // 忽略旧宿主缺失。
    }
  }

  Future<bool> importGoogleServices(String json) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('importGoogleServices', {
            'json': json,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<String?> syncToken() async {
    if (!Platform.isAndroid) return null;
    final status = await refreshStatus();
    if (!status.configured) return null;
    if (!status.permissionGranted) {
      final granted = await requestPermission();
      if (!granted) return null;
    }
    return fetchToken();
  }
}
