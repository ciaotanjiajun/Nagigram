import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// 通过系统文件选择器选中的本地文件。
class PickedLocalFile {
  const PickedLocalFile({
    required this.path,
    required this.name,
    required this.size,
    required this.mime,
  });

  final String path;
  final String name;
  final int size;
  final String mime;

  bool get isImage => mime.startsWith('image/') || looksLikeImageName(name);

  String get readableSize {
    if (size >= 1024 * 1024) {
      return '${(size / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (size >= 1024) return '${(size / 1024).toStringAsFixed(1)} KB';
    return '$size B';
  }
}

String fileNameFromPath(String path) {
  final normalized = path.replaceAll('\\', '/');
  final parts = normalized.split('/');
  return parts.isEmpty ? path : parts.last;
}

bool looksLikeImageName(String name) {
  final lower = name.toLowerCase();
  return lower.endsWith('.jpg') ||
      lower.endsWith('.jpeg') ||
      lower.endsWith('.png') ||
      lower.endsWith('.gif') ||
      lower.endsWith('.webp') ||
      lower.endsWith('.bmp') ||
      lower.endsWith('.heic') ||
      lower.endsWith('.heif');
}

String mimeTypeForName(String name) {
  final lower = name.toLowerCase();
  final dot = lower.lastIndexOf('.');
  final ext = dot >= 0 ? lower.substring(dot + 1) : '';
  switch (ext) {
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg';
    case 'png':
      return 'image/png';
    case 'gif':
      return 'image/gif';
    case 'webp':
      return 'image/webp';
    case 'bmp':
      return 'image/bmp';
    case 'heic':
      return 'image/heic';
    case 'heif':
      return 'image/heif';
    case 'mp4':
      return 'video/mp4';
    case 'mov':
      return 'video/quicktime';
    case 'mp3':
      return 'audio/mpeg';
    case 'm4a':
      return 'audio/mp4';
    case 'wav':
      return 'audio/wav';
    case 'ogg':
    case 'opus':
      return 'audio/ogg';
    case 'pdf':
      return 'application/pdf';
    case 'txt':
      return 'text/plain';
    case 'md':
      return 'text/markdown';
    case 'zip':
      return 'application/zip';
    default:
      return 'application/octet-stream';
  }
}

PickedLocalFile? pickedFileFromKnownPath(String path) {
  if (path.trim().isEmpty) return null;
  final file = File(path);
  if (!file.existsSync()) return null;
  final name = fileNameFromPath(path);
  var size = 0;
  try {
    size = file.lengthSync();
  } catch (_) {
    size = 0;
  }
  return PickedLocalFile(
    path: path,
    name: name,
    size: size,
    mime: mimeTypeForName(name),
  );
}

/// 打开系统文件选择器。取消或平台没有可用选择器时返回 null。
Future<PickedLocalFile?> pickLocalFile({required bool imagesOnly}) async {
  if (Platform.isAndroid) {
    try {
      final raw = await const MethodChannel('nagigram/platform')
          .invokeMethod<Map<Object?, Object?>>('pickFile', {
            'type': imagesOnly ? 'image' : 'any',
          });
      if (raw == null) return null;
      final path = (raw['path'] as String?)?.trim() ?? '';
      final name = (raw['name'] as String?)?.trim();
      final mime = (raw['mime'] as String?)?.trim();
      final size = raw['size'] is num ? (raw['size'] as num).toInt() : 0;
      if (path.isEmpty) return null;
      final resolvedName = (name == null || name.isEmpty)
          ? fileNameFromPath(path)
          : name;
      return PickedLocalFile(
        path: path,
        name: resolvedName,
        size: size > 0
            ? size
            : (File(path).existsSync() ? File(path).lengthSync() : 0),
        mime:
            (mime == null || mime.isEmpty || mime == 'application/octet-stream')
            ? mimeTypeForName(resolvedName)
            : mime,
      );
    } on MissingPluginException {
      return null;
    }
  }

  String? selected;
  if (Platform.isWindows) {
    selected = await _pickWindows(imagesOnly: imagesOnly);
  } else if (Platform.isLinux) {
    selected = await _pickLinux(imagesOnly: imagesOnly);
  }
  if (selected == null) return null;
  return pickedFileFromKnownPath(selected);
}

Future<String?> _pickWindows({required bool imagesOnly}) async {
  final title = imagesOnly ? '选择图片' : '选择文件';
  final filter = imagesOnly
      ? '图片 | *.jpg;*.jpeg;*.png;*.gif;*.webp;*.bmp;*.heic'
      : '所有文件 | *.*';
  final script =
      r'''
Add-Type -AssemblyName System.Windows.Forms
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
$dialog = New-Object System.Windows.Forms.OpenFileDialog
$dialog.Title = '__TITLE__'
$dialog.Multiselect = $false
$dialog.Filter = '__FILTER__'
if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
  [Console]::Out.Write($dialog.FileName)
}
'''
          .replaceAll('__TITLE__', title)
          .replaceAll('__FILTER__', filter);
  final encoded = _utf16LeBase64(script);
  try {
    final res = await Process.run('powershell.exe', [
      '-NoProfile',
      '-STA',
      '-WindowStyle',
      'Hidden',
      '-EncodedCommand',
      encoded,
    ], stdoutEncoding: utf8);
    final path = (res.stdout as String).trim();
    if (path.isEmpty) return null;
    return path;
  } catch (_) {
    return null;
  }
}

String _utf16LeBase64(String text) {
  final units = text.codeUnits;
  final bytes = <int>[];
  for (final unit in units) {
    bytes
      ..add(unit & 0xff)
      ..add((unit >> 8) & 0xff);
  }
  return base64.encode(bytes);
}

Future<String?> _pickLinux({required bool imagesOnly}) async {
  final args = <String>[
    '--file-selection',
    '--title=${imagesOnly ? '选择图片' : '选择文件'}',
  ];
  if (imagesOnly) {
    args.add('--file-filter=图片 | *.jpg *.jpeg *.png *.gif *.webp *.bmp *.heic');
  }
  try {
    final res = await Process.run('zenity', args, stdoutEncoding: utf8);
    if (res.exitCode == 0) {
      final path = (res.stdout as String).trim();
      if (path.isNotEmpty) return path;
    }
    if (res.exitCode != 0) return null;
  } catch (_) {
    // 没有 zenity 时尝试 KDE 的 kdialog。
  }
  try {
    final title = imagesOnly ? '选择图片' : '选择文件';
    final filter = imagesOnly
        ? '图片 | *.jpg *.jpeg *.png *.gif *.webp *.bmp *.heic'
        : '*';
    final res = await Process.run('kdialog', [
      '--title',
      title,
      '--getopenfilename',
      '.',
      filter,
    ], stdoutEncoding: utf8);
    if (res.exitCode == 0) {
      final path = (res.stdout as String).trim();
      if (path.isNotEmpty) return path;
    }
  } catch (_) {
    return null;
  }
  return null;
}
