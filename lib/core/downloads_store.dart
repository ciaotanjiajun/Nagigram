import 'dart:io';

import 'package:flutter/services.dart';

/// 把下载完成的媒体另存到系统下载目录下的 Telegram 官方目录名「Telegram Desktop」，
/// 文件名保持 Telegram 原始文件名；Android 通过 MediaStore 写入公共下载目录，
/// Windows / Linux 直接写入当前用户的 Downloads/Telegram Desktop。
class DownloadsStore {
  DownloadsStore._();

  static const String folderName = 'Telegram Desktop';

  static const MethodChannel _channel = MethodChannel('nagigram/platform');
  static final Set<String> _exported = <String>{};

  static String sanitizeName(String raw) {
    var name = raw.trim().replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
    if (name.isEmpty || name == '.' || name == '..') return '';
    return name;
  }

  static String fallbackName({required String id, required String extension}) {
    final ext = extension.trim().isEmpty ? '' : (extension.startsWith('.') ? extension : '.$extension');
    return '${id.trim().isEmpty ? 'tg_media' : id.trim()}$ext';
  }

  static Future<String> exportFile({
    required String sourcePath,
    required String originalName,
  }) async {
    if (sourcePath.isEmpty) return '';
    final source = File(sourcePath);
    if (!await source.exists()) return '';
    final name = sanitizeName(originalName).isEmpty
        ? fallbackName(id: 'tg_${DateTime.now().millisecondsSinceEpoch}', extension: '')
        : sanitizeName(originalName);
    final key = '$sourcePath|$name';
    if (!_exported.add(key)) return '';
    try {
      if (Platform.isAndroid) {
        final saved = await _channel.invokeMethod<String>('saveToDownloads', {
          'path': sourcePath,
          'name': name,
        });
        return saved ?? '';
      }
      final dir = Directory('${_systemDownloadsRoot()}${Platform.pathSeparator}$folderName');
      await dir.create(recursive: true);
      var dest = File('${dir.path}${Platform.pathSeparator}$name');
      if (await dest.exists()) {
        final dot = name.lastIndexOf('.');
        final base = dot > 0 ? name.substring(0, dot) : name;
        final ext = dot > 0 ? name.substring(dot) : '';
        var i = 1;
        while (await dest.exists()) {
          dest = File('${dir.path}${Platform.pathSeparator}${base}_$i$ext');
          i++;
        }
      }
      await source.copy(dest.path);
      return dest.path;
    } catch (_) {
      _exported.remove(key);
      return '';
    }
  }

  static String _systemDownloadsRoot() {
    final env = Platform.environment;
    if (Platform.isWindows) {
      final profile = env['USERPROFILE'] ?? env['HOMEDRIVE']?.toString() ?? '';
      if (profile.isNotEmpty) return '$profile${Platform.pathSeparator}Downloads';
      return '${Directory.current.path}${Platform.pathSeparator}Downloads';
    }
    final home = env['HOME'] ?? '';
    if (home.isNotEmpty) return '$home/Downloads';
    return '${Directory.current.path}/Downloads';
  }
}