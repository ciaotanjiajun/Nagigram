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
    this.durationSeconds = 0,
    this.width = 0,
    this.height = 0,
  });

  final String path;
  final String name;
  final int size;
  final String mime;

  /// 视频时长（秒）与宽高；平台选择器能读取元数据时填充，否则为 0。
  final int durationSeconds;
  final int width;
  final int height;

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

/// 打开系统文件选择器。
///
/// [kind] 可为 `image` · `video` · `audio` 或 `file`；取消或平台没有可用
/// 选择器时返回 null。
Future<PickedLocalFile?> pickLocalFile({String kind = 'file'}) async {
  if (Platform.isAndroid) {
    try {
      final raw = await const MethodChannel('nagigram/platform')
          .invokeMethod<Map<Object?, Object?>>('pickFile', {
            'type': kind == 'file' ? 'any' : kind,
          });
      if (raw == null) return null;
      return _pickedLocalFileFromRaw(raw);
    } on MissingPluginException {
      return null;
    }
  }

  String? selected;
  if (Platform.isWindows) {
    selected = await _pickWindows(kind: kind);
  } else if (Platform.isLinux) {
    selected = await _pickLinux(kind: kind);
  }
  if (selected == null) return null;
  return pickedFileFromKnownPath(selected);
}

PickedLocalFile? _pickedLocalFileFromRaw(Map<Object?, Object?> raw) {
  final path = (raw['path'] as String?)?.trim() ?? '';
  if (path.isEmpty) return null;
  final name = (raw['name'] as String?)?.trim();
  final mime = (raw['mime'] as String?)?.trim();
  final size = raw['size'] is num ? (raw['size'] as num).toInt() : 0;
  final durationSeconds = raw['duration'] is num
      ? (raw['duration'] as num).toInt()
      : 0;
  final width = raw['width'] is num ? (raw['width'] as num).toInt() : 0;
  final height = raw['height'] is num ? (raw['height'] as num).toInt() : 0;
  final resolvedName = (name == null || name.isEmpty)
      ? fileNameFromPath(path)
      : name;
  return PickedLocalFile(
    path: path,
    name: resolvedName,
    size: size > 0
        ? size
        : (File(path).existsSync() ? File(path).lengthSync() : 0),
    mime: (mime == null || mime.isEmpty || mime == 'application/octet-stream')
        ? mimeTypeForName(resolvedName)
        : mime,
    durationSeconds: durationSeconds,
    width: width,
    height: height,
  );
}

/// 一次选择多个本地文件（图片或视频相册发送使用）；取消时返回空列表。
Future<List<PickedLocalFile>> pickLocalFiles({String kind = 'file'}) async {
  if (Platform.isAndroid) {
    try {
      final rawList = await const MethodChannel('nagigram/platform')
          .invokeMethod<List<Object?>>('pickFiles', {
            'type': kind == 'file' ? 'any' : kind,
          });
      if (rawList == null || rawList.isEmpty) return const [];
      final out = <PickedLocalFile>[];
      for (final item in rawList) {
        if (item is Map) {
          final file = _pickedLocalFileFromRaw(
            Map<Object?, Object?>.from(item),
          );
          if (file != null) out.add(file);
        }
      }
      return out;
    } on MissingPluginException {
      return const [];
    }
  }
  List<String> paths = const [];
  if (Platform.isWindows) {
    paths = await _pickWindowsMulti(kind: kind) ?? const [];
  } else if (Platform.isLinux) {
    final multi = await _pickLinuxMulti(kind: kind);
    if (multi != null) {
      paths = multi;
    } else {
      final one = await _pickLinux(kind: kind);
      if (one != null) paths = [one];
    }
  }
  final out = <PickedLocalFile>[];
  for (final path in paths) {
    final file = pickedFileFromKnownPath(path);
    if (file != null) out.add(file);
  }
  return out;
}

String _pickerTitle(String kind) {
  switch (kind) {
    case 'image':
      return '选择图片';
    case 'video':
      return '选择视频';
    case 'audio':
      return '选择音频';
    default:
      return '选择文件';
  }
}

String _windowsFilter(String kind) {
  switch (kind) {
    case 'image':
      return '图片 | *.jpg;*.jpeg;*.png;*.gif;*.webp;*.bmp;*.heic';
    case 'video':
      return '视频 | *.mp4;*.mov;*.mkv;*.webm;*.avi;*.m4v';
    case 'audio':
      return '音频 | *.mp3;*.m4a;*.wav;*.ogg;*.opus;*.flac;*.aac';
    default:
      return '所有文件 | *.*';
  }
}

String _linuxFilter(String kind) {
  switch (kind) {
    case 'image':
      return '图片 | *.jpg *.jpeg *.png *.gif *.webp *.bmp *.heic';
    case 'video':
      return '视频 | *.mp4 *.mov *.mkv *.webm *.avi *.m4v';
    case 'audio':
      return '音频 | *.mp3 *.m4a *.wav *.ogg *.opus *.flac *.aac';
    default:
      return '*';
  }
}

Future<String?> _pickWindows({required String kind}) async {
  final title = _pickerTitle(kind);
  final filter = _windowsFilter(kind);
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

Future<List<String>?> _pickWindowsMulti({required String kind}) async {
  final title = '${_pickerTitle(kind)} · 可多选';
  final filter = _windowsFilter(kind);
  final script =
      r'''
Add-Type -AssemblyName System.Windows.Forms
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
$dialog = New-Object System.Windows.Forms.OpenFileDialog
$dialog.Title = '__TITLE__'
$dialog.Multiselect = $true
$dialog.Filter = '__FILTER__'
if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
  [Console]::Out.Write(($dialog.FileNames -join "`n"))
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
    final text = (res.stdout as String).trim();
    if (text.isEmpty) return const [];
    return text
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList(growable: false);
  } catch (_) {
    return const [];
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

/// zenity 多选；返回 null 表示系统没有 zenity，需要回退到 kdialog 单选。
Future<List<String>?> _pickLinuxMulti({required String kind}) async {
  final title = '${_pickerTitle(kind)} · 可多选';
  const sep = '@@NEXT@@';
  final args = <String>[
    '--file-selection',
    '--title=$title',
    '--multiple',
    '--separator=$sep',
  ];
  if (kind != 'file') {
    args.add('--file-filter=${_linuxFilter(kind)}');
  }
  try {
    final res = await Process.run('zenity', args, stdoutEncoding: utf8);
    if (res.exitCode == 0) {
      final text = (res.stdout as String).trim();
      if (text.isEmpty) return const [];
      return text
          .split(sep)
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(growable: false);
    }
    return const [];
  } catch (_) {
    return null;
  }
}

Future<String?> _pickLinux({required String kind}) async {
  final title = _pickerTitle(kind);
  final args = <String>['--file-selection', '--title=$title'];
  if (kind != 'file') {
    args.add('--file-filter=${_linuxFilter(kind)}');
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
    final filter = _linuxFilter(kind);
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
