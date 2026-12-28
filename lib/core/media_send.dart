/// 聊天附件菜单可发送的本地媒体类型。
///
/// 除普通文件外，图片、视频、语音与音频都走 TDLib 的专用消息类型，
/// 这样接收端才能直接渲染为图片、视频、语音或音乐卡片，而不是普通附件。
enum LocalMediaKind { photo, video, voice, audio, file }

LocalMediaKind localMediaKindFromAction(String action) {
  switch (action) {
    case 'photo':
    case 'image':
      return LocalMediaKind.photo;
    case 'video':
      return LocalMediaKind.video;
    case 'voice':
      return LocalMediaKind.voice;
    case 'audio':
      return LocalMediaKind.audio;
    default:
      return LocalMediaKind.file;
  }
}

String localMediaKindLabel(LocalMediaKind kind) {
  switch (kind) {
    case LocalMediaKind.photo:
      return '图片';
    case LocalMediaKind.video:
      return '视频';
    case LocalMediaKind.voice:
      return '语音';
    case LocalMediaKind.audio:
      return '音频';
    case LocalMediaKind.file:
      return '文件';
  }
}

String pickerKindForMedia(LocalMediaKind kind) {
  switch (kind) {
    case LocalMediaKind.photo:
      return 'image';
    case LocalMediaKind.video:
      return 'video';
    case LocalMediaKind.voice:
    case LocalMediaKind.audio:
      return 'audio';
    case LocalMediaKind.file:
      return 'file';
  }
}

/// 去掉扩展名后的文件名，用作音频标题。
String mediaTitleFromFileName(String name) {
  final trimmed = name.trim();
  final slash = trimmed.replaceAll('\\', '/').lastIndexOf('/');
  final base = slash >= 0 ? trimmed.substring(slash + 1) : trimmed;
  final dot = base.lastIndexOf('.');
  if (dot <= 0) return base;
  return base.substring(0, dot);
}

/// 构造发送本地媒体时的 TDLib `input_message_content`。
///
/// [caption] 为null 或空串时仍发送空 formattedText；回复等字段由调用方拼到外层 payload。
Map<String, dynamic> localMediaInputContent({
  required LocalMediaKind kind,
  required Map<String, dynamic> localFile,
  String fileName = '',
  String caption = '',
  int durationSeconds = 0,
  int width = 0,
  int height = 0,
}) {
  final formattedCaption = <String, dynamic>{
    '@type': 'formattedText',
    'text': caption.trim(),
    'entities': <Map<String, dynamic>>[],
  };
  switch (kind) {
    case LocalMediaKind.photo:
      return <String, dynamic>{
        '@type': 'inputMessagePhoto',
        'photo': {
          '@type': 'inputPhoto',
          'photo': localFile,
          'thumbnail': null,
          'video': null,
          'added_sticker_file_ids': <int>[],
          'width': 0,
          'height': 0,
        },
        'caption': formattedCaption,
        'show_caption_above_media': false,
        'self_destruct_type': null,
        'has_spoiler': false,
      };
    case LocalMediaKind.video:
      return <String, dynamic>{
        '@type': 'inputMessageVideo',
        'video': {
          '@type': 'inputVideo',
          'video': localFile,
          'thumbnail': null,
          'cover': null,
          'start_timestamp': 0,
          'added_sticker_file_ids': <int>[],
          'duration': durationSeconds > 0 ? durationSeconds : 0,
          'width': width > 0 ? width : 0,
          'height': height > 0 ? height : 0,
          'supports_streaming': true,
        },
        'caption': formattedCaption,
        'show_caption_above_media': false,
        'self_destruct_type': null,
        'has_spoiler': false,
      };
    case LocalMediaKind.voice:
      return <String, dynamic>{
        '@type': 'inputMessageVoiceNote',
        'voice_note': {
          '@type': 'inputVoiceNote',
          'voice_note': localFile,
          'duration': durationSeconds > 0 ? durationSeconds : 1,
          'waveform': '',
        },
        'caption': formattedCaption,
        'self_destruct_type': null,
      };
    case LocalMediaKind.audio:
      return <String, dynamic>{
        '@type': 'inputMessageAudio',
        'audio': {
          '@type': 'inputAudio',
          'audio': localFile,
          'album_cover_thumbnail': null,
          'duration': durationSeconds > 0 ? durationSeconds : 0,
          'title': mediaTitleFromFileName(fileName),
          'performer': '',
        },
        'caption': formattedCaption,
      };
    case LocalMediaKind.file:
      return <String, dynamic>{
        '@type': 'inputMessageDocument',
        'document': {
          '@type': 'inputDocument',
          'document': localFile,
          'thumbnail': null,
          'disable_content_type_detection': false,
        },
        'caption': formattedCaption,
      };
  }
}
