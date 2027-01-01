import 'package:flutter/services.dart';

/// 应用锁的平台生物识别桥接：Android 使用系统锁屏凭据确认，其余平台返回不支持。
class AppLockPlatform {
  static const MethodChannel _channel = MethodChannel('nagigram/platform');

  static Future<bool> isBiometricAvailable() async {
    try {
      final ok = await _channel.invokeMethod<bool>('isBiometricAvailable');
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> authenticate(String reason) async {
    try {
      final ok = await _channel.invokeMethod<bool>('authenticateBiometric', {
        'reason': reason,
      });
      return ok == true;
    } catch (_) {
      return false;
    }
  }
}
