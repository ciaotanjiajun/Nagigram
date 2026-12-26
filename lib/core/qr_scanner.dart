import 'dart:io';

import 'package:flutter/services.dart';

/// 调用系统相机扫描二维码（当前仅 Android 原生实现；桌面端返回 null 走粘贴链接）。
class QrScanner {
  static const MethodChannel _channel = MethodChannel('nagigram/platform');

  static bool get cameraSupported => Platform.isAndroid;

  static Future<String?> scan() async {
    if (!Platform.isAndroid) return null;
    try {
      final result = await _channel.invokeMethod<String>('scanQr');
      final text = result?.trim() ?? '';
      return text.isEmpty ? null : text;
    } catch (_) {
      return null;
    }
  }
}