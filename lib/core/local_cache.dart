import 'dart:convert';
import 'dart:io';

import 'models.dart';

/// 本地会话列表缓存：对标 TDLib 本地数据库的“先展示本地数据、再后台同步”体验。
/// 只持久化界面渲染所需的会话摘要与账号展示信息，不包含登录密钥（密钥仍由 Rust 核心保存）。
class CachedChats {
  CachedChats({
    required this.meId,
    required this.meName,
    required this.mePhone,
    required this.mePhotoFileId,
    required this.mePhotoPath,
    required this.userNames,
    required this.chats,
  });

  final int meId;
  final String meName;
  final String mePhone;
  final int mePhotoFileId;
  final String mePhotoPath;
  final Map<int, String> userNames;
  final List<TgChat> chats;
}

Map<String, dynamic> _encodeChat(TgChat c) => <String, dynamic>{
  'id': c.id,
  'title': c.title,
  'type': c.type,
  'last_text': c.lastText,
  'last_date': c.lastDate,
  'unread_count': c.unreadCount,
  'pinned': c.pinned,
  'is_muted': c.isMuted,
  'is_marked_as_unread': c.isMarkedAsUnread,
  'is_archived': c.isArchived,
  'order': c.order,
  'in_main_list': c.inMainList,
  'last_message_id': c.lastMessageId,
  'photo_file_id': c.photoFileId,
  'photo_path': c.photoPath,
  'is_forum': c.isForum,
  'notification_settings': c.notificationSettings,
};

TgChat? _decodeChat(dynamic raw) {
  if (raw is! Map) return null;
  try {
    final m = Map<String, dynamic>.from(raw);
    final id = m['id'];
    if (id is! num || id.toInt() == 0) return null;
    final settings = m['notification_settings'];
    return TgChat(
      id: id.toInt(),
      title: (m['title'] as String?) ?? '',
      type: (m['type'] as String?) ?? 'unknown',
      lastText: (m['last_text'] as String?) ?? '',
      lastDate: (m['last_date'] is num) ? (m['last_date'] as num).toInt() : 0,
      unreadCount: (m['unread_count'] is num)
          ? (m['unread_count'] as num).toInt()
          : 0,
      pinned: m['pinned'] == true,
      isMuted: m['is_muted'] == true,
      isMarkedAsUnread: m['is_marked_as_unread'] == true,
      isArchived: m['is_archived'] == true,
      order: (m['order'] is num) ? (m['order'] as num).toInt() : 0,
      inMainList: m['in_main_list'] != false,
      lastMessageId: (m['last_message_id'] is num)
          ? (m['last_message_id'] as num).toInt()
          : 0,
      photoFileId: (m['photo_file_id'] is num)
          ? (m['photo_file_id'] as num).toInt()
          : 0,
      photoPath: (m['photo_path'] as String?) ?? '',
      isForum: m['is_forum'] == true,
      notificationSettings: settings is Map
          ? Map<String, dynamic>.from(settings)
          : null,
    );
  } catch (_) {
    return null;
  }
}

String encodeChatCache(CachedChats data) {
  return jsonEncode(<String, dynamic>{
    'v': 1,
    'saved_at': DateTime.now().millisecondsSinceEpoch ~/ 1000,
    'me_id': data.meId,
    'me_name': data.meName,
    'me_phone': data.mePhone,
    'me_photo_file_id': data.mePhotoFileId,
    'me_photo_path': data.mePhotoPath,
    'user_names': data.userNames.map((k, v) => MapEntry('$k', v)),
    'chats': data.chats.map(_encodeChat).toList(growable: false),
  });
}

CachedChats? decodeChatCache(String text) {
  try {
    final decoded = jsonDecode(text);
    if (decoded is! Map || decoded['v'] != 1) return null;
    final rawChats = decoded['chats'];
    if (rawChats is! List) return null;
    final chats = <TgChat>[];
    for (final raw in rawChats) {
      final chat = _decodeChat(raw);
      if (chat != null) chats.add(chat);
    }
    final rawNames = decoded['user_names'];
    final names = <int, String>{};
    if (rawNames is Map) {
      rawNames.forEach((key, value) {
        final id = int.tryParse('$key');
        if (id != null && value is String && value.isNotEmpty) {
          names[id] = value;
        }
      });
    }
    int intOf(dynamic v) =>
        v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? 0;
    return CachedChats(
      meId: intOf(decoded['me_id']),
      meName: (decoded['me_name'] as String?) ?? '',
      mePhone: (decoded['me_phone'] as String?) ?? '',
      mePhotoFileId: intOf(decoded['me_photo_file_id']),
      mePhotoPath: (decoded['me_photo_path'] as String?) ?? '',
      userNames: names,
      chats: chats,
    );
  } catch (_) {
    return null;
  }
}

/// 每条消息保留一份 TDLib 原始 JSON，再附加界面产生的本地路径与状态，
/// 恢复时直接走 [TgMessage.fromRaw]，避免手写两套字段解析导致漂移。
Map<String, dynamic>? encodeCachedMessage(TgMessage m) {
  final raw = m.rawSource;
  if (raw == null || m.id <= 0) return null;
  return <String, dynamic>{
    'raw': raw,
    'photo_path': m.photoPath,
    'doc_path': m.docPath,
    'voice_path': m.voicePath,
    'audio_path': m.audioPath,
    'video_path': m.videoPath,
    'video_local_path': m.videoLocalPath,
    'video_downloaded_bytes': m.videoDownloadedBytes,
    'video_total_bytes': m.videoTotalBytes,
    'video_thumb_path': m.videoThumbPath,
    'sticker_path': m.stickerPath,
    'speech_text': m.speechRecognitionText,
    'translation': m.translation,
    'is_pinned': m.isPinned,
    'edit_date': m.editDate,
  };
}

TgMessage? decodeCachedMessage(dynamic entry) {
  if (entry is! Map) return null;
  final raw = entry['raw'];
  if (raw is! Map) return null;
  try {
    final m = TgMessage.fromRaw(Map<String, dynamic>.from(raw));
    if (m.id <= 0) return null;
    String str(String key) {
      final v = entry[key];
      return v is String ? v : '';
    }

    int intOf(dynamic v) =>
        v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? 0;
    m.photoPath = str('photo_path');
    m.docPath = str('doc_path');
    m.voicePath = str('voice_path');
    m.audioPath = str('audio_path');
    m.videoPath = str('video_path');
    m.videoLocalPath = str('video_local_path');
    m.videoDownloadedBytes = intOf(entry['video_downloaded_bytes']);
    m.videoTotalBytes = intOf(entry['video_total_bytes']);
    m.videoThumbPath = str('video_thumb_path');
    m.stickerPath = str('sticker_path');
    m.speechRecognitionText = str('speech_text');
    final translation = entry['translation'];
    if (translation is String && translation.isNotEmpty) {
      m.translation = translation;
    }
    if (entry['is_pinned'] == true) m.isPinned = true;
    final editDate = intOf(entry['edit_date']);
    if (editDate > 0) m.editDate = editDate;
    return m;
  } catch (_) {
    return null;
  }
}

String encodeMessageCache(List<TgMessage> messages) {
  final entries = <Map<String, dynamic>>[];
  for (final m in messages) {
    final entry = encodeCachedMessage(m);
    if (entry != null) entries.add(entry);
  }
  return jsonEncode(<String, dynamic>{'v': 1, 'messages': entries});
}

List<TgMessage> decodeMessageCache(String text) {
  try {
    final decoded = jsonDecode(text);
    if (decoded is! Map || decoded['v'] != 1) return const [];
    final rawList = decoded['messages'];
    if (rawList is! List) return const [];
    final result = <TgMessage>[];
    final seen = <int>{};
    for (final entry in rawList) {
      final m = decodeCachedMessage(entry);
      if (m != null && seen.add(m.id)) result.add(m);
    }
    result.sort((a, b) => a.id.compareTo(b.id));
    return result;
  } catch (_) {
    return const [];
  }
}

class LocalCacheStore {
  LocalCacheStore(this.dir);

  final String dir;
  static const int maxCachedChatFiles = 60;
  Future<void> _writeQueue = Future<void>.value();

  String get _sep => Platform.pathSeparator;
  String get chatsPath => '$dir${_sep}ui_chats.json';
  String get draftsPath => '$dir${_sep}ui_drafts.json';
  String messagePath(int chatId) => '$dir${_sep}ui_msgs_$chatId.json';
  String get _authPath => '$dir${_sep}mtproto_auth.bin';

  /// 读取全部会话草稿：{chatId: 原始输入文本}。
  Map<int, String> readDraftsSync() {
    try {
      final f = File(draftsPath);
      if (!f.existsSync()) return const {};
      final decoded = jsonDecode(f.readAsStringSync());
      if (decoded is! Map || decoded['v'] != 1) return const {};
      final raw = decoded['drafts'];
      if (raw is! Map) return const {};
      final out = <int, String>{};
      raw.forEach((key, value) {
        final id = int.tryParse('$key');
        if (id != null &&
            id != 0 &&
            value is String &&
            value.trim().isNotEmpty) {
          out[id] = value;
        }
      });
      return out;
    } catch (_) {
      return const {};
    }
  }

  void writeDrafts(Map<int, String> drafts) {
    final clean = <String, String>{};
    drafts.forEach((chatId, text) {
      if (chatId != 0 && text.trim().isNotEmpty) clean['$chatId'] = text;
    });
    final content = jsonEncode(<String, dynamic>{
      'v': 1,
      'saved_at': DateTime.now().millisecondsSinceEpoch ~/ 1000,
      'drafts': clean,
    });
    _writeQueue = _writeQueue.then((_) => _writeAtomic(draftsPath, content));
  }

  bool get hasAuthKey {
    try {
      return File(_authPath).existsSync();
    } catch (_) {
      return false;
    }
  }

  String? readChatsSync() {
    try {
      final f = File(chatsPath);
      if (!f.existsSync()) return null;
      return f.readAsStringSync();
    } catch (_) {
      return null;
    }
  }

  List<TgMessage> readMessagesSync(int chatId) {
    try {
      final f = File(messagePath(chatId));
      if (!f.existsSync()) return const [];
      return decodeMessageCache(f.readAsStringSync());
    } catch (_) {
      return const [];
    }
  }

  bool hasMessageFile(int chatId) {
    try {
      return File(messagePath(chatId)).existsSync();
    } catch (_) {
      return false;
    }
  }

  /// 读取所有会话的消息缓存（离线内容搜索与本地备份用），按会话去重。
  List<TgMessage> readAllCachedMessagesSync() {
    final result = <TgMessage>[];
    final seen = <String>{};
    try {
      final d = Directory(dir);
      if (!d.existsSync()) return const [];
      final files = <File>[];
      for (final entity in d.listSync()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.isEmpty
            ? ''
            : entity.uri.pathSegments.last;
        if (name.startsWith('ui_msgs_') && name.endsWith('.json')) {
          files.add(entity);
        }
      }
      files.sort((a, b) => a.path.compareTo(b.path));
      for (final file in files) {
        try {
          final list = decodeMessageCache(file.readAsStringSync());
          for (final m in list) {
            if (m.id == 0) continue;
            if (seen.add('${m.chatId}:${m.id}')) result.add(m);
          }
        } catch (_) {}
      }
    } catch (_) {}
    return result;
  }

  void writeChats(String content) {
    _writeQueue = _writeQueue.then((_) => _writeAtomic(chatsPath, content));
  }

  void writeMessages(int chatId, String content) {
    final path = messagePath(chatId);
    _writeQueue = _writeQueue.then((_) async {
      await _writeAtomic(path, content);
      await _trimMessageFiles();
    });
  }

  Future<void> clear() {
    final task = _writeQueue.then((_) async {
      try {
        final d = Directory(dir);
        if (!d.existsSync()) return;
        await for (final entity in d.list()) {
          if (entity is! File) continue;
          final name = entity.uri.pathSegments.isEmpty
              ? ''
              : entity.uri.pathSegments.last;
          if (name == 'ui_chats.json' ||
              name == 'ui_chats.json.tmp' ||
              name == 'ui_drafts.json' ||
              name == 'ui_drafts.json.tmp' ||
              (name.startsWith('ui_msgs_') && name.endsWith('.json'))) {
            try {
              await entity.delete();
            } catch (_) {}
          }
        }
      } catch (_) {}
    });
    _writeQueue = task;
    return task;
  }

  /// 等待已排队的缓存写入落盘，供测试与退出前使用。
  Future<void> flush() => _writeQueue;

  Future<void> _writeAtomic(String path, String content) async {
    try {
      await Directory(dir).create(recursive: true);
      final tmp = File('$path.tmp');
      await tmp.writeAsString(content, flush: false);
      final dest = File(path);
      if (Platform.isWindows && await dest.exists()) {
        await dest.delete();
      }
      await tmp.rename(path);
    } catch (_) {
      // 缓存写入失败不能影响正常聊天。
    }
  }

  Future<void> _trimMessageFiles() async {
    try {
      final d = Directory(dir);
      if (!d.existsSync()) return;
      final files = <File>[];
      await for (final entity in d.list()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.isEmpty
            ? ''
            : entity.uri.pathSegments.last;
        if (name.startsWith('ui_msgs_') && name.endsWith('.json')) {
          files.add(entity);
        }
      }
      if (files.length <= maxCachedChatFiles) return;
      final stats = <MapEntry<File, DateTime>>[];
      for (final f in files) {
        try {
          stats.add(MapEntry(f, await f.lastModified()));
        } catch (_) {}
      }
      stats.sort((a, b) => a.value.compareTo(b.value));
      final removeCount = stats.length - maxCachedChatFiles;
      for (var i = 0; i < removeCount; i++) {
        try {
          await stats[i].key.delete();
        } catch (_) {}
      }
    } catch (_) {}
  }
}
