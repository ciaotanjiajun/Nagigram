/// 已下载媒体的分类占用统计。
class MediaStorageStats {
  const MediaStorageStats({
    this.videoBytes = 0,
    this.docBytes = 0,
    this.voiceBytes = 0,
    this.audioBytes = 0,
    this.imageBytes = 0,
  });

  final int videoBytes;
  final int docBytes;
  final int voiceBytes;
  final int audioBytes;
  final int imageBytes;
}

/// 从 TDLib `getStorageStatistics` 结果汇总各类媒体占用。
///
/// `by_chat` 中每个会话都带 `by_file_type`；未单独列出的会话由 TDLib 合并到
/// `chat_id == 0` 的记录里，因此直接遍历全部 `by_chat` 即可，不会重复计算。
MediaStorageStats mediaStorageStatsFromTd(Map<String, dynamic> raw) {
  var video = 0;
  var doc = 0;
  var voice = 0;
  var audio = 0;
  var image = 0;
  final chats = raw['by_chat'];
  if (chats is List) {
    for (final chat in chats) {
      if (chat is! Map) continue;
      final types = chat['by_file_type'];
      if (types is! List) continue;
      for (final entry in types) {
        if (entry is! Map) continue;
        final fileType = entry['file_type'];
        final type = fileType is Map
            ? (fileType['@type'] as String? ?? '')
            : (fileType is String ? fileType : '');
        final size = entry['size'] is num ? (entry['size'] as num).toInt() : 0;
        if (size <= 0) continue;
        switch (type) {
          case 'fileTypeVideo':
          case 'fileTypeVideoNote':
          case 'fileTypeVideoStory':
          case 'fileTypeAnimation':
          case 'fileTypeLivePhotoVideo':
          case 'fileTypeSelfDestructingVideo':
          case 'fileTypeSelfDestructingVideoNote':
          case 'fileTypeSelfDestructingLivePhotoVideo':
            video += size;
            break;
          case 'fileTypeDocument':
            doc += size;
            break;
          case 'fileTypeVoiceNote':
          case 'fileTypeSelfDestructingVoiceNote':
            voice += size;
            break;
          case 'fileTypeAudio':
          case 'fileTypeNotificationSound':
            audio += size;
            break;
          case 'fileTypePhoto':
          case 'fileTypePhotoStory':
          case 'fileTypeProfilePhoto':
          case 'fileTypeSticker':
          case 'fileTypeThumbnail':
          case 'fileTypeSecretThumbnail':
          case 'fileTypeSelfDestructingPhoto':
          case 'fileTypeWallpaper':
            image += size;
            break;
        }
      }
    }
  }
  return MediaStorageStats(
    videoBytes: video,
    docBytes: doc,
    voiceBytes: voice,
    audioBytes: audio,
    imageBytes: image,
  );
}

/// 取数据目录下的顶层目录或文件名，用于存储空间明细归类。
String topLevelDirName(String root, String path) {
  var normalizedRoot = root.replaceAll('\\', '/');
  while (normalizedRoot.length > 1 && normalizedRoot.endsWith('/')) {
    normalizedRoot = normalizedRoot.substring(0, normalizedRoot.length - 1);
  }
  final normalizedPath = path.replaceAll('\\', '/');
  var rel = normalizedPath.startsWith(normalizedRoot)
      ? normalizedPath.substring(normalizedRoot.length)
      : normalizedPath;
  while (rel.startsWith('/')) {
    rel = rel.substring(1);
  }
  if (rel.isEmpty) return '其它文件';
  final cut = rel.indexOf('/');
  final name = cut >= 0 ? rel.substring(0, cut) : rel;
  return name.isEmpty ? '其它文件' : name;
}