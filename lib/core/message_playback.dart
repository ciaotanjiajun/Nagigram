import 'dart:io';

import 'media_player.dart';
import 'models.dart';
import 'td_account.dart';

/// 把一条音乐/音频消息转换成应用内播放队列条目。
PlaybackTrack audioPlaybackTrack(
  TdAccount account,
  TgMessage message, {
  String extraSubtitle = '',
}) {
  final subtitleParts = <String>[
    if (message.audioSubtitle.trim().isNotEmpty) message.audioSubtitle.trim(),
    if (extraSubtitle.trim().isNotEmpty) extraSubtitle.trim(),
  ];
  return PlaybackTrack(
    id: 'audio:${message.chatId}:${message.id}',
    title: message.audioLabel,
    subtitle: subtitleParts.join(' · '),
    localPath: message.audioPath,
    duration: Duration(seconds: message.audioDuration),
    chatId: message.chatId,
    messageId: message.id,
    resolvePath: () async {
      await account.downloadAudio(message);
      final path = message.audioPath;
      if (path.isNotEmpty && File(path).existsSync()) return path;
      return null;
    },
    onPrefetch: () => account.prefetchAudio(message),
  );
}

/// 把语音消息转换为应用内播放条目。
PlaybackTrack voicePlaybackTrack(
  TdAccount account,
  TgMessage message, {
  String extraSubtitle = '',
}) {
  final subtitleParts = <String>[
    message.voiceDuration > 0
        ? formatDuration(message.voiceDuration)
        : '语音消息',
    if (extraSubtitle.trim().isNotEmpty) extraSubtitle.trim(),
  ];
  return PlaybackTrack(
    id: 'voice:${message.chatId}:${message.id}',
    title: '语音消息',
    subtitle: subtitleParts.join(' · '),
    localPath: message.voicePath,
    duration: Duration(seconds: message.voiceDuration),
    chatId: message.chatId,
    messageId: message.id,
    resolvePath: () async {
      await account.downloadVoice(message);
      final path = message.voicePath;
      if (path.isNotEmpty && File(path).existsSync()) return path;
      return null;
    },
  );
}

/// 音乐播单页使用的队列构建器。
List<PlaybackTrack> audioPlaybackQueue(
  TdAccount account,
  List<TgMessage> messages, {
  String Function(TgMessage message)? subtitleOf,
}) {
  return [
    for (final m in messages)
      audioPlaybackTrack(
        account,
        m,
        extraSubtitle: subtitleOf?.call(m) ?? '',
      ),
  ];
}