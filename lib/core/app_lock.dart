import 'dart:math';

import 'sha256.dart';

/// 应用锁 PIN 的格式校验与本地散列工具。
///
/// 只保存带随机盐的 SHA-256 摘要，不保存 PIN 明文。
const int appLockPinMinLength = 4;
const int appLockPinMaxLength = 6;

bool isValidAppLockPin(String pin) {
  if (pin.length < appLockPinMinLength || pin.length > appLockPinMaxLength) {
    return false;
  }
  for (final code in pin.codeUnits) {
    if (code < 0x30 || code > 0x39) return false;
  }
  return true;
}

String hashAppLockPin(String salt, String pin) {
  return sha256Hex('nagigram-app-lock:$salt:$pin'.codeUnits);
}

String generateAppLockSalt() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  final buffer = StringBuffer();
  for (final b in bytes) {
    buffer.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}
