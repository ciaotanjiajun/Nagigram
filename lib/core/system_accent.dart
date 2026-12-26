import 'dart:io';

import 'package:flutter/services.dart';

/// 系统动态取色：Android 12+ 取系统壁纸莫奈主色，Windows 取系统主题强调色，
/// Linux 取 GNOME 强调色；不可用时返回 null，界面回退到品牌种子色。
Future<Color?>? _cachedAccent;

Future<Color?> loadSystemAccentColor() => _cachedAccent ??= _loadSystemAccentColor();

Future<Color?> _loadSystemAccentColor() async {
  try {
    if (Platform.isAndroid) return await _androidAccentColor();
    if (Platform.isWindows) return await _windowsAccentColor();
    if (Platform.isLinux) return await _linuxAccentColor();
  } catch (_) {}
  return null;
}

Future<Color?> _androidAccentColor() async {
  try {
    final value = await const MethodChannel('nagigram/platform')
        .invokeMethod<int>('systemAccentColor');
    if (value == null) return null;
    final argb = value & 0xFFFFFFFF;
    return Color(argb | 0xFF000000);
  } catch (_) {
    return null;
  }
}

Future<Color?> _windowsAccentColor() async {
  final accent = await _regDword(
    r'HKCU\Software\Microsoft\Windows\DWM',
    'AccentColor',
  );
  if (accent != null) {
    // DWM AccentColor 按 ABGR 存放：低字节为 R。
    final r = accent & 0xFF;
    final g = (accent >> 8) & 0xFF;
    final b = (accent >> 16) & 0xFF;
    return Color.fromARGB(0xFF, r, g, b);
  }
  final highlight = await _regString(r'HKCU\Control Panel\Colors', 'Hilight');
  if (highlight != null) {
    final parts = highlight.trim().split(RegExp(r'\s+'));
    if (parts.length >= 3) {
      final r = int.tryParse(parts[0]);
      final g = int.tryParse(parts[1]);
      final b = int.tryParse(parts[2]);
      if (r != null && g != null && b != null) {
        return Color.fromARGB(0xFF, r.clamp(0, 255), g.clamp(0, 255), b.clamp(0, 255));
      }
    }
  }
  return null;
}

Future<int?> _regDword(String key, String name) async {
  final r = await Process.run('reg', ['query', key, '/v', name]);
  if (r.exitCode != 0) return null;
  final out = r.stdout.toString();
  final m = RegExp('$name\\s+REG_DWORD\\s+0x([0-9A-Fa-f]+)').firstMatch(out);
  if (m == null) return null;
  return int.tryParse(m.group(1)!, radix: 16);
}

Future<String?> _regString(String key, String name) async {
  final r = await Process.run('reg', ['query', key, '/v', name]);
  if (r.exitCode != 0) return null;
  final out = r.stdout.toString();
  final m = RegExp('$name\\s+REG_SZ\\s+([^\\r\\n]+)').firstMatch(out);
  return m?.group(1)?.trim();
}

const Map<String, Color> _gnomeAccents = {
  'blue': Color(0xFF3584E4),
  'teal': Color(0xFF2190A4),
  'green': Color(0xFF3A944A),
  'yellow': Color(0xFFC88800),
  'orange': Color(0xFFED5B00),
  'red': Color(0xFFE62D42),
  'pink': Color(0xFFD56199),
  'purple': Color(0xFF9141AC),
  'slate': Color(0xFF6F8396),
};

Future<Color?> _linuxAccentColor() async {
  try {
    final r = await Process.run('gsettings', [
      'get',
      'org.gnome.desktop.interface',
      'accent-color',
    ]);
    if (r.exitCode != 0) return null;
    final name = r.stdout.toString().trim().replaceAll("'", '').replaceAll('"', '');
    return _gnomeAccents[name];
  } catch (_) {
    return null;
  }
}