import 'dart:io';

import 'package:flutter/services.dart';

import 'local_file_picker.dart';

/// 会话语音录制：Android 通过原生 MediaRecorder 录制 M4A，其他平台不支持录音。
///
/// 桌面端在聊天附件菜单选择「发送语音」时改为选择本地音频文件并以语音消息发送。
class VoiceRecorder {
  static const MethodChannel _channel = MethodChannel('nagigram/platform');

  static bool get isRecordingSupported => Platform.isAndroid;

  static Future<void> start() async {
    if (!isRecordingSupported) {
      throw const VoiceRecorderException('当前平台不支持录音');
    }
    try {
      final ok = await _channel.invokeMethod<bool>('startVoiceRecord');
      if (ok != true) {
        throw const VoiceRecorderException('无法开始录音');
      }
    } on PlatformException catch (e) {
      throw VoiceRecorderException(
        (e.message ?? '').trim().isEmpty ? '无法开始录音' : e.message!.trim(),
      );
    } on MissingPluginException {
      throw const VoiceRecorderException('当前设备不支持录音');
    }
  }

  static Future<PickedLocalFile> stop() async {
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>(
        'stopVoiceRecord',
      );
      if (raw == null) {
        throw const VoiceRecorderException('录音文件生成失败');
      }
      final path = (raw['path'] as String?)?.trim() ?? '';
      if (path.isEmpty) {
        throw const VoiceRecorderException('录音文件生成失败');
      }
      final name = (raw['name'] as String?)?.trim().isNotEmpty == true
          ? (raw['name'] as String).trim()
          : fileNameFromPath(path);
      final size = raw['size'] is num ? (raw['size'] as num).toInt() : 0;
      final duration = raw['duration'] is num
          ? (raw['duration'] as num).toInt()
          : 0;
      final mime = (raw['mime'] as String?)?.trim();
      return PickedLocalFile(
        path: path,
        name: name,
        size: size > 0
            ? size
            : (File(path).existsSync() ? File(path).lengthSync() : 0),
        mime: (mime == null || mime.isEmpty) ? 'audio/mp4' : mime,
        durationSeconds: duration > 0 ? duration : 1,
      );
    } on PlatformException catch (e) {
      throw VoiceRecorderException(
        (e.message ?? '').trim().isEmpty ? '录音失败' : e.message!.trim(),
      );
    } on MissingPluginException {
      throw const VoiceRecorderException('当前设备不支持录音');
    }
  }

  static Future<void> cancel() async {
    if (!isRecordingSupported) return;
    try {
      await _channel.invokeMethod<bool>('cancelVoiceRecord');
    } catch (_) {
      // 取消录音失败不打断界面返回。
    }
  }
}

class VoiceRecorderException implements Exception {
  const VoiceRecorderException(this.message);

  final String message;

  @override
  String toString() => message;
}
