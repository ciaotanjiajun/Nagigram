import 'dart:io';

import 'package:flutter/services.dart';

import 'app_version.dart';

/// Telegram 会话列表里展示的设备身份。
class ClientIdentity {
  const ClientIdentity({
    required this.deviceModel,
    required this.systemVersion,
    required this.applicationVersion,
  });

  final String deviceModel;
  final String systemVersion;
  final String applicationVersion;
}

/// 读取当前设备真实型号与系统版本，应用版本统一使用日期版本号。
class DeviceIdentity {
  static const MethodChannel _channel = MethodChannel('nagigram/platform');

  static Future<ClientIdentity> load() async {
    final appVersion = AppVersion.full;
    if (Platform.isAndroid) {
      try {
        final raw = await _channel.invokeMethod<Map<Object?, Object?>>(
          'deviceInfo',
        );
        final model = (raw?['model'] ?? '').toString().trim();
        final system = (raw?['systemVersion'] ?? '').toString().trim();
        if (model.isNotEmpty && system.isNotEmpty) {
          return ClientIdentity(
            deviceModel: model,
            systemVersion: system,
            applicationVersion: appVersion,
          );
        }
      } catch (_) {}
      return ClientIdentity(
        deviceModel: 'Android',
        systemVersion: 'Android',
        applicationVersion: appVersion,
      );
    }
    final hostname = Platform.localHostname.trim();
    final model = hostname.isNotEmpty ? hostname : 'Nagigram Desktop';
    if (Platform.isWindows) {
      return ClientIdentity(
        deviceModel: model,
        systemVersion: _windowsVersion(),
        applicationVersion: appVersion,
      );
    }
    if (Platform.isLinux) {
      return ClientIdentity(
        deviceModel: model,
        systemVersion: _linuxVersion(),
        applicationVersion: appVersion,
      );
    }
    return ClientIdentity(
      deviceModel: model,
      systemVersion: Platform.operatingSystem,
      applicationVersion: appVersion,
    );
  }

  static String _windowsVersion() {
    final raw = Platform.operatingSystemVersion;
    final build = RegExp(r'\b(?:10\.0\.)?(\d{5,})\b').firstMatch(raw);
    if (build != null) {
      final n = int.tryParse(build.group(1) ?? '') ?? 0;
      if (n >= 22000) return 'Windows 11';
      if (n > 0) return 'Windows 10';
    }
    return raw.trim().isEmpty ? 'Windows' : raw.trim();
  }

  static String _linuxVersion() {
    try {
      final osRelease = File('/etc/os-release');
      if (osRelease.existsSync()) {
        for (final line in osRelease.readAsLinesSync()) {
          if (line.startsWith('PRETTY_NAME=')) {
            final value = line
                .substring('PRETTY_NAME='.length)
                .trim()
                .replaceAll(RegExp(r'^"|"$'), '');
            if (value.isNotEmpty) return value;
          }
        }
      }
    } catch (_) {}
    return 'Linux';
  }
}