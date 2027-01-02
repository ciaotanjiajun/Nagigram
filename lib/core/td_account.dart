import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'chat_history_logic.dart';
import 'call_models.dart';
import 'contact_share.dart';
import 'local_cache.dart';
import 'downloads_store.dart';
import 'fcm_bridge.dart';
import 'local_file_picker.dart';
import 'media_send.dart';
import 'message_search.dart';
import 'models.dart';
import 'profile_models.dart';
import 'story_models.dart';
import 'forum_models.dart';
import 'rust_core.dart';
import 'storage_stats.dart';
import 'telegram_link.dart';
import 'video_stream_server.dart';

/// 演示模式回退音频：生成可真实播放的短 WAV 音调，避免占位文本导致播放器报错。
String _writeDemoToneWav(
  String path, {
  int seconds = 3,
  double frequency = 440,
}) {
  const sampleRate = 22050;
  final sampleCount = sampleRate * seconds;
  final dataSize = sampleCount * 2;
  final data = ByteData(44 + dataSize);
  void writeAscii(int offset, String text) {
    for (var i = 0; i < text.length; i++) {
      data.setUint8(offset + i, text.codeUnitAt(i));
    }
  }

  writeAscii(0, 'RIFF');
  data.setUint32(4, 36 + dataSize, Endian.little);
  writeAscii(8, 'WAVE');
  writeAscii(12, 'fmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, sampleRate, Endian.little);
  data.setUint32(28, sampleRate * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  writeAscii(36, 'data');
  data.setUint32(40, dataSize, Endian.little);
  for (var i = 0; i < sampleCount; i++) {
    final t = i / sampleRate;
    final fadeIn = math.min(1.0, i / (sampleRate * 0.05));
    final fadeOut = math.min(1.0, (sampleCount - i) / (sampleRate * 0.08));
    final amp = 0.22 * math.min(fadeIn, fadeOut);
    final value = (math.sin(2 * math.pi * frequency * t) * amp * 32767).round();
    data.setInt16(44 + i * 2, value, Endian.little);
  }
  final file = File(path);
  file.writeAsBytesSync(data.buffer.asUint8List(), flush: true);
  return file.path;
}

/// 群聊发言人资料缓存（头像与昵称来自 TDLib User）。
class TgUserInfo {
  String name = '';
  int photoFileId = 0;
  String photoPath = '';
  bool loading = false;
  bool loaded = false;
  bool photoRequested = false;
  bool photoLoading = false;
}

class TgApiException implements Exception {
  TgApiException(this.code, this.message);

  final int code;
  final String message;

  @override
  String toString() => message;
}

class PrivacyCheckItem {
  PrivacyCheckItem({
    required this.setting,
    required this.label,
    required this.desc,
    required this.current,
    required this.supported,
    required this.isPublic,
  });

  final String setting;
  final String label;
  final String desc;
  String current;
  bool supported;
  bool isPublic;
}

/// 手机号归一化：保留开头的 + 与数字，把 00 国际前缀转为 +。
String normalizeContactPhone(String raw) {
  final trimmed = raw.trim();
  final hasPlus = trimmed.startsWith('+') || trimmed.startsWith('00');
  var digits = trimmed.replaceAll(RegExp(r'\D'), '');
  if (trimmed.startsWith('00') && digits.startsWith('00')) {
    digits = digits.substring(2);
  }
  if (digits.isEmpty) return '';
  return hasPlus ? '+$digits' : digits;
}

bool isValidContactPhone(String raw) {
  final digits = normalizeContactPhone(raw).replaceAll('+', '');
  return digits.length >= 6 && digits.length <= 15;
}

/// 单个 Telegram 账号的 TDLib 状态机（一个 handle = 一个 TDLib client）。
class TdAccount extends ChangeNotifier {
  TdAccount(this._core, {this.cacheDir = ''}) {
    _bindCameraFrames();
  }

  static const MethodChannel _cameraChannel = MethodChannel('nagigram/camera');
  bool _cameraBound = false;
  int _cameraCallUserId = 0;

  /// Android 系统 Camera2 桥接通过此通道推送原始 YUV 画面，转 RGBA、旋转与 VP8 编码全部在 Rust 完成。
  void _bindCameraFrames() {
    if (_cameraBound || !Platform.isAndroid) return;
    _cameraBound = true;
    _cameraChannel.setMethodCallHandler((call) async {
      if (call.method != 'videoFrame') return null;
      final raw = call.arguments as Map?;
      if (raw == null) return null;
      final w = _int(raw['width']);
      final h = _int(raw['height']);
      final rawBytes = raw['yuv'];
      final Uint8List? bytes = rawBytes is Uint8List
          ? rawBytes
          : (rawBytes is List
                ? Uint8List.fromList(rawBytes.cast<int>())
                : null);
      final userId = _cameraCallUserId;
      if (handle > 0 && userId != 0 && bytes != null && w > 0 && h > 0) {
        _core.callPushYuvFrame(handle, userId, w, h, bytes);
      }
      return null;
    });
  }

  Future<void> _stopCameraBridge() async {
    _cameraCallUserId = 0;
    if (!Platform.isAndroid) return;
    try {
      await _cameraChannel.invokeMethod('stopCamera');
    } catch (_) {}
  }

  final RustCore _core;

  /// 账号数据目录，Rust 核心也把 mtproto_auth.bin 放在这里；
  /// 界面缓存写在同目录的 ui_chats.json 与 ui_msgs_<chatId>.json。
  final String cacheDir;
  LocalCacheStore? _cacheStore;
  LocalCacheStore? get _store {
    if (demo || cacheDir.isEmpty) return null;
    return _cacheStore ??= LocalCacheStore(cacheDir);
  }

  /// 视频缩略图下载去重：同一个 file_id 同时只发一次 downloadFile。

  int handle = 0;
  bool demo = false;

  /// 收到对方新消息时的桌面通知回调（由 AppState 按通知偏好装配）。
  void Function(TgMessage message, TgChat? chat)? onDesktopMessage;

  /// 账号 key（对应数据目录 accounts\<key>\ 与 config 里的 account_keys / active_account）
  String key = 'main';

  /// starting / wait_tdlib / wait_phone / wait_code / wait_password / wait_email /
  /// wait_other / wait_registration / ready / logging_out / closing / closed / error
  String authState = 'starting';

  /// 扫码登录：用户点了「扫码登录」后为 true。二维码内容来自 TDLib 的
  /// authorizationStateWaitOtherDeviceConfirmation.link（tg://login?token=...），
  /// TDLib 会以新的 update 推送刷新后的二维码链接。
  bool qrMode = false;
  String qrLink = '';
  Map<String, dynamic>? codeInfo;
  String? passwordHint;
  String? lastError;
  String connectionState = 'connectionStateConnecting';
  String meName = '';
  String mePhone = '';
  int meId = 0;
  int mePhotoFileId = 0;
  String mePhotoPath = '';
  bool mePhotoLoading = false;
  bool mePhotoRequested = false;

  /// 头像下载失败后的冷却时间，避免列表重建时反复请求同一张失败的头像。
  final Map<int, DateTime> _avatarFailAt = {};
  final List<TgChat> _avatarQueue = [];
  bool _avatarPumpRunning = false;
  DateTime? _meAvatarFailAt;
  static const Duration _avatarRetryCooldown = Duration(seconds: 60);
  String tdVersion = '';

  /// 演示模式下内置示例图片的本地路径（由 AppState 从 assets 复制到数据目录）
  String demoPhotoPath = '';

  /// 演示模式下示例贴纸 / 示例语音的本地路径（由 AppState 从 assets 复制到数据目录）
  String demoStickerPath = '';
  String demoVoicePath = '';

  /// 演示模式数据目录（下载演示文件时写在它下面）
  String demoDataDir = '';

  final Map<int, TgChat> chats = {};

  /// 真实账号通过 getContacts 加载到的联系人对应私聊会话 id；演示模式使用私聊会话集合。
  final Set<int> contactChatIds = <int>{};

  /// 联系人会话对应的 Telegram 用户 id 与手机号，用于发送联系人名片。
  final Map<int, int> contactUserIds = <int, int>{};
  final Map<int, String> contactPhones = <int, String>{};
  final Map<int, String> contactUsernames = <int, String>{};

  /// Telegram 用户 id → 联系人页副标题（在线 / 最近上线时间 / 最近曾上线）。
  final Map<int, String> userStatusTexts = <int, String>{};
  final Map<int, String> _demoInviteLinks = <int, String>{};
  final Map<int, String> _demoDescriptions = <int, String>{};
  final Map<int, List<TgChatMember>> _demoExtraMembers =
      <int, List<TgChatMember>>{};
  final Set<int> _demoBlockedUserIds = <int>{};
  String _demoPassword = '';
  String _demoPasswordHint = '';
  String _demoLoginEmailPattern = '';
  String _demoEditableUsername = 'rinagi';
  int _demoBirthdayDay = 0;
  int _demoBirthdayMonth = 0;
  int _demoBirthdayYear = 0;
  int _demoColorId = 0;
  int _demoStorySeq = 100;
  final Map<int, int> _demoSlowModes = <int, int>{};
  final Map<int, bool> _demoSignatures = <int, bool>{};
  final Map<int, int> _demoHistoryTtl = <int, int>{};
  final Map<int, List<TgInviteLink>> _demoInviteLinkLists =
      <int, List<TgInviteLink>>{};
  final Map<String, String> _demoMemberRoles = <String, String>{};
  int _demoGifQueryId = 0;
  String _demoBio = '热爱跨平台工具与莫奈配色。';
  bool contactsLoaded = false;
  bool contactsLoading = false;
  String? contactsError;
  String? _pushToken;
  String? _registeredPushToken;
  String? pushRegistrationError;
  final Map<int, List<TgMessage>> messages = {};
  final Map<int, List<TgMessage>> _demoScheduledMessages = {};
  final Map<int, String> _stickerThumbCache = {};
  final Map<int, Future<String?>> _stickerThumbFutures = {};
  final Map<int, String> userNames = {};
  final Map<int, TgUserInfo> users = {};
  /// 动态 Stories：顶部动态栏与查看页共享的内存缓存。
  final List<TgStoryPeer> storyPeers = <TgStoryPeer>[];
  bool storiesLoaded = false;
  bool storiesLoading = false;
  String storiesError = '';
  final Map<int, String> _storyFilePaths = <int, String>{};
  final Map<int, Future<String>> _storyDownloadFutures = <int, Future<String>>{};
  final Map<int, Set<TgMessage>> _videoMessages = {};
  final Map<int, Future<String?>> _videoStartFutures = {};
  final Map<int, List<Completer<String>>> _videoPathWaiters = {};
  final Map<int, int> _videoStreamOffsets = {};
  final Set<int> _videoPrepared = {};

  /// 视频下载进度单独通知可见视频卡片，避免高频进度事件触发整个应用重建。
  final ValueNotifier<int> videoProgressTick = ValueNotifier<int>(0);
  DateTime _lastVideoProgressTickAt = DateTime.fromMillisecondsSinceEpoch(0);
  final Set<int> _historyLoading = {};
  final Set<int> _latestSyncBusy = <int>{};

  /// 群组匿名管理员 / 频道发送者等 senderChat 资料的已请求集合，
  /// 包括请求中与请求失败的会话，避免每次重建都重复 getChat 造成请求风暴。
  final Set<int> _senderChatRequested = {};

  /// 下载加速开关：开启后普通下载请求使用更高优先级，视频仍优先走在线播放。
  bool accelerateDownloads = false;
  int get downloadPriority => accelerateDownloads ? 32 : 16;

  final Map<String, Completer<Map<String, dynamic>>> _pending = {};
  int _seq = 0;
  bool _onReadyRunning = false;
  bool _chatsLoaded = false;
  Timer? _readyRetryTimer;
  Timer? _chatsCacheTimer;
  Timer? _messagesCacheTimer;
  Timer? _prefetchTimer;
  Timer? _draftCacheTimer;
  Timer? _draftRemoteTimer;
  final Map<int, String> _drafts = <int, String>{};
  final Set<int> _dirtyRemoteDrafts = <int>{};
  final Set<int> _messageCacheChats = <int>{};
  final Set<int> _dirtyMessageChats = <int>{};
  final Set<int> _prefetchAttempted = <int>{};
  bool _prefetchRunning = false;
  static const int _prefetchBatchSize = 8;
  static const int _prefetchMessageLimit = 40;
  bool _uiLoadedFromCache = false;
  bool _disposed = false;
  int _avatarPaused = 0;

  bool get isReady => authState == 'ready';

  final StreamController<TgMessage> _newMessageController =
      StreamController<TgMessage>.broadcast();

  /// 实时新消息流：updateNewMessage 到达时推送，供 Timeline 等页面做增量更新。
  Stream<TgMessage> get newMessages => _newMessageController.stream;

  /// 当前所有通话会话，key 为 Telegram 通话 id。
  final Map<int, TgCall> calls = <int, TgCall>{};
  final StreamController<TgCall> _callController =
      StreamController<TgCall>.broadcast();
  final StreamController<TgCallSignaling> _callSignalingController =
      StreamController<TgCallSignaling>.broadcast();
  final StreamController<TgCallEngineEvent> _callEngineController =
      StreamController<TgCallEngineEvent>.broadcast();

  Stream<TgCall> get callUpdates => _callController.stream;
  Stream<TgCallSignaling> get callSignaling => _callSignalingController.stream;

  /// 桌面通话媒体引擎的原始信令与连接状态事件。
  Stream<TgCallEngineEvent> get callEngineEvents =>
      _callEngineController.stream;

  /// 读取当前账号的 Timeline 已读位置。
  Map<int, int> loadTimelineReadPositions() => decodeTimelineReadPositions(
    _core.getConfig()[timelineReadStorageKey(key)],
  );

  /// 保存当前账号的 Timeline 已读位置。
  void saveTimelineReadPositions(Map<int, int> positions) {
    _core.configSet(
      timelineReadStorageKey(key),
      encodeTimelineReadPositions(positions),
    );
  }

  /// 收藏夹（Saved Messages）的会话 id：真实模式是自己的 user id，演示模式为示例会话。
  int get savedMessagesChatId {
    if (demo) {
      for (final c in chats.values) {
        if (c.id == 5 || c.title == '收藏夹' || c.title == 'Saved Messages') {
          return c.id;
        }
      }
      return 5;
    }
    return meId;
  }

  String get chatCountLabel {
    final n = chats.values.where((c) => c.inMainList).length;
    return n == 0 ? '' : '$n 个会话';
  }

  // ─────────────── lifecycle ───────────────

  int start(int apiId, String apiHash, String accountKey) {
    lastError = null;
    key = accountKey;
    final restored = _restoreUiCacheFromDisk();
    authState = 'starting';
    handle = _core.accountCreate(apiId, apiHash, accountKey);
    if (handle <= 0) {
      lastError = _core.lastError();
      authState = 'error';
    } else if (restored) {
      // 有上次的登录密钥与会话快照：先直接进入主界面展示本地内容，
      // Rust 在后台连接并同步，连接状态仍保持“连接中”。
      authState = 'ready';
      connectionState = 'connectionStateConnecting';
      lastError = null;
    }
    notifyListeners();
    if (restored && handle > 0) {
      Future<void>.microtask(_kickReady);
    }
    return handle;
  }

  bool _restoreUiCacheFromDisk() {
    final store = _store;
    if (store == null || !store.hasAuthKey) return false;
    try {
      _drafts
        ..clear()
        ..addAll(store.readDraftsSync());
    } catch (_) {}
    final raw = store.readChatsSync();
    if (raw == null || raw.isEmpty) return false;
    final snapshot = decodeChatCache(raw);
    if (snapshot == null) return false;
    meId = snapshot.meId;
    meName = snapshot.meName;
    mePhone = snapshot.mePhone;
    mePhotoFileId = snapshot.mePhotoFileId;
    mePhotoPath = snapshot.mePhotoPath;
    userNames
      ..clear()
      ..addAll(snapshot.userNames);
    chats
      ..clear()
      ..addEntries(snapshot.chats.map((c) => MapEntry(c.id, c)));
    _uiLoadedFromCache = true;
    return true;
  }

  void _scheduleChatsCacheSave() {
    if (demo || cacheDir.isEmpty || _disposed) return;
    if (_chatsCacheTimer != null) return;
    _chatsCacheTimer = Timer(const Duration(milliseconds: 450), () {
      _chatsCacheTimer = null;
      _saveChatsCacheNow();
    });
  }

  void _saveChatsCacheNow() {
    final store = _store;
    if (store == null || _disposed) return;
    if (meId == 0 && chats.isEmpty) return;
    try {
      store.writeChats(
        encodeChatCache(
          CachedChats(
            meId: meId,
            meName: meName,
            mePhone: mePhone,
            mePhotoFileId: mePhotoFileId,
            mePhotoPath: mePhotoPath,
            userNames: Map<int, String>.from(userNames),
            chats: chats.values.toList(growable: false),
          ),
        ),
      );
    } catch (_) {}
  }

  void _markMessageCacheDirty(int chatId) {
    if (demo || cacheDir.isEmpty || _disposed) return;
    if (!_messageCacheChats.contains(chatId)) return;
    _dirtyMessageChats.add(chatId);
    _scheduleMessageCacheSave();
  }

  void _scheduleMessageCacheSave() {
    if (demo || cacheDir.isEmpty || _disposed) return;
    if (_dirtyMessageChats.isEmpty) return;
    if (_messagesCacheTimer != null) return;
    _messagesCacheTimer = Timer(const Duration(milliseconds: 650), () {
      _messagesCacheTimer = null;
      _saveDirtyMessageCachesNow();
    });
  }

  void _saveDirtyMessageCachesNow() {
    final store = _store;
    if (store == null || _disposed) return;
    final ids = _dirtyMessageChats.toList(growable: false);
    _dirtyMessageChats.clear();
    for (final id in ids) {
      final list = messages[id];
      if (list == null) continue;
      final start = list.length > 80 ? list.length - 80 : 0;
      try {
        store.writeMessages(id, encodeMessageCache(list.sublist(start)));
      } catch (_) {}
    }
  }

  void _rememberMessageCacheChat(int chatId) {
    if (demo || cacheDir.isEmpty || chatId == 0) return;
    _messageCacheChats.remove(chatId);
    _messageCacheChats.add(chatId);
    while (_messageCacheChats.length > 16) {
      _messageCacheChats.remove(_messageCacheChats.first);
    }
  }

  /// 读取指定会话的本地草稿；没有草稿时返回空字符串。
  String draftForChat(int chatId) => _drafts[chatId] ?? '';

  /// 保存输入框草稿：本地缓存防抖落盘，已连接时再防抖同步到 Telegram 服务端。
  void setDraft(int chatId, String text) {
    if (chatId == 0 || _disposed) return;
    final old = _drafts[chatId];
    if (text.trim().isEmpty) {
      if (old == null) return;
      _drafts.remove(chatId);
    } else {
      if (old == text) return;
      _drafts[chatId] = text;
    }
    _scheduleDraftCacheSave();
    if (!demo) _scheduleRemoteDraftSave(chatId);
  }

  void _scheduleDraftCacheSave() {
    if (demo || cacheDir.isEmpty || _disposed) return;
    if (_draftCacheTimer != null) return;
    _draftCacheTimer = Timer(const Duration(milliseconds: 400), () {
      _draftCacheTimer = null;
      _saveDraftsNow();
    });
  }

  void _saveDraftsNow() {
    try {
      _store?.writeDrafts(Map<int, String>.from(_drafts));
    } catch (_) {}
  }

  void _scheduleRemoteDraftSave(int chatId) {
    if (demo || handle <= 0 || _disposed) return;
    _dirtyRemoteDrafts.add(chatId);
    if (_draftRemoteTimer != null) return;
    _draftRemoteTimer = Timer(const Duration(milliseconds: 1500), () {
      _draftRemoteTimer = null;
      unawaited(_pushDirtyDraftsRemote());
    });
  }

  Future<void> _pushDirtyDraftsRemote() async {
    final ids = _dirtyRemoteDrafts.toList(growable: false);
    _dirtyRemoteDrafts.clear();
    if (_disposed || demo || connectionState != 'connectionStateReady') return;
    for (final chatId in ids) {
      if (_disposed) return;
      try {
        await invokeChecked('saveDraft', {
          'chat_id': chatId,
          'text': _drafts[chatId] ?? '',
        }, const Duration(seconds: 12));
      } catch (_) {
        // 草稿本地已保存；网络不可用时静默跳过服务端同步。
      }
    }
  }

  /// 后台分批预取最近常用会话的最近消息并写盘，让没点开过的会话也能离线查看与搜索。
  void _schedulePrefetchCache() {
    if (demo || cacheDir.isEmpty || _disposed) return;
    if (_prefetchTimer != null || _prefetchRunning) return;
    _prefetchTimer = Timer(const Duration(milliseconds: 1200), () {
      _prefetchTimer = null;
      unawaited(_prefetchRecentChats());
    });
  }

  Future<void> _prefetchRecentChats() async {
    if (_prefetchRunning || _disposed || demo || cacheDir.isEmpty || !isReady) {
      return;
    }
    final store = _store;
    if (store == null) return;
    _prefetchRunning = true;
    try {
      final candidates =
          chats.values
              .where((c) => c.id != 0 && !c.isArchived && c.inMainList)
              .toList()
            ..sort((a, b) {
              final byDate = b.lastDate.compareTo(a.lastDate);
              if (byDate != 0) return byDate;
              final byOrder = b.order.compareTo(a.order);
              if (byOrder != 0) return byOrder;
              return b.id.compareTo(a.id);
            });
      var fetched = 0;
      for (final chat in candidates) {
        if (_disposed || !isReady) break;
        if (fetched >= _prefetchBatchSize) break;
        if (_prefetchAttempted.contains(chat.id)) continue;
        _prefetchAttempted.add(chat.id);
        fetched++;
        final existing = messages[chat.id];
        if ((existing != null && existing.isNotEmpty) ||
            store.hasMessageFile(chat.id)) {
          _rememberMessageCacheChat(chat.id);
          continue;
        }
        try {
          final res = await invokeChecked('getChatHistory', {
            'chat_id': chat.id,
            'from_message_id': 0,
            'offset': 0,
            'limit': _prefetchMessageLimit,
            'only_local': false,
          }, const Duration(seconds: 15));
          final rawMsgs = res['messages'];
          if (rawMsgs is! List || rawMsgs.isEmpty) continue;
          final loaded = <TgMessage>[];
          for (final raw in rawMsgs.reversed) {
            if (raw is! Map) continue;
            final m = TgMessage.fromRaw(Map<String, dynamic>.from(raw));
            if (m.chatId == 0) m.chatId = chat.id;
            if (m.id != 0) loaded.add(m);
          }
          if (loaded.isEmpty) continue;
          final memory = messages[chat.id];
          if (memory == null || memory.isEmpty) {
            messages[chat.id] = loaded;
          } else {
            for (final m in loaded) {
              _upsertMessage(m);
            }
          }
          final list = messages[chat.id] ?? loaded;
          final start = list.length > 80 ? list.length - 80 : 0;
          store.writeMessages(chat.id, encodeMessageCache(list.sublist(start)));
          _rememberMessageCacheChat(chat.id);
        } catch (_) {
          // 单个会话预取失败不影响后续批次，下次启动再尝试。
        }
        await Future<void>.delayed(const Duration(milliseconds: 160));
      }
    } finally {
      _prefetchRunning = false;
    }
  }

  Future<void> _clearUiCacheOnLogout() async {
    _chatsCacheTimer?.cancel();
    _chatsCacheTimer = null;
    _messagesCacheTimer?.cancel();
    _messagesCacheTimer = null;
    _prefetchTimer?.cancel();
    _prefetchTimer = null;
    _draftCacheTimer?.cancel();
    _draftCacheTimer = null;
    _draftRemoteTimer?.cancel();
    _draftRemoteTimer = null;
    _dirtyMessageChats.clear();
    _messageCacheChats.clear();
    _prefetchAttempted.clear();
    _dirtyRemoteDrafts.clear();
    _uiLoadedFromCache = false;
    try {
      await _store?.clear();
    } catch (_) {}
  }

  void _resetUiStateAfterLogout() {
    chats.clear();
    messages.clear();
    userNames.clear();
    users.clear();
    contactChatIds.clear();
    contactUserIds.clear();
    contactPhones.clear();
    contactUsernames.clear();
    userStatusTexts.clear();
    _senderChatRequested.clear();
    _historyLoading.clear();
    _drafts.clear();
    _dirtyRemoteDrafts.clear();
    _videoMessages.clear();
    _videoStartFutures.clear();
    _videoPathWaiters.clear();
    _videoPrepared.clear();
    meId = 0;
    meName = '';
    mePhone = '';
    mePhotoFileId = 0;
    mePhotoPath = '';
    mePhotoRequested = false;
    mePhotoLoading = false;
    contactsLoaded = false;
  }

  void setInitError(String msg) {
    lastError = msg;
    authState = 'error';
    notifyListeners();
  }

  void disposeAccount() {
    _disposed = true;
    _readyRetryTimer?.cancel();
    _readyRetryTimer = null;
    _chatsCacheTimer?.cancel();
    _chatsCacheTimer = null;
    _messagesCacheTimer?.cancel();
    _messagesCacheTimer = null;
    _prefetchTimer?.cancel();
    _prefetchTimer = null;
    if (_draftCacheTimer != null) {
      _draftCacheTimer!.cancel();
      _draftCacheTimer = null;
      _saveDraftsNow();
    }
    _draftRemoteTimer?.cancel();
    _draftRemoteTimer = null;
    final h = handle;
    handle = 0;
    for (final c in _pending.values) {
      if (!c.isCompleted)
        c.complete({'@type': 'error', 'code': -1, 'message': '账号已关闭'});
    }
    _pending.clear();
    if (!_newMessageController.isClosed) {
      unawaited(_newMessageController.close());
    }
    if (!_callController.isClosed) {
      unawaited(_callController.close());
    }
    if (!_callSignalingController.isClosed) {
      unawaited(_callSignalingController.close());
    }
    if (!_callEngineController.isClosed) {
      unawaited(_callEngineController.close());
    }
    if (h > 0 && !demo) {
      _core.accountDestroy(h);
    }
  }

  // ─────────────── TDLib request / response ───────────────

  Future<Map<String, dynamic>> invoke(
    String method, [
    Map<String, dynamic>? params,
    Duration? timeout,
  ]) {
    if (demo) {
      return Future.value({'@type': 'ok'});
    }
    if (handle <= 0) {
      return Future.error(TgApiException(0, '账号尚未初始化'));
    }
    final extra = 'x${++_seq}';
    final payload = <String, dynamic>{'@type': method};
    if (params != null) payload.addAll(params);
    payload['@extra'] = extra;
    final completer = Completer<Map<String, dynamic>>();
    _pending[extra] = completer;
    final rc = _core.accountSend(handle, jsonEncode(payload));
    if (rc != 0) {
      _pending.remove(extra);
      return Future.error(TgApiException(rc, '本地核心请求发送失败 · 错误码 $rc'));
    }
    return completer.future.timeout(
      timeout ?? const Duration(seconds: 50),
      onTimeout: () {
        _pending.remove(extra);
        throw TgApiException(408, '请求超时：$method');
      },
    );
  }

  Future<Map<String, dynamic>> invokeChecked(
    String method, [
    Map<String, dynamic>? params,
    Duration? timeout,
  ]) async {
    final res = await invoke(method, params, timeout);
    if (res['@type'] == 'error') {
      throw TgApiException(
        (res['code'] is num) ? (res['code'] as num).toInt() : 0,
        (res['message'] as String?) ?? '$method 失败',
      );
    }
    return res;
  }

  void handleEvent(Map<String, dynamic> data) {
    if (_disposed) return;
    final extra = data['@extra'];
    if (extra is String && extra.isNotEmpty) {
      final c = _pending.remove(extra);
      if (c != null && !c.isCompleted) c.complete(data);
      return;
    }
    final type = data['@type'] as String? ?? '';
    if (type == 'error') {
      final code = (data['code'] is num) ? (data['code'] as num).toInt() : 0;
      lastError = _friendlyError(code, (data['message'] as String?) ?? '未知错误');
      notifyListeners();
      return;
    }
    try {
      _handleUpdate(type, data);
    } catch (e, st) {
      // 单条更新（包括新消息、编辑消息或机器人回调刷新）异常不能拖垮整个事件处理循环。
      _core.log('handleEvent $type failed: $e\n$st');
    }
  }

  String _friendlyError(int code, String raw) {
    if (raw.contains('Valid api_id must be provided')) {
      return '内置线路未就绪，请重试或更新到最新版本';
    }
    if (raw.contains('API_ID_INVALID')) {
      return '内置线路暂不可用，请重试或更新到最新版本';
    }
    if (raw.contains('API_ID_PUBLISHED_FLOOD')) {
      return '当前内置线路繁忙，请稍后重试或更新到最新版本';
    }
    return raw.isEmpty ? '本地核心错误 · $code' : raw;
  }

  void _handleUpdate(String type, Map<String, dynamic> d) {
    switch (type) {
      case 'updateAuthorizationState':
        final st = d['authorization_state'];
        if (st is Map) _applyAuthState(Map<String, dynamic>.from(st));
        break;
      case 'updateConnectionState':
        final st = d['state'];
        if (st is Map && st['@type'] is String) {
          connectionState = st['@type'] as String;
          if (connectionState == 'connectionStateReady') {
            _avatarFailAt.clear();
            _meAvatarFailAt = null;
            for (final c in chats.values) {
              if (c.photoFileId > 0 && c.photoPath.isEmpty)
                c.photoRequested = false;
            }
            if (mePhotoFileId > 0 && mePhotoPath.isEmpty)
              mePhotoRequested = false;
            if (!demo && contactsLoaded && contactChatIds.isEmpty) {
              unawaited(loadContacts(force: true));
            }
            if (_pushToken != null) {
              unawaited(registerPushToken(_pushToken!));
            }
          }
          notifyListeners();
        }
        break;
      case 'updateCall':
        final raw = d['call'];
        if (raw is Map) {
          final call = TgCall.fromRaw(Map<String, dynamic>.from(raw));
          calls[call.id] = call;
          if (!_callController.isClosed) _callController.add(call);
          notifyListeners();
        }
        break;
      case 'updateCallSignaling':
        final _callId = _int(d['call_id']);
        final _payload = (d['payload'] ?? '').toString();
        final _dataHex = (d['data_hex'] ?? '').toString();
        final _data = _dataHex.isEmpty ? const <int>[] : _hexBytes(_dataHex);
        if (_callId != 0 && (_payload.isNotEmpty || _data.isNotEmpty)) {
          if (!_callSignalingController.isClosed) {
            _callSignalingController.add(
              TgCallSignaling(callId: _callId, payload: _payload, data: _data),
            );
          }
        }
        break;
      case 'updateCallEngine':
        final event = (d['event'] ?? '').toString();
        final userId = _int(d['user_id']);
        final dataHex = (d['data_hex'] ?? '').toString();
        Uint8List? pixels;
        if (event == 'frame') {
          final b64 = (d['pixels_b64'] ?? '').toString();
          if (b64.isNotEmpty) {
            try {
              pixels = base64Decode(b64);
            } catch (_) {
              pixels = null;
            }
          }
        }
        if (userId != 0 && event.isNotEmpty) {
          if (!_callEngineController.isClosed) {
            _callEngineController.add(
              TgCallEngineEvent(
                event: event,
                userId: userId,
                data: dataHex.isEmpty ? const <int>[] : _hexBytes(dataHex),
                state: _int(d['state']),
                kind: _int(d['kind']),
                width: _int(d['width']),
                height: _int(d['height']),
                pixels: pixels,
              ),
            );
          }
        }
        break;
      case 'updateOption':
        if (d['name'] == 'version') {
          final v = d['value'];
          if (v is Map && v['value'] is String) {
            tdVersion = v['value'] as String;
            notifyListeners();
          }
        }
        break;
      case 'updateNewChat':
        final raw = d['chat'];
        if (raw is Map) {
          final chat = TgChat.fromRaw(Map<String, dynamic>.from(raw));
          final old = chats[chat.id];
          if (old != null) {
            if (old.photoFileId == chat.photoFileId &&
                old.photoPath.isNotEmpty) {
              chat.photoPath = old.photoPath;
              chat.photoRequested = true;
              chat.photoLoading = false;
            }
            if (chat.lastDate == 0 && old.lastDate > 0) {
              chat.lastText = old.lastText;
              chat.lastDate = old.lastDate;
              chat.lastMessageId = old.lastMessageId;
            }
          }
          chats[chat.id] = chat;
          notifyListeners();
        }
        break;
      case 'updateChatTitle':
        final chat = chats[_int(d['chat_id'])];
        if (chat != null && d['title'] is String) {
          chat.title = d['title'] as String;
          notifyListeners();
        }
        break;
      case 'updateChatPhoto':
        final chat = chats[_int(d['chat_id'])];
        if (chat != null) {
          final fid = photoFileIdFrom(d['photo']);
          if (fid != chat.photoFileId) {
            chat.photoFileId = fid;
            chat.photoPath = '';
            chat.photoRequested = false;
            chat.photoLoading = false;
          }
          notifyListeners();
        }
        break;
      case 'updateChatLastMessage':
        final chat = chats[_int(d['chat_id'])];
        if (chat == null) break;
        final last = d['last_message'];
        if (last is Map) {
          chat.lastText = messageTextFromContent(
            last['content'] is Map
                ? Map<String, dynamic>.from(last['content'] as Map)
                : null,
          );
          chat.lastDate = _int(last['date']);
          chat.lastMessageId = _int(last['id']);
        }
        final positions = d['positions'];
        if (positions is List) _applyPositions(chat, positions);
        notifyListeners();
        break;
      case 'updateChatPosition':
        final chat = chats[_int(d['chat_id'])];
        final pos = d['position'];
        if (chat == null || pos is! Map) break;
        _applyPositions(chat, [pos]);
        notifyListeners();
        break;
      case 'updateChatAddedToList':
        final chat = chats[_int(d['chat_id'])];
        final list = d['chat_list'];
        final listType = list is Map ? list['@type'] : null;
        if (chat != null) {
          if (listType == 'chatListArchive') {
            chat.isArchived = true;
            chat.inMainList = false;
          } else if (listType == 'chatListMain') {
            chat.isArchived = false;
            chat.inMainList = true;
          }
          notifyListeners();
        }
        break;
      case 'updateChatRemovedFromList':
        final chat = chats[_int(d['chat_id'])];
        final list = d['chat_list'];
        final listType = list is Map ? list['@type'] : null;
        if (chat != null) {
          if (listType == 'chatListArchive') {
            chat.isArchived = false;
          } else if (listType == 'chatListMain') {
            chat.inMainList = false;
          }
          notifyListeners();
        }
        break;
      case 'updateChatIsMarkedAsUnread':
        final chat = chats[_int(d['chat_id'])];
        if (chat != null) {
          chat.isMarkedAsUnread = d['is_marked_as_unread'] == true;
          notifyListeners();
        }
        break;
      case 'updateChatNotificationSettings':
        final chat = chats[_int(d['chat_id'])];
        final raw = d['notification_settings'];
        if (chat != null && raw is Map) {
          chat.notificationSettings = Map<String, dynamic>.from(raw);
          chat.isMuted = _isMutedSettings(chat.notificationSettings);
          notifyListeners();
        }
        break;
      case 'updateChatReadInbox':
        final chat = chats[_int(d['chat_id'])];
        if (chat != null && d['unread_count'] is num) {
          chat.unreadCount = (d['unread_count'] as num).toInt();
          notifyListeners();
        }
        break;
      case 'updateUser':
        final u = d['user'];
        if (u is Map) {
          final raw = Map<String, dynamic>.from(u);
          _applyUser(raw, notify: false);
          final id = _int(raw['id']);
          if (id != 0 && id == meId) {
            final fid = photoFileIdFrom(raw['profile_photo']);
            if (fid != mePhotoFileId) {
              mePhotoFileId = fid;
              mePhotoPath = '';
              mePhotoRequested = false;
              mePhotoLoading = false;
            }
          }
          notifyListeners();
        }
        break;
      case 'updateFile':
        final file = d['file'];
        if (file is Map) {
          _applyFileUpdate(Map<String, dynamic>.from(file));
          if (_messageCacheChats.isNotEmpty) {
            _dirtyMessageChats.addAll(_messageCacheChats);
          }
        }
        break;
      case 'updateNewMessage':
        final raw = d['message'];
        if (raw is Map) {
          final m = TgMessage.fromRaw(Map<String, dynamic>.from(raw));
          if (m.chatId != 0) {
            _upsertMessage(m);
            final chat = chats[m.chatId];
            if (chat != null) {
              chat.lastText = m.text;
              chat.lastDate = m.date;
              chat.lastMessageId = m.id;
            }
            if (!m.isOutgoing) {
              try {
                onDesktopMessage?.call(m, chat);
              } catch (e) {
                _core.log('desktop notify failed: $e');
              }
            }
            notifyListeners();
            if (!_newMessageController.isClosed) {
              _newMessageController.add(m);
            }
          }
        }
        break;
      case 'updateMessageSendSucceeded':
        final msgRaw = d['message'];
        final oldId = _int(d['old_message_id']);
        if (msgRaw is Map) {
          final m = TgMessage.fromRaw(Map<String, dynamic>.from(msgRaw));
          _replaceMessage(m.chatId, oldId, m);
          final chat = chats[m.chatId];
          if (chat != null) {
            chat.lastText = m.text;
            chat.lastDate = m.date;
            chat.lastMessageId = m.id;
          }
          notifyListeners();
        }
        break;
      case 'updateMessageSendFailed':
        final chatId = _int(d['chat_id']);
        final oldId = _int(d['old_message_id']);
        final list = messages[chatId];
        if (list != null) {
          final i = list.indexWhere((x) => x.id == oldId);
          if (i >= 0) {
            list[i].failed = true;
            list[i].pending = false;
            notifyListeners();
          }
        }
        break;
      case 'updateMessageContent':
        final chatId = _int(d['chat_id']);
        final msgId = _int(d['message_id']);
        final content = d['new_content'];
        final list = messages[chatId];
        if (list != null && content is Map) {
          final i = list.indexWhere((x) => x.id == msgId);
          if (i >= 0) {
            final copy = Map<String, dynamic>.from(content);
            list[i].updateFromContent(copy);
            list[i].rawSource?['content'] = copy;
            // 机器人编辑消息时可能同时替换内联键盘，必须跟着更新，否则点击旧按钮会 DATA_INVALID。
            if (d.containsKey('reply_markup')) {
              final markup = d['reply_markup'];
              list[i].applyReplyMarkup(markup);
              if (markup == null) {
                list[i].rawSource?.remove('reply_markup');
              } else {
                list[i].rawSource?['reply_markup'] = markup;
              }
            }
            _markMessageCacheDirty(chatId);
            notifyListeners();
          }
        }
        break;
      case 'updateMessageEdited':
        final chatId = _int(d['chat_id']);
        final msgId = _int(d['message_id']);
        final list = messages[chatId];
        if (list != null) {
          final i = list.indexWhere((x) => x.id == msgId);
          if (i >= 0) {
            list[i].editDate = _int(d['edit_date']);
            list[i].rawSource?['edit_date'] = list[i].editDate;
            list[i].applyReplyMarkup(d['reply_markup']);
            if (d['reply_markup'] != null) {
              list[i].rawSource?['reply_markup'] = d['reply_markup'];
            }
            _markMessageCacheDirty(chatId);
            notifyListeners();
          }
        }
        break;
      case 'updateMessageReactions':
        final chatId = _int(d['chat_id']);
        final msgId = _int(d['message_id']);
        final list = messages[chatId];
        if (list != null) {
          final i = list.indexWhere((x) => x.id == msgId);
          if (i >= 0) {
            list[i].applyReactions(d['reactions']);
            if (d['reactions'] != null) {
              list[i].rawSource?['reactions'] = d['reactions'];
            }
            _markMessageCacheDirty(chatId);
            notifyListeners();
          }
        }
        break;
      case 'updateMessageIsPinned':
        final chatId = _int(d['chat_id']);
        final msgId = _int(d['message_id']);
        final list = messages[chatId];
        if (list != null) {
          final i = list.indexWhere((x) => x.id == msgId);
          if (i >= 0) {
            list[i].isPinned = d['is_pinned'] == true;
            _markMessageCacheDirty(chatId);
            notifyListeners();
          }
        }
        break;
      case 'updateDeleteMessages':
        final chatId = _int(d['chat_id']);
        final ids = d['message_ids'];
        final list = messages[chatId];
        if (list != null && ids is List) {
          final set = ids.map(_int).toSet();
          list.removeWhere((m) => set.contains(m.id));
          _markMessageCacheDirty(chatId);
          notifyListeners();
        }
        break;
      default:
        break;
    }
    _scheduleChatsCacheSave();
    _scheduleMessageCacheSave();
  }

  int _int(dynamic v) =>
      v is num ? v.toInt() : (v is String ? int.tryParse(v) ?? 0 : 0);

  void _applyUser(Map<String, dynamic> raw, {bool notify = true}) {
    final id = _int(raw['id']);
    if (id <= 0) return;
    final first = (raw['first_name'] as String?) ?? '';
    final last = (raw['last_name'] as String?) ?? '';
    final name = '$first $last'.trim();
    final info = users.putIfAbsent(id, () => TgUserInfo());
    if (name.isNotEmpty) {
      info.name = name;
      userNames[id] = name;
    }
    final fid = photoFileIdFrom(raw['profile_photo']);
    if (fid > 0 && fid != info.photoFileId) {
      info.photoFileId = fid;
      info.photoPath = '';
      info.photoRequested = false;
      info.photoLoading = false;
    }
    if (raw.containsKey('status')) {
      final statusText = formatTdUserStatus(raw['status']);
      if (statusText.isEmpty) {
        userStatusTexts.remove(id);
      } else {
        userStatusTexts[id] = statusText;
      }
    }
    if (notify) notifyListeners();
  }

  bool _isMutedSettings(Map<String, dynamic> settings) {
    final muteFor = settings['mute_for'];
    return muteFor is num && muteFor > 0;
  }

  void _applyPositions(TgChat chat, List<dynamic> positions) {
    for (final p in positions) {
      if (p is! Map) continue;
      final list = p['list'];
      final listType = (list is Map) ? list['@type'] as String? : null;
      final order = _int(p['order']);
      if (listType == 'chatListMain') {
        if (order != 0) {
          chat.inMainList = true;
          chat.isArchived = false;
          chat.order = order;
          chat.pinned = p['is_pinned'] == true;
        } else {
          chat.inMainList = false;
        }
      } else if (listType == 'chatListArchive') {
        if (order != 0) {
          chat.isArchived = true;
          chat.inMainList = false;
          chat.order = order;
          chat.pinned = p['is_pinned'] == true;
        } else {
          chat.isArchived = false;
        }
      }
    }
  }

  List<TgChat> sortedArchivedChats({String query = '', String filter = 'all'}) {
    return sortChatList(
      chats.values,
      query: query,
      filter: filter,
      archived: true,
    );
  }

  int get archivedChatCount => chats.values.where((c) => c.isArchived).length;

  /// wait_email 阶段是否已经提交邮箱、正在等待邮箱验证码。
  bool emailCodeSent = false;

  /// 邮箱验证码的目标邮箱模式与位数（由 TDLib 下发）。
  String emailPattern = '';
  int emailCodeLength = 0;

  void _applyAuthState(Map<String, dynamic> state) {
    final t = (state['@type'] as String?) ?? '';
    if (t != 'authorizationStateReady') {
      // 重新登录后是新的 Telegram 会话，必须重新 registerDevice，不能复用旧会话的注册标记。
      _registeredPushToken = null;
    }
    codeInfo = null;
    passwordHint = null;
    emailCodeSent = false;
    emailPattern = '';
    emailCodeLength = 0;
    switch (t) {
      case 'authorizationStateWaitTdlibParameters':
        authState = 'wait_tdlib';
        break;
      case 'authorizationStateWaitPhoneNumber':
        authState = 'wait_phone';
        break;
      case 'authorizationStateWaitCode':
        authState = 'wait_code';
        codeInfo = state['code_info'] is Map
            ? Map<String, dynamic>.from(state['code_info'] as Map)
            : null;
        break;
      case 'authorizationStateWaitPassword':
        authState = 'wait_password';
        passwordHint = state['password_hint'] as String?;
        break;
      case 'authorizationStateWaitOtherDeviceConfirmation':
        authState = 'wait_other';
        // TDLib 已进入等待扫码确认：即使先前的请求调用已超时，也必须停在扫码页
        qrMode = true;
        qrLink = (state['link'] as String?) ?? '';
        _core.log(
          'wait_other qrMode=$qrMode link=${qrLink.length > 24 ? qrLink.substring(0, 24) : qrLink}...',
        );
        break;
      case 'authorizationStateWaitEmailAddress':
        authState = 'wait_email';
        emailCodeSent = false;
        break;
      case 'authorizationStateWaitEmailCode':
        authState = 'wait_email';
        emailCodeSent = true;
        final info = state['code_info'];
        if (info is Map) {
          emailPattern = ((info['email_address_pattern'] as String?) ?? '')
              .trim();
          if (info['length'] is num) {
            emailCodeLength = (info['length'] as num).toInt();
          }
        }
        break;
      case 'authorizationStateWaitRegistration':
        authState = 'wait_registration';
        break;
      case 'authorizationStateReady':
        authState = 'ready';
        qrMode = false;
        qrLink = '';
        break;
      case 'authorizationStateLoggingOut':
        authState = 'logging_out';
        break;
      case 'authorizationStateClosing':
        authState = 'closing';
        qrMode = false;
        break;
      case 'authorizationStateClosed':
        authState = 'closed';
        qrMode = false;
        qrLink = '';
        break;
      default:
        authState = t;
    }
    notifyListeners();
    if (authState == 'ready') {
      _kickReady();
    } else if (authState == 'wait_phone') {
      _chatsLoaded = false;
      _readyRetryTimer?.cancel();
      _readyRetryTimer = null;
      if (_uiLoadedFromCache || chats.isNotEmpty || messages.isNotEmpty) {
        _resetUiStateAfterLogout();
        unawaited(_clearUiCacheOnLogout());
      }
    }
  }

  void _kickReady() {
    if (_disposed || _onReadyRunning || authState != 'ready') return;
    unawaited(_onReady());
  }

  void _scheduleReadyRetry() {
    if (_disposed || _readyRetryTimer != null) return;
    _readyRetryTimer = Timer(const Duration(seconds: 4), () {
      _readyRetryTimer = null;
      _kickReady();
    });
  }

  Future<void> _onReady() async {
    if (_onReadyRunning || _disposed) return;
    _onReadyRunning = true;
    lastError = null;
    notifyListeners();
    try {
      // 先加载会话列表：Rust 端从 dialogs 返回的 self 用户直接识别当前账号，
      // 随后 getMe 可立即命中缓存，不再排在一个 5 秒超时请求上。
      if (!_chatsLoaded) {
        try {
          await invoke('loadChats', {
            'chat_list': {'@type': 'chatListMain'},
            'limit': 200,
          }, const Duration(seconds: 50));
          _chatsLoaded = true;
        } catch (e) {
          // 404 = 已全部加载，属正常；已有会话时也视为加载成功。
          if (e is TgApiException && e.code == 404) _chatsLoaded = true;
          if (chats.isNotEmpty) _chatsLoaded = true;
        }
      }
      if (meId == 0) {
        try {
          final me = await invoke('getMe', null, const Duration(seconds: 30));
          if (me['@type'] == 'user') {
            meId = _int(me['id']);
            final first = (me['first_name'] as String?) ?? '';
            final last = (me['last_name'] as String?) ?? '';
            meName = '$first $last'.trim();
            mePhone = (me['phone_number'] as String?) ?? '';
            final fid = photoFileIdFrom(me['profile_photo']);
            if (fid != mePhotoFileId) {
              mePhotoFileId = fid;
              mePhotoPath = '';
              mePhotoRequested = false;
              mePhotoLoading = false;
            }
          }
        } catch (_) {}
      }
      if (!_chatsLoaded || meId == 0) {
        _scheduleReadyRetry();
      } else {
        _schedulePrefetchCache();
      }
    } finally {
      _onReadyRunning = false;
      if (!_disposed) notifyListeners();
    }
  }

  // ─────────────── auth actions ───────────────

  String get codeTypeHint {
    final t = codeInfo?['type'];
    final type = (t is Map) ? t['@type'] as String? : null;
    switch (type) {
      case 'authenticationCodeTypeTelegramMessage':
        return '验证码已发送到你的 Telegram 客户端';
      case 'authenticationCodeTypeSms':
        return '验证码已通过短信发送';
      case 'authenticationCodeTypeCall':
        return '验证码将通过电话语音播报';
      case 'authenticationCodeTypeFlashCall':
        return '请接听来电，输入来电显示号码的后几位';
      case 'authenticationCodeTypeFragment':
        return '验证码已发送到 Fragment';
      default:
        return '验证码已发送';
    }
  }

  Future<void> setPhone(String phone) async {
    await invokeChecked('setAuthenticationPhoneNumber', {
      'phone_number': phone,
      'settings': {
        '@type': 'phoneNumberAuthenticationSettings',
        'allow_flash_call': false,
        'is_current_phone_number': true,
        'allow_sms_retriever_api': false,
      },
    });
  }

  Future<void> checkCode(String code) async {
    await invokeChecked('checkAuthenticationCode', {'code': code});
  }

  Future<void> registerUser(String firstName, String lastName) async {
    final f = firstName.trim();
    if (f.isEmpty) throw Exception('请输入名字');
    await invokeChecked('registerUser', {
      'first_name': f,
      'last_name': lastName.trim(),
    }, const Duration(seconds: 30));
  }

  Future<void> resendCode() async {
    await invokeChecked(
      'resendAuthenticationCode',
      null,
      const Duration(seconds: 15),
    );
  }

  Future<void> checkPassword(String password) async {
    await invokeChecked('checkAuthenticationPassword', {'password': password});
  }

  /// 邮箱登录第一步：提交邮箱地址，TDLib 随后进入 wait_email 验证码阶段。
  Future<void> setEmail(String email) async {
    final trimmed = email.trim();
    if (trimmed.isEmpty) throw Exception('请输入邮箱地址');
    emailCodeSent = true;
    notifyListeners();
    try {
      await invokeChecked('setAuthenticationEmailAddress', {
        'email_address': trimmed,
      });
    } catch (_) {
      emailCodeSent = false;
      notifyListeners();
      rethrow;
    }
  }

  /// 邮箱登录第二步：提交邮箱收到的验证码。
  Future<void> checkEmailCode(String code) async {
    final trimmed = code.trim();
    if (trimmed.isEmpty) throw Exception('请输入邮箱验证码');
    await invokeChecked('checkAuthenticationEmailCode', {
      'code': {'@type': 'emailAddressAuthenticationCode', 'code': trimmed},
    });
  }

  /// 演示模式扫码页展示的二维码内容（真实模式由 TDLib 下发 tg://login?token=...）
  static const String demoQrLink =
      'tg://login?token=TmFnaWdyYW1fRGVtb19RckxvZ2luX1Rva2VuXzIwMjYxMjI0';

  /// 请求扫码登录（需在 wait_phone 状态下调用；演示模式直接模拟下发二维码）。
  ///
  /// TDLib 随后会推送 `authorizationStateWaitOtherDeviceConfirmation`，其 `link` 字段即
  /// 二维码内容；二维码过期时 TDLib 会再次推送同类型 update 带来新链接。手机端确认后
  /// 授权状态直接变为 `authorizationStateReady`，走和手机号登录相同的 _onReady 流程。
  Future<void> requestQrLogin() async {
    qrMode = true;
    qrLink = '';
    lastError = null;
    notifyListeners();
    _core.log('request qr login demo=$demo state=$authState');
    if (demo) {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      if (_disposed || !qrMode) return;
      authState = 'wait_other';
      qrLink = demoQrLink;
      _core.log('demo qr link ready');
      notifyListeners();
      return;
    }
    try {
      await invokeChecked('requestQrCodeAuthentication', {
        'other_user_ids': <int>[],
      }, const Duration(seconds: 20));
      notifyListeners();
    } catch (e) {
      // 请求可能因网络较慢而先超时，此时不要退出扫码页：
      // 连接恢复后服务端仍会推送 authorizationStateWaitOtherDeviceConfirmation。
      if (e is TgApiException && e.code == 408) {
        _core.log(
          'qr request still pending (timeout), keep waiting for TDLib push state=$authState',
        );
        notifyListeners();
        return;
      }
      qrMode = false;
      qrLink = '';
      notifyListeners();
      rethrow;
    }
  }

  /// 演示模式：模拟手机端扫码并确认，直接进入已登录状态（会话数据已预先种好）。
  void confirmDemoQrLogin() {
    if (!demo || !qrMode) return;
    qrMode = false;
    qrLink = '';
    lastError = null;
    authState = 'ready';
    _core.log('demo qr confirmed -> ready');
    notifyListeners();
  }

  /// 演示模式：从扫码页返回手机号登录。
  void cancelDemoQrLogin() {
    if (!demo || !qrMode) return;
    qrMode = false;
    qrLink = '';
    authState = 'wait_phone';
    notifyListeners();
  }

  Future<void> logout() async {
    try {
      await invoke('logOut', null, const Duration(seconds: 10));
    } catch (_) {}
    // TDLib 的 logOut 会异步走到 authorizationStateClosed；必须等它真正落盘后再销毁 client，
    // 否则新 client 会继承“正在销毁登录密钥”的状态并直接 closed，导致切不回手机号登录。
    for (
      var i = 0;
      i < 200 && authState != 'closed' && authState != 'error';
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await _clearUiCacheOnLogout();
    _resetUiStateAfterLogout();
    _core.log('logout wait done state=$authState');
  }

  // ─────────────── chats / messages ───────────────

  List<TgChat> sortedChats({String query = '', String filter = 'all'}) {
    return sortChatList(chats.values, query: query, filter: filter);
  }

  List<TgMessage> messagesOf(int chatId) => messages[chatId] ?? const [];

  /// 拉取当前会话更早的一页历史消息；返回是否可能还有更早消息。
  Future<bool> loadOlderMessages(int chatId, {int limit = 50}) async {
    if (demo || limit <= 0) return false;
    // 同一会话正在翻页时不能把“忙碌”当成“没有更早消息”，返回 true 让界面稍后重试。
    if (_historyLoading.contains(chatId)) return true;
    final list = messages[chatId];
    if (list == null || list.isEmpty) return false;
    final oldestId = list.first.id;
    if (oldestId <= 0) return false;
    _historyLoading.add(chatId);
    _pauseAvatars();
    try {
      final res = await invokeChecked('getChatHistory', {
        'chat_id': chatId,
        'from_message_id': oldestId,
        'offset': 0,
        'limit': limit,
        'only_local': false,
      }, const Duration(seconds: 50));
      final rawMsgs = res['messages'];
      final before = list.length;
      if (rawMsgs is List) {
        for (final raw in rawMsgs.reversed) {
          if (raw is Map) {
            final m = TgMessage.fromRaw(Map<String, dynamic>.from(raw));
            if (m.id > 0) _upsertMessage(m);
          }
        }
      }
      final grew = (messages[chatId]?.length ?? before) > before;
      notifyListeners();
      final returned = rawMsgs is List ? rawMsgs.length : 0;
      return chatHistoryPageHasMore(returnedCount: returned, grew: grew);
    } catch (e) {
      lastError = e.toString();
      return true;
    } finally {
      _historyLoading.remove(chatId);
      _resumeAvatars();
    }
  }

  Future<void> openChat(int chatId) async {
    if (demo) {
      final chat = chats[chatId];
      if (chat != null && chat.hasUnread) {
        chat.unreadCount = 0;
        chat.isMarkedAsUnread = false;
        notifyListeners();
      }
      return;
    }
    final store = _store;
    _rememberMessageCacheChat(chatId);
    _prefetchAttempted.add(chatId);
    if (messages[chatId] == null || messages[chatId]!.isEmpty) {
      final cached = store?.readMessagesSync(chatId) ?? const <TgMessage>[];
      if (cached.isNotEmpty) {
        messages[chatId] = cached.toList();
        notifyListeners();
      }
    }
    _pauseAvatars();
    try {
      try {
        final res = await invokeChecked('getChatHistory', {
          'chat_id': chatId,
          'from_message_id': 0,
          'offset': 0,
          'limit': 60,
          'only_local': false,
        }, const Duration(seconds: 50));
        final rawMsgs = res['messages'];
        if (rawMsgs is List) {
          for (final raw in rawMsgs.reversed) {
            if (raw is Map) {
              _upsertMessage(TgMessage.fromRaw(Map<String, dynamic>.from(raw)));
            }
          }
        }
        final chat = chats[chatId];
        final list = messages[chatId];
        if (chat != null) {
          if (list != null && list.isNotEmpty) {
            final ids = list
                .where((m) => !m.isOutgoing)
                .map((m) => m.id)
                .take(40)
                .toList();
            if (ids.isNotEmpty) {
              // 标记已读；老版本 TDLib 可能没有该方法，忽略失败
              unawaited(
                invoke('viewMessages', {
                  'chat_id': chatId,
                  'message_ids': ids,
                  'source': {'@type': 'messageSourceChatHistory'},
                  'force_read': true,
                }, const Duration(seconds: 8)).then((_) {}, onError: (_) {}),
              );
            }
          }
          if (chat.isMarkedAsUnread) {
            unawaited(
              invoke('toggleChatIsMarkedAsUnread', {
                'chat_id': chatId,
                'is_marked_as_unread': false,
              }, const Duration(seconds: 8)).then((_) {}, onError: (_) {}),
            );
          }
          chat.unreadCount = 0;
          chat.isMarkedAsUnread = false;
        }
        notifyListeners();
      } catch (e) {
        lastError = e.toString();
        notifyListeners();
      }
    } finally {
      _resumeAvatars();
    }
  }

  /// 仅拉取当前会话最新一小段消息并合并，用于会话页打开期间的实时兜底刷新。
  /// 不改已读状态、不暂停头像，也不清空已经加载的更早历史；有本地待发送消息时跳过，
  /// 避免服务端消息与本地临时消息短暂重复。
  Future<bool> syncChatLatest(int chatId) async {
    if (demo || chatId == 0 || !isReady) return false;
    final current = messages[chatId];
    if (current != null && current.any((m) => m.pending || m.id < 0)) {
      return false;
    }
    if (!_latestSyncBusy.add(chatId)) return false;
    try {
      final res = await invokeChecked('getChatHistory', {
        'chat_id': chatId,
        'from_message_id': 0,
        'offset': 0,
        'limit': 30,
        'only_local': false,
      }, const Duration(seconds: 12));
      final rawMsgs = res['messages'];
      if (rawMsgs is! List) return false;
      var changed = false;
      for (final raw in rawMsgs.reversed) {
        if (raw is Map) {
          final m = TgMessage.fromRaw(Map<String, dynamic>.from(raw));
          if (m.chatId != chatId) continue;
          if (_upsertMessage(m)) changed = true;
        }
      }
      if (changed) notifyListeners();
      return changed;
    } catch (_) {
      return false;
    } finally {
      _latestSyncBusy.remove(chatId);
    }
  }

  /// 打开会话并加载包含指定消息的一段历史，供 t.me/频道/帖子 链接定位。
  Future<void> openChatAtMessage(int chatId, int messageId) async {
    if (demo) return;
    _pauseAvatars();
    try {
      await openChat(chatId);
      try {
        final res = await invokeChecked('getChatHistory', {
          'chat_id': chatId,
          // 协议层 offset_id 为“小于该 id”，加 1 才会把目标帖子本身包含进返回结果。
          'from_message_id': messageId + 1,
          'offset': 0,
          'limit': 40,
          'only_local': false,
        }, const Duration(seconds: 50));
        final rawMsgs = res['messages'];
        if (rawMsgs is List) {
          for (final raw in rawMsgs.reversed) {
            if (raw is Map) {
              _upsertMessage(TgMessage.fromRaw(Map<String, dynamic>.from(raw)));
            }
          }
        }
        notifyListeners();
      } catch (e) {
        lastError = e.toString();
        notifyListeners();
      }
    } finally {
      _resumeAvatars();
    }
  }

  /// 解析 t.me / telegram.me / tg:// 链接到本账号可见的会话 id，不在这里加载历史。
  /// 公开用户名走 searchPublicChat；私有链接按 -100<channelId> 取会话；
  /// 返回 null 表示账号无法访问（未加入私有频道 / 用户名不存在等）。
  /// 真正的会话打开与消息定位交给 ChatView 的 openChat / openChatAtMessage，避免重复请求。
  Future<TelegramLinkRoute?> resolveTelegramLink(
    TelegramLinkTarget target,
  ) async {
    if (demo) return null;
    lastError = null;
    var chatId = target.chatId;
    if (chatId == null && target.username != null) {
      try {
        final raw = await invokeChecked('searchPublicChat', {
          'username': target.username!,
        }, const Duration(seconds: 50));
        if (raw['@type'] == 'chat' && raw['id'] is num) {
          final chat = TgChat.fromRaw(Map<String, dynamic>.from(raw));
          if (chat.id != 0) {
            chats[chat.id] = chat;
            chatId = chat.id;
          }
        }
        if (chatId == null) lastError = '未找到该频道或用户名';
      } catch (e) {
        lastError = e.toString().replaceFirst('Exception: ', '');
      }
    } else if (chatId != null && !chats.containsKey(chatId)) {
      try {
        final raw = await invokeChecked('getChat', {
          'chat_id': chatId,
        }, const Duration(seconds: 20));
        if (raw['@type'] == 'chat' && raw['id'] is num) {
          final chat = TgChat.fromRaw(Map<String, dynamic>.from(raw));
          if (chat.id != 0) {
            chats[chat.id] = chat;
            chatId = chat.id;
          } else {
            chatId = null;
            lastError = '会话不存在或尚未加入';
          }
        } else {
          chatId = null;
          lastError = '会话不存在或尚未加入';
        }
      } catch (e) {
        lastError = e.toString().replaceFirst('Exception: ', '');
        chatId = null;
      }
    }
    notifyListeners();
    if (chatId == null || chatId == 0) return null;
    return TelegramLinkRoute(chatId: chatId, messageId: target.messageId);
  }

  /// 按用户名搜索公开用户或频道并返回会话 id，用于「加好友」。
  Future<int?> searchPublicChatByUsername(String username) async {
    final clean = username
        .trim()
        .replaceFirst(RegExp(r'^@'), '')
        .replaceFirst(RegExp(r'^https?://t\.me/', caseSensitive: false), '');
    if (clean.isEmpty) return null;
    if (demo) {
      lastError = '演示模式不支持搜索用户';
      return null;
    }
    try {
      final raw = await invokeChecked('searchPublicChat', {
        'username': clean,
      }, const Duration(seconds: 50));
      if (raw['@type'] == 'chat' && raw['id'] is num) {
        final chat = TgChat.fromRaw(Map<String, dynamic>.from(raw));
        chats[chat.id] = chat;
        notifyListeners();
        return chat.id;
      }
      lastError = '未找到该用户';
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
    }
    return null;
  }

  /// 向 Telegram 注册 / 更新 FCM 推送 Token；连接未就绪时先记住，等 stateReady 后补发。
  Future<void> registerPushToken(String token) async {
    final trimmed = token.trim();
    if (trimmed.isEmpty) return;
    _pushToken = trimmed;
    if (demo || connectionState != 'connectionStateReady') return;
    if (_registeredPushToken == trimmed) return;
    try {
      final secret = await FcmBridge.instance.fetchPushSecret();
      final encrypted = secret != null && secret.length == 512;
      await invokeChecked('registerDevice', {
        'device_token': {
          '@type': 'deviceTokenFirebaseCloudMessaging',
          'token': trimmed,
          'encrypt': encrypted,
          'secret': secret ?? '',
        },
        'other_user_ids': <int>[],
      }, const Duration(seconds: 50));
      _registeredPushToken = trimmed;
      pushRegistrationError = null;
      notifyListeners();
    } catch (e) {
      pushRegistrationError = e.toString().replaceFirst('Exception: ', '');
      notifyListeners();
    }
  }

  /// 联系人页副标题：当前私聊对应 Telegram 用户的上线状态文案。
  String contactStatusText(int chatId) {
    final uid = contactUserIds[chatId];
    if (uid == null) return '';
    return userStatusTexts[uid] ?? '';
  }

  /// 加载联系人：真实模式调 getContacts，再把每个用户映射到私聊会话。
  Future<void> loadContacts({bool force = false}) async {
    if (demo) {
      contactChatIds
        ..clear()
        ..addAll(
          chats.values
              .where((c) => c.isPrivate && c.id != savedMessagesChatId)
              .map((c) => c.id),
        );
      contactsLoaded = true;
      contactsLoading = false;
      contactsError = null;
      notifyListeners();
      return;
    }
    if (contactsLoading || (contactsLoaded && !force)) return;
    contactsLoading = true;
    contactsError = null;
    notifyListeners();
    try {
      final raw = await invokeChecked(
        'getContacts',
        null,
        const Duration(seconds: 50),
      );
      final users = raw['users'] is List ? raw['users'] as List : const [];
      final ids = <int>{};
      contactUsernames.clear();
      for (final item in users) {
        if (item is! Map) continue;
        final uid = _int(item['id']);
        if (uid <= 0) continue;
        final userRaw = Map<String, dynamic>.from(item);
        final first = (userRaw['first_name'] as String?) ?? '';
        final last = (userRaw['last_name'] as String?) ?? '';
        final name = '$first $last'.trim();
        if (name.isNotEmpty) userNames[uid] = name;
        final phone = ((userRaw['phone_number'] as String?) ?? '').trim();
        final username = activeUsernameFromUser(userRaw);
        userStatusTexts[uid] = formatTdUserStatus(userRaw['status']);
        try {
          final chatRaw = await invokeChecked('createPrivateChat', {
            'user_id': uid,
            'force': false,
          }, const Duration(seconds: 20));
          if (chatRaw['@type'] == 'chat' && chatRaw['id'] is num) {
            final chat = TgChat.fromRaw(Map<String, dynamic>.from(chatRaw));
            chats[chat.id] = chat;
            ids.add(chat.id);
            contactUserIds[chat.id] = uid;
            if (phone.isNotEmpty) contactPhones[chat.id] = phone;
            if (username.isNotEmpty) contactUsernames[chat.id] = username;
          }
        } catch (_) {
          // 单个联系人会话获取失败不影响其余联系人展示。
        }
      }
      contactChatIds
        ..clear()
        ..addAll(ids);
      contactsLoaded = true;
      if (ids.isEmpty) {
        contactsError = '当前账号还没有已同步的 Telegram 联系人，可点右上角「新建」添加，或稍后下拉刷新';
      }
    } catch (e) {
      // 拉取失败时不要用普通私聊会话冒充联系人；首次失败保持空列表，后续失败保留上次成功结果。
      contactsLoaded = true;
      contactsError = e.toString().replaceFirst('Exception: ', '');
    } finally {
      contactsLoading = false;
      notifyListeners();
    }
  }

  /// 通过手机号导入联系人并打开私聊，返回会话 id。失败时写入 [lastError]。
  Future<int?> addContactByPhone({
    required String phone,
    String firstName = '',
    String lastName = '',
  }) async {
    final normalized = normalizeContactPhone(phone);
    if (!isValidContactPhone(normalized)) {
      lastError = '请输入有效手机号，包含国家代码';
      return null;
    }
    final first = firstName.trim();
    final last = lastName.trim();
    if (demo) {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final existing = chats.values.where(
        (c) => c.title == '$first $last'.trim() && c.isPrivate,
      );
      if (existing.isNotEmpty) {
        contactChatIds.add(existing.first.id);
        contactPhones[existing.first.id] = normalized;
        notifyListeners();
        return existing.first.id;
      }
      final id = -800000 - chats.length;
      final title = '$first $last'.trim().isEmpty
          ? normalized
          : '$first $last'.trim();
      final chat = TgChat(
        id: id,
        title: title,
        type: 'private',
        order: -chats.length,
        lastText: '联系人已添加',
        lastDate: now,
      );
      chats[id] = chat;
      contactChatIds.add(id);
      contactPhones[id] = normalized;
      notifyListeners();
      return id;
    }
    try {
      final imported = await invokeChecked('importContacts', {
        'contacts': [
          {
            '@type': 'importedContact',
            'phone_number': normalized,
            'first_name': first,
            'last_name': last,
            'note': {
              '@type': 'formattedText',
              'text': '',
              'entities': <Object>[],
            },
          },
        ],
      }, const Duration(seconds: 30));
      final userIds = imported['user_ids'] is List
          ? imported['user_ids'] as List
          : const [];
      var userId = 0;
      for (final value in userIds) {
        final id = value is num ? value.toInt() : 0;
        if (id > 0) {
          userId = id;
          break;
        }
      }
      if (userId <= 0) {
        lastError = '该手机号未注册 Telegram';
        return null;
      }
      final chatRaw = await invokeChecked('createPrivateChat', {
        'user_id': userId,
        'force': true,
      }, const Duration(seconds: 50));
      if (chatRaw['@type'] != 'chat' || chatRaw['id'] is! num) {
        lastError = '联系人已导入，但打开会话失败';
        await loadContacts(force: true);
        return null;
      }
      final chat = TgChat.fromRaw(Map<String, dynamic>.from(chatRaw));
      chats[chat.id] = chat;
      contactChatIds.add(chat.id);
      contactUserIds[chat.id] = userId;
      contactPhones[chat.id] = normalized;
      contactsLoaded = true;
      notifyListeners();
      unawaited(loadContacts(force: true));
      return chat.id;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return null;
    }
  }

  /// 从 Telegram 联系人列表移除该私聊对应的用户；不删除聊天记录。
  Future<bool> removeContactByChat(int chatId) async {
    if (demo) {
      contactChatIds.remove(chatId);
      contactUserIds.remove(chatId);
      contactPhones.remove(chatId);
      contactUsernames.remove(chatId);
      notifyListeners();
      return true;
    }
    try {
      final chatRaw = await invokeChecked('getChat', {
        'chat_id': chatId,
      }, const Duration(seconds: 20));
      final type = chatRaw['type'];
      var userId = 0;
      if (type is Map && type['user_id'] is num) {
        userId = (type['user_id'] as num).toInt();
      }
      if (userId <= 0) {
        lastError = '该会话不是私聊联系人';
        return false;
      }
      await invokeChecked('removeContacts', {
        'user_ids': [userId],
      }, const Duration(seconds: 50));
      contactChatIds.remove(chatId);
      contactUserIds.remove(chatId);
      contactPhones.remove(chatId);
      contactUsernames.remove(chatId);
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  /// 新建超级群组或频道，返回新会话 id。
  Future<int?> createGroupOrChannel(
    String title, {
    required bool isChannel,
  }) async {
    final clean = title.trim();
    if (clean.isEmpty) return null;
    if (demo) {
      final id = -900000 - chats.length;
      chats[id] = TgChat(
        id: id,
        title: clean,
        type: isChannel ? 'channel' : 'group',
        order: -chats.length,
        lastText: isChannel ? '已创建频道' : '已创建群组',
        lastDate: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      );
      notifyListeners();
      return id;
    }
    try {
      final raw = await invokeChecked('createNewSupergroupChat', {
        'title': clean,
        'is_forum': false,
        'is_channel': isChannel,
        'description': '',
        'location': null,
        'message_auto_delete_time': 0,
        'for_import': false,
      }, const Duration(seconds: 30));
      if (raw['@type'] == 'chat' && raw['id'] is num) {
        final chat = TgChat.fromRaw(Map<String, dynamic>.from(raw));
        chats[chat.id] = chat;
        notifyListeners();
        return chat.id;
      }
      lastError = '创建失败';
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
    }
    return null;
  }

  /// 根据用户名创建私密聊天（Secret Chat），返回新会话 id。
  Future<int?> createSecretChatWithUsername(String username) async {
    final chatId = await searchPublicChatByUsername(username);
    if (chatId == null) return null;
    if (demo) return chatId;
    try {
      final chatRaw = chats[chatId];
      var userId = 0;
      if (chatRaw != null) {
        final raw = await invokeChecked('getChat', {
          'chat_id': chatId,
        }, const Duration(seconds: 20));
        final type = raw['type'];
        if (type is Map &&
            type['@type'] == 'chatTypePrivate' &&
            type['user_id'] is num) {
          userId = (type['user_id'] as num).toInt();
        }
      }
      if (userId == 0) {
        lastError = '该会话不是普通用户，无法创建私密聊天';
        return null;
      }
      final raw = await invokeChecked('createNewSecretChat', {
        'user_id': userId,
      }, const Duration(seconds: 30));
      if (raw['@type'] == 'chat' && raw['id'] is num) {
        final chat = TgChat.fromRaw(Map<String, dynamic>.from(raw));
        chats[chat.id] = chat;
        notifyListeners();
        return chat.id;
      }
      lastError = '创建私密聊天失败';
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
    }
    return null;
  }

  // ─────────────── 会话资料、成员管理与个人资料 ───────────────

  /// 获取会话资料：私聊显示用户名 · 手机号 · 简介；群组与频道显示说明 · 成员数 ·
  /// 邀请链接与最近成员列表。失败返回 null 并写入 lastError。
  Future<TgChatInfo?> fetchChatInfo(int chatId) async {
    final chat = chats[chatId];
    if (chat == null) {
      lastError = '会话不存在';
      return null;
    }
    if (demo) {
      final members = <TgChatMember>[];
      if (chat.isGroup || chat.isChannel) {
        members.addAll([
          TgChatMember(
            userId: 1,
            name: meName,
            username: '@rinagi',
            statusLabel: '群主',
          ),
          const TgChatMember(
            userId: 9001,
            name: 'Alice',
            username: '@alice',
            statusLabel: '管理员',
          ),
          const TgChatMember(userId: 9002, name: 'Bob', username: '@bob'),
        ]);
        for (final m in chats.values) {
          if (!m.isPrivate) continue;
          if (members.any((e) => e.name == m.title)) continue;
          members.add(
            TgChatMember(
              userId: contactUserIds[m.id] ?? 9000 + members.length,
              name: m.title,
              username: '@${m.title.toLowerCase().replaceAll(' ', '_')}',
            ),
          );
        }
        members.addAll(_demoExtraMembers[chatId] ?? const []);
      }
      return TgChatInfo(
        chatId: chatId,
        title: chat.title,
        typeLabel: chat.typeLabel,
        isChannel: chat.isChannel,
        username: chat.isPrivate ? '@${chat.title.toLowerCase()}' : '',
        phone:
            contactPhones[chatId] ??
            (chat.isPrivate ? '+86 138 0000 0000' : ''),
        bio: chat.isPrivate ? '喜欢摄影与跨平台工具。' : '',
        description:
            _demoDescriptions[chatId] ??
            (chat.isChannel ? '频道简介示例。' : (chat.isGroup ? '群组简介示例。' : '')),
        memberCount: chat.isPrivate ? 0 : members.length,
        inviteLink: _demoInviteLinks[chatId] ?? '',
        isMember: true,
        canManage: true,
        isSelf: false,
        isBlocked:
            chat.isPrivate &&
            (_demoBlockedUserIds.contains(chatId) ||
                _demoBlockedUserIds.contains(contactUserIds[chatId] ?? 0)),
        members: members,
      );
    }
    try {
      final raw = await invokeChecked('getChat', {
        'chat_id': chatId,
      }, const Duration(seconds: 20));
      final type = raw['type'] is Map
          ? Map<String, dynamic>.from(raw['type'] as Map)
          : <String, dynamic>{};
      final info = TgChatInfo(
        chatId: chatId,
        title: ((raw['title'] as String?) ?? chat.title).trim(),
        typeLabel: tdChatTypeLabel(type),
        isChannel:
            type['@type'] == 'chatTypeSupergroup' && type['is_channel'] == true,
      );
      switch (type['@type']) {
        case 'chatTypePrivate':
        case 'chatTypeSecret':
          final userId = _int(type['user_id']);
          info.isMember = true;
          info.isSelf = userId > 0 && userId == meId;
          if (userId > 0) {
            try {
              final user = await invokeChecked('getUser', {
                'user_id': userId,
              }, const Duration(seconds: 15));
              final name = tdUserDisplayName(user);
              if (name.isNotEmpty) info.title = name;
              info.username = tdUserUsername(user);
              info.phone = ((user['phone_number'] as String?) ?? '').trim();
            } catch (_) {}
            try {
              final full = await invokeChecked('getUserFullInfo', {
                'user_id': userId,
              }, const Duration(seconds: 15));
              info.bio = tdFormattedText(full['bio']);
              info.isBlocked = full['is_blocked'] == true;
            } catch (_) {}
          }
          break;
        case 'chatTypeBasicGroup':
          final groupId = _int(type['basic_group_id']);
          if (groupId > 0) {
            try {
              final group = await invokeChecked('getBasicGroup', {
                'basic_group_id': groupId,
              }, const Duration(seconds: 15));
              info.memberCount = _int(group['member_count']);
              info.isMember = tdMemberStatusIsMember(group['status']);
              info.canManage = tdMemberStatusCanManage(group['status']);
            } catch (_) {}
            try {
              final full = await invokeChecked('getBasicGroupFullInfo', {
                'basic_group_id': groupId,
              }, const Duration(seconds: 20));
              info.description = ((full['description'] as String?) ?? '')
                  .trim();
              final link = full['invite_link'];
              if (link is Map) {
                info.inviteLink = ((link['invite_link'] as String?) ?? '')
                    .trim();
              }
              final rawMembers = full['members'];
              if (rawMembers is List) {
                final lookup = await _loadMemberUsers(rawMembers);
                info.members = parseTdChatMembers(
                  rawMembers,
                  userLookup: lookup,
                );
              }
            } catch (_) {}
          }
          break;
        case 'chatTypeSupergroup':
          final groupId = _int(type['supergroup_id']);
          info.supergroupId = groupId > 0 ? groupId : 0;
          if (groupId > 0) {
            try {
              final group = await invokeChecked('getSupergroup', {
                'supergroup_id': groupId,
              }, const Duration(seconds: 15));
              info.memberCount = _int(group['member_count']);
              info.isChannel = group['is_channel'] == true;
              info.isMember = tdMemberStatusIsMember(group['status']);
              info.canManage = tdMemberStatusCanManage(group['status']);
            } catch (_) {}
            try {
              final full = await invokeChecked('getSupergroupFullInfo', {
                'supergroup_id': groupId,
              }, const Duration(seconds: 20));
              final desc = ((full['description'] as String?) ?? '').trim();
              if (desc.isNotEmpty) info.description = desc;
              final count = _int(full['member_count']);
              if (count > 0) info.memberCount = count;
              final link = full['invite_link'];
              if (link is Map) {
                info.inviteLink = ((link['invite_link'] as String?) ?? '')
                    .trim();
              }
            } catch (_) {}
            try {
              final page = await loadSupergroupMembersPage(
                groupId,
                offset: 0,
                limit: 200,
              );
              info.members = page.members;
              if (page.totalCount > info.memberCount) {
                info.memberCount = page.totalCount;
              }
              info.membersNextOffset = page.nextOffset;
              info.hasMoreMembers = page.hasMore;
            } catch (_) {}
          }
          break;
      }
      notifyListeners();
      return info;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return null;
    }
  }

  /// 分页读取超级群组成员；Rust 响应会一并带回本页用户资料，避免逐个 getUser。
  Future<TgChatMembersPage> loadSupergroupMembersPage(
    int supergroupId, {
    int offset = 0,
    int limit = 200,
  }) async {
    if (demo || supergroupId <= 0) {
      return TgChatMembersPage(
        members: const [],
        totalCount: 0,
        nextOffset: offset,
      );
    }
    final res = await invokeChecked('getSupergroupMembers', {
      'supergroup_id': supergroupId,
      'filter': {'@type': 'supergroupMembersFilterRecent'},
      'offset': offset,
      'limit': limit,
    }, const Duration(seconds: 50));
    final rawMembers = res['members'] is List
        ? res['members'] as List
        : const <dynamic>[];
    final lookup = <int, Map<String, dynamic>>{};
    final rawUsers = res['users'];
    if (rawUsers is List) {
      for (final raw in rawUsers) {
        if (raw is! Map) continue;
        final map = Map<String, dynamic>.from(raw);
        final id = _int(map['id']);
        if (id <= 0) continue;
        lookup[id] = map;
        _applyUser(map, notify: false);
      }
    }
    var members = parseTdChatMembers(rawMembers, userLookup: lookup);
    if (lookup.isEmpty && members.isNotEmpty) {
      final fallback = await _loadMemberUsers(rawMembers);
      if (fallback.isNotEmpty) {
        members = parseTdChatMembers(rawMembers, userLookup: fallback);
      }
    }
    final total = _int(res['total_count']);
    final nextOffset = offset + rawMembers.length;
    final resolvedTotal = total > 0 ? total : nextOffset;
    return TgChatMembersPage(
      members: members,
      totalCount: resolvedTotal,
      nextOffset: nextOffset,
      hasMore:
          rawMembers.isNotEmpty &&
          rawMembers.length >= limit &&
          nextOffset < resolvedTotal,
    );
  }

  /// 为成员列表批量读取用户昵称与头像，最多取前 30 个成员，失败时保持占位。
  Future<Map<int, Map<String, dynamic>>> _loadMemberUsers(
    List<dynamic> rawMembers,
  ) async {
    final ids = <int>[];
    for (final item in rawMembers) {
      if (item is! Map) continue;
      final sender = item['member_id'];
      if (sender is! Map || sender['@type'] != 'messageSenderUser') continue;
      final id = _int(sender['user_id']);
      if (id > 0 && !ids.contains(id)) ids.add(id);
      if (ids.length >= 30) break;
    }
    final out = <int, Map<String, dynamic>>{};
    await Future.wait(
      ids.map((id) async {
        try {
          final user = await invokeChecked('getUser', {
            'user_id': id,
          }, const Duration(seconds: 10));
          final map = Map<String, dynamic>.from(user);
          out[id] = map;
          _applyUser(map, notify: false);
          unawaited(downloadUserAvatar(id));
        } catch (_) {}
      }),
    );
    return out;
  }

  /// 创建并返回一个新的群组或频道邀请链接。
  Future<String?> createInviteLinkForChat(int chatId) async {
    if (chats[chatId] == null) {
      lastError = '会话不存在';
      return null;
    }
    if (demo) {
      final link = 'https://t.me/+NagigramDemo${chatId.abs()}';
      _demoInviteLinks[chatId] = link;
      notifyListeners();
      return link;
    }
    try {
      final res = await invokeChecked('createChatInviteLink', {
        'chat_id': chatId,
        'name': 'Nagigram 邀请',
        'expiration_date': 0,
        'member_limit': 0,
        'creates_join_request': false,
      }, const Duration(seconds: 50));
      final link = ((res['invite_link'] as String?) ?? '').trim();
      if (link.isEmpty) {
        lastError = '未能生成邀请链接';
        return null;
      }
      notifyListeners();
      return link;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return null;
    }
  }

  /// 通过 @username 把用户加入群组或频道；演示模式直接追加到示例成员列表。
  Future<bool> addMemberByUsername(int chatId, String username) async {
    final clean = username.trim().replaceFirst(RegExp(r'^@'), '');
    if (clean.isEmpty) {
      lastError = '请输入对方用户名';
      return false;
    }
    final chat = chats[chatId];
    if (chat == null) {
      lastError = '会话不存在';
      return false;
    }
    if (demo) {
      final extra = _demoExtraMembers.putIfAbsent(chatId, () => []);
      if (extra.any((m) => m.username == '@$clean')) return true;
      extra.add(
        TgChatMember(
          userId: 9100 + extra.length,
          name: clean,
          username: '@$clean',
        ),
      );
      notifyListeners();
      return true;
    }
    try {
      final targetChatId = await searchPublicChatByUsername(clean);
      if (targetChatId == null) return false;
      final target = await invokeChecked('getChat', {
        'chat_id': targetChatId,
      }, const Duration(seconds: 15));
      final type = target['type'];
      if (type is! Map || type['@type'] != 'chatTypePrivate') {
        lastError = '该用户名不是普通用户，无法直接加入';
        return false;
      }
      final userId = _int(type['user_id']);
      if (userId <= 0) {
        lastError = '未找到该用户';
        return false;
      }
      final res = await invokeChecked('addChatMember', {
        'chat_id': chatId,
        'user_id': userId,
        'forward_limit': 0,
      }, const Duration(seconds: 30));
      final failed = res['failed_to_add_members'];
      if (failed is List && failed.isNotEmpty) {
        lastError = '对方隐私设置不允许被加入当前会话';
        return false;
      }
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  /// 加入公开频道或群组；成功后更新本地成员与发言权限状态。
  Future<bool> joinChatById(int chatId) async {
    final chat = chats[chatId];
    if (chat == null) {
      lastError = '会话不存在';
      return false;
    }
    if (demo) {
      chat.isMember = true;
      chat.canPost = !chat.isChannel;
      notifyListeners();
      return true;
    }
    try {
      final raw = await invokeChecked('joinChat', {
        'chat_id': chatId,
      }, const Duration(seconds: 50));
      if (raw['@type'] == 'chat' && raw['id'] is num) {
        final updated = TgChat.fromRaw(Map<String, dynamic>.from(raw));
        chat.isMember = updated.isMember;
        chat.canPost = updated.canPost;
      } else {
        chat.isMember = true;
      }
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  /// 退出群组或频道，成功后从本地会话列表移除。
  Future<bool> leaveChatById(int chatId) async {
    if (chats[chatId] == null) {
      lastError = '会话不存在';
      return false;
    }
    if (demo) {
      chats.remove(chatId);
      messages.remove(chatId);
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('leaveChat', {
        'chat_id': chatId,
      }, const Duration(seconds: 50));
      chats.remove(chatId);
      messages.remove(chatId);
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  /// 修改群组或频道的名称与简介。
  Future<bool> updateChatProfile(
    int chatId, {
    required String title,
    required String description,
  }) async {
    final cleanTitle = title.trim();
    final cleanDesc = description.trim();
    if (cleanTitle.isEmpty) {
      lastError = '名称不能为空';
      return false;
    }
    final chat = chats[chatId];
    if (chat == null) {
      lastError = '会话不存在';
      return false;
    }
    if (demo) {
      chat.title = cleanTitle;
      _demoDescriptions[chatId] = cleanDesc;
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('setChatTitle', {
        'chat_id': chatId,
        'title': cleanTitle,
      }, const Duration(seconds: 20));
      await invokeChecked('setChatDescription', {
        'chat_id': chatId,
        'description': cleanDesc,
      }, const Duration(seconds: 20));
      chat.title = cleanTitle;
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  /// 读取当前登录账号的个人资料：昵称 · 用户名 · 手机号 · 简介 · 生日 · 颜色。
  Future<TgMyProfile?> fetchMyProfile() async {
    if (demo) {
      return TgMyProfile(
        firstName: meName,
        lastName: '',
        username: _demoEditableUsername.isEmpty ? '' : '@$_demoEditableUsername',
        editableUsername: _demoEditableUsername,
        phone: mePhone,
        bio: _demoBio,
        photoPath: mePhotoPath,
        birthdayDay: _demoBirthdayDay,
        birthdayMonth: _demoBirthdayMonth,
        birthdayYear: _demoBirthdayYear,
        colorId: _demoColorId,
      );
    }
    try {
      final me = await invokeChecked(
        'getMyProfile',
        null,
        const Duration(seconds: 20),
      );
      final editable = ((me['editable_username'] as String?) ?? '').trim();
      final username = editable.isNotEmpty ? '@$editable' : tdUserUsername(me);
      var day = 0, month = 0, year = 0;
      final b = me['birthday'];
      if (b is Map) {
        day = _int(b['day']);
        month = _int(b['month']);
        year = _int(b['year']);
      }
      return TgMyProfile(
        firstName: ((me['first_name'] as String?) ?? '').trim(),
        lastName: ((me['last_name'] as String?) ?? '').trim(),
        username: username,
        editableUsername: editable,
        phone: ((me['phone_number'] as String?) ?? '').trim(),
        bio: tdFormattedText(me['bio']),
        photoPath: mePhotoPath,
        birthdayDay: day,
        birthdayMonth: month,
        birthdayYear: year,
        colorId: _int(me['color_id']),
      );
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return null;
    }
  }

  Future<bool> updateUsername(String username) async {
    final name = username.trim().replaceFirst(RegExp('^@'), '');
    if (name.isNotEmpty &&
        (name.length < 5 ||
            name.length > 32 ||
            !RegExp(r'^[A-Za-z0-9_]+$').hasMatch(name))) {
      lastError = '用户名需要 5 到 32 位字母、数字或下划线';
      return false;
    }
    if (demo) {
      _demoEditableUsername = name;
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('updateUsername', {
        'username': name,
      }, const Duration(seconds: 20));
      notifyListeners();
      return true;
    } catch (e) {
      lastError = _friendlyProfileError(e);
      return false;
    }
  }

  Future<bool> updateBirthday({
    required int day,
    required int month,
    int year = 0,
  }) async {
    if (demo) {
      _demoBirthdayDay = day;
      _demoBirthdayMonth = month;
      _demoBirthdayYear = year;
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('updateBirthday', {
        'day': day,
        'month': month,
        'year': year,
      }, const Duration(seconds: 20));
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  Future<bool> updateProfileColor(int colorId) async {
    if (demo) {
      _demoColorId = colorId;
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('updateProfileColor', {
        'color_id': colorId,
      }, const Duration(seconds: 20));
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  /// 更换手机号第一步：发送验证码，返回 phone_code_hash 与验证码长度。
  Future<Map<String, dynamic>?> sendChangePhoneCode(String phone) async {
    final normalized = normalizeContactPhone(phone);
    if (normalized.isEmpty || normalized.replaceAll('+', '').length < 6) {
      lastError = '请输入包含国家区号的完整手机号';
      return null;
    }
    if (demo) {
      return {'phone_code_hash': 'demo_hash', 'code_length': 5};
    }
    try {
      final res = await invokeChecked('sendChangePhoneCode', {
        'phone_number': normalized,
      }, const Duration(seconds: 30));
      return Map<String, dynamic>.from(res);
    } catch (e) {
      lastError = _friendlyProfileError(e);
      return null;
    }
  }

  Future<bool> changePhone({
    required String phone,
    required String phoneCodeHash,
    required String code,
  }) async {
    if (demo) {
      mePhone = normalizeContactPhone(phone);
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('changePhone', {
        'phone_number': normalizeContactPhone(phone),
        'phone_code_hash': phoneCodeHash,
        'code': code.trim(),
      }, const Duration(seconds: 30));
      notifyListeners();
      return true;
    } catch (e) {
      lastError = _friendlyProfileError(e);
      return false;
    }
  }

  String _friendlyProfileError(Object e) {
    final raw = e.toString().replaceFirst('Exception: ', '');
    if (raw.contains('USERNAME_OCCUPIED') ||
        raw.contains('USERNAME_PURCHASE_AVAILABLE') ||
        raw.contains('USERNAME_INVALID')) {
      return '该用户名已被占用或不可用';
    }
    if (raw.contains('PHONE_NUMBER_INVALID')) return '手机号格式不正确';
    if (raw.contains('PHONE_NUMBER_OCCUPIED')) return '该手机号已被其他账号使用';
    if (raw.contains('PHONE_CODE_INVALID')) return '验证码不正确';
    if (raw.contains('PHONE_CODE_EXPIRED')) return '验证码已过期，请重新获取';
    return raw;
  }

  /// 修改自己账号的昵称与简介。
  Future<bool> updateMyProfile({
    required String firstName,
    String lastName = '',
    String bio = '',
  }) async {
    final first = firstName.trim();
    final last = lastName.trim();
    if (first.isEmpty) {
      lastError = '名字不能为空';
      return false;
    }
    final fullName = '$first $last'.trim();
    if (demo) {
      meName = fullName;
      _demoBio = bio.trim();
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('setName', {
        'first_name': first,
        'last_name': last,
      }, const Duration(seconds: 20));
      await invokeChecked('setBio', {
        'bio': bio.trim(),
      }, const Duration(seconds: 20));
      meName = fullName;
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  /// 修改自己的头像；成功后立即用本地新图刷新界面。
  Future<bool> updateMyProfilePhoto(PickedLocalFile file) async {
    if (demo) {
      mePhotoPath = file.path;
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('setProfilePhoto', {
        'photo': {
          '@type': 'inputChatPhotoStatic',
          'photo': {'@type': 'inputFileLocal', 'path': file.path},
        },
        'is_public': true,
      }, const Duration(seconds: 60));
      mePhotoPath = file.path;
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  Future<void> toggleChatPinned(int chatId, bool pinned) async {
    final chat = chats[chatId];
    if (chat == null) return;
    if (demo) {
      chat.pinned = pinned;
      notifyListeners();
      return;
    }
    final previous = chat.pinned;
    chat.pinned = pinned;
    notifyListeners();
    try {
      await invokeChecked('toggleChatIsPinned', {
        'chat_list': chat.isArchived
            ? {'@type': 'chatListArchive'}
            : {'@type': 'chatListMain'},
        'chat_id': chatId,
        'is_pinned': pinned,
      }, const Duration(seconds: 20));
    } catch (_) {
      final current = chats[chatId];
      if (current != null) {
        current.pinned = previous;
        notifyListeners();
      }
      rethrow;
    }
  }

  /// 静音 / 取消静音会话；保留 TDLib 返回的其余通知设置字段。
  Future<void> toggleChatMuted(int chatId, bool muted) =>
      setChatMutedFor(chatId, muted ? chatMuteForeverSeconds : 0);

  /// 设置会话免打扰时长；[muteForSeconds] 为 0 表示关闭免打扰。
  Future<void> setChatMutedFor(int chatId, int muteForSeconds) async {
    final chat = chats[chatId];
    if (chat == null) return;
    final next = muteForSeconds < 0 ? 0 : muteForSeconds;
    final previousSettings = Map<String, dynamic>.from(
      chat.notificationSettings,
    );
    final previousMuted = chat.isMuted;
    final settings = Map<String, dynamic>.from(chat.notificationSettings);
    settings['@type'] = 'chatNotificationSettings';
    settings['use_default_mute_for'] = false;
    settings['mute_for'] = next;
    chat.notificationSettings = settings;
    chat.isMuted = next > 0;
    notifyListeners();
    if (demo) return;
    try {
      await invokeChecked('setChatNotificationSettings', {
        'chat_id': chatId,
        'notification_settings': settings,
      }, const Duration(seconds: 20));
    } catch (_) {
      final current = chats[chatId];
      if (current != null) {
        current.notificationSettings = previousSettings;
        current.isMuted = previousMuted;
        notifyListeners();
      }
      rethrow;
    }
  }

  /// 设置会话是否在通知中显示消息预览。
  Future<void> setChatShowPreview(int chatId, bool showPreview) async {
    final chat = chats[chatId];
    if (chat == null) return;
    final previousSettings = Map<String, dynamic>.from(
      chat.notificationSettings,
    );
    final settings = Map<String, dynamic>.from(chat.notificationSettings);
    settings['@type'] = 'chatNotificationSettings';
    settings['use_default_show_preview'] = false;
    settings['show_preview'] = showPreview;
    chat.notificationSettings = settings;
    notifyListeners();
    if (demo) return;
    try {
      await invokeChecked('setChatNotificationSettings', {
        'chat_id': chatId,
        'notification_settings': settings,
      }, const Duration(seconds: 20));
    } catch (_) {
      final current = chats[chatId];
      if (current != null) {
        current.notificationSettings = previousSettings;
        notifyListeners();
      }
      rethrow;
    }
  }

  /// 标记已读 / 标记未读。已读时清空未读计数并取消手动未读标记。
  Future<void> setChatMarkedUnread(int chatId, bool unread) async {
    final chat = chats[chatId];
    if (chat == null) return;
    if (demo) {
      if (unread) {
        chat.isMarkedAsUnread = true;
      } else {
        chat.unreadCount = 0;
        chat.isMarkedAsUnread = false;
      }
      notifyListeners();
      return;
    }
    if (unread) {
      final previousMarked = chat.isMarkedAsUnread;
      chat.isMarkedAsUnread = true;
      notifyListeners();
      try {
        await invokeChecked('toggleChatIsMarkedAsUnread', {
          'chat_id': chatId,
          'is_marked_as_unread': true,
        }, const Duration(seconds: 20));
      } catch (_) {
        final current = chats[chatId];
        if (current != null) {
          current.isMarkedAsUnread = previousMarked;
          notifyListeners();
        }
        rethrow;
      }
      return;
    }
    final previousUnread = chat.unreadCount;
    final previousMarked = chat.isMarkedAsUnread;
    chat.unreadCount = 0;
    chat.isMarkedAsUnread = false;
    notifyListeners();
    try {
      if (previousMarked) {
        await invokeChecked('toggleChatIsMarkedAsUnread', {
          'chat_id': chatId,
          'is_marked_as_unread': false,
        }, const Duration(seconds: 20));
      }
      // viewMessages 不接受空 message_ids，先取一段最近历史再标记已读。
      var ids = const <int>[];
      try {
        final res = await invokeChecked('getChatHistory', {
          'chat_id': chatId,
          'from_message_id': 0,
          'offset': 0,
          'limit': 40,
          'only_local': false,
        }, const Duration(seconds: 20));
        final rawMessages = res['messages'];
        if (rawMessages is List) {
          for (final raw in rawMessages.reversed) {
            if (raw is Map) {
              _upsertMessage(TgMessage.fromRaw(Map<String, dynamic>.from(raw)));
            }
          }
        }
        ids = (messages[chatId] ?? const <TgMessage>[])
            .where((m) => !m.isOutgoing)
            .map((m) => m.id)
            .take(40)
            .toList();
      } catch (_) {
        // 历史拉取失败时不阻塞本地已读状态，保留 TDLib 重连后的同步结果。
      }
      if (ids.isNotEmpty) {
        await invokeChecked('viewMessages', {
          'chat_id': chatId,
          'message_ids': ids,
          'source': {'@type': 'messageSourceChatHistory'},
          'force_read': true,
        }, const Duration(seconds: 20));
      }
    } catch (_) {
      final current = chats[chatId];
      if (current != null) {
        current.unreadCount = previousUnread;
        current.isMarkedAsUnread = previousMarked;
        notifyListeners();
      }
      rethrow;
    }
  }

  /// 一键把所有未读会话标为已读：界面先本地清空，再逐个同步服务端。
  Future<void> markAllChatsRead() async {
    final targets = chats.values.where((c) => c.hasUnread).toList();
    if (targets.isEmpty) return;
    final previous = <int, ({int unread, bool marked, int lastMessageId})>{
      for (final c in targets)
        c.id: (
          unread: c.unreadCount,
          marked: c.isMarkedAsUnread,
          lastMessageId: c.lastMessageId,
        ),
    };
    for (final c in targets) {
      c.unreadCount = 0;
      c.isMarkedAsUnread = false;
    }
    notifyListeners();
    if (demo) return;
    for (final entry in previous.entries) {
      final chatId = entry.key;
      final prev = entry.value;
      try {
        if (prev.marked) {
          await invoke('toggleChatIsMarkedAsUnread', {
            'chat_id': chatId,
            'is_marked_as_unread': false,
          }, const Duration(seconds: 20));
        }
        if (prev.unread > 0) {
          var maxId = prev.lastMessageId;
          if (maxId <= 0) {
            final res = await invoke('getChatHistory', {
              'chat_id': chatId,
              'from_message_id': 0,
              'offset': 0,
              'limit': 20,
              'only_local': false,
            }, const Duration(seconds: 20));
            final rawMessages = res['messages'];
            if (rawMessages is List) {
              for (final raw in rawMessages) {
                if (raw is Map && raw['id'] is num) {
                  final id = (raw['id'] as num).toInt();
                  if (id > maxId) maxId = id;
                }
              }
            }
          }
          if (maxId > 0) {
            await invoke('viewMessages', {
              'chat_id': chatId,
              'message_ids': [maxId],
              'source': {'@type': 'messageSourceChatHistory'},
              'force_read': true,
            }, const Duration(seconds: 20));
          }
        }
      } catch (_) {
        // 单个会话同步失败不阻塞其余会话，后续同步会校正服务端未读状态。
      }
    }
  }

  /// 归档 / 取消归档会话。TDLib 会自动将会话从另一个列表移出。
  Future<void> toggleChatArchived(int chatId, bool archived) async {
    final chat = chats[chatId];
    if (chat == null) return;
    if (demo) {
      chat.isArchived = archived;
      chat.inMainList = !archived;
      notifyListeners();
      return;
    }
    final previousArchived = chat.isArchived;
    final previousInMain = chat.inMainList;
    chat.isArchived = archived;
    chat.inMainList = !archived;
    notifyListeners();
    try {
      await invokeChecked('addChatToList', {
        'chat_id': chatId,
        'chat_list': {'@type': archived ? 'chatListArchive' : 'chatListMain'},
      }, const Duration(seconds: 20));
    } catch (_) {
      final current = chats[chatId];
      if (current != null) {
        current.isArchived = previousArchived;
        current.inMainList = previousInMain;
        notifyListeners();
      }
      rethrow;
    }
  }

  /// 删除会话及其本机聊天记录，不撤回对方消息。
  Future<void> deleteChat(int chatId) async {
    if (demo) {
      chats.remove(chatId);
      messages.remove(chatId);
      notifyListeners();
      return;
    }
    await invokeChecked('deleteChatHistory', {
      'chat_id': chatId,
      'remove_from_chat_list': true,
      'revoke': false,
    }, const Duration(seconds: 20));
    chats.remove(chatId);
    messages.remove(chatId);
    notifyListeners();
  }

  /// 检查邀请链接信息；已加入的频道/群会带回有效 chat_id。
  Future<TelegramInviteInfo?> inspectTelegramInvite(String hash) async {
    if (demo) return null;
    try {
      final raw = await invokeChecked('checkChatInviteLink', {
        'invite_link': 'https://t.me/+$hash',
      }, const Duration(seconds: 20));
      if (raw['@type'] != 'chatInviteLinkInfo') return null;
      return TelegramInviteInfo(
        chatId: _int(raw['chat_id']),
        title: ((raw['title'] as String?) ?? '').trim(),
        memberCount: (raw['member_count'] is num)
            ? (raw['member_count'] as num).toInt()
            : 0,
        isChannel: raw['type'] == 'inviteLinkChatTypeChannel',
        requiresApproval: raw['creates_join_request'] == true,
      );
    } catch (e) {
      lastError = e.toString();
      return null;
    }
  }

  /// 用户确认后通过邀请链接加入频道/群。TDLib 1.8.72 起返回 chatJoinResult：
  /// 成功时拿 chat_id；需要审批时只提交申请，不算失败。
  Future<TelegramLinkRoute?> joinTelegramInvite(String hash) async {
    if (demo) return null;
    try {
      final raw = await invokeChecked('joinChatByInviteLink', {
        'invite_link': 'https://t.me/+$hash',
      }, const Duration(seconds: 50));
      final type = raw['@type'];
      if (type == 'chatJoinResultSuccess') {
        final chatId = _int(raw['chat_id']);
        if (chatId == 0) {
          lastError = '加入成功但未返回会话';
          return null;
        }
        if (!chats.containsKey(chatId)) {
          try {
            final chatRaw = await invokeChecked('getChat', {
              'chat_id': chatId,
            }, const Duration(seconds: 20));
            if (chatRaw['@type'] == 'chat' && chatRaw['id'] is num) {
              final chat = TgChat.fromRaw(Map<String, dynamic>.from(chatRaw));
              chats[chat.id] = chat;
            }
          } catch (_) {
            // 会话信息稍后由 openChat 补齐，不阻塞跳转。
          }
        }
        notifyListeners();
        return TelegramLinkRoute(chatId: chatId);
      }
      if (type == 'chatJoinResultRequestSent') {
        lastError = '已提交加入申请，等待管理员批准';
        return null;
      }
      if (type == 'chatJoinResultGuardBotApprovalRequired') {
        lastError = '该频道需要先完成验证才能加入';
        return null;
      }
      if (type == 'chatJoinResultDeclined') {
        lastError = '该邀请链接已被拒绝';
        return null;
      }
      lastError = '未能加入该频道';
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
    }
    notifyListeners();
    return null;
  }

  // ─────────────── media: photos ───────────────

  /// 下载图片消息的最佳尺寸到本地并写回 [TgMessage.photoPath]。
  /// TDLib 的 downloadFile(synchronous=true) 会等下载完成后才返回 file 对象。
  Future<void> downloadPhoto(TgMessage m) async {
    if (!m.isPhoto || m.photoFileId <= 0 || m.photoLoading) return;
    if (m.photoPath.isNotEmpty && File(m.photoPath).existsSync()) return;
    m.photoLoading = true;
    m.photoError = null;
    notifyListeners();
    try {
      if (demo) {
        await Future<void>.delayed(const Duration(milliseconds: 350));
        if (m.photoPath.isEmpty || !File(m.photoPath).existsSync()) {
          m.photoError = '演示图片文件不存在';
        }
        return;
      }
      final res = await invokeChecked('downloadFile', {
        'file_id': m.photoFileId,
        'priority': downloadPriority,
        'offset': 0,
        'limit': 0,
        'synchronous': true,
      }, const Duration(seconds: 120));
      final local = res['local'];
      final path = (local is Map) ? ((local['path'] as String?) ?? '') : '';
      final done = local is Map && local['is_downloading_completed'] == true;
      if (done && path.isNotEmpty && File(path).existsSync()) {
        m.photoPath = path;
        _markMessageCacheDirty(m.chatId);
      } else {
        m.photoError = '图片下载未完成';
      }
    } catch (e) {
      m.photoError = e.toString().replaceFirst('Exception: ', '');
    } finally {
      m.photoLoading = false;
      notifyListeners();
    }
  }

  // ─────────────── media: avatars ───────────────

  /// 把已下载的会话头像同步到 Android 应用私有目录，供 FCM 后台通知显示来源头像。
  /// 其他平台或旧宿主没有该方法时静默跳过。
  final Set<int> _notifAvatarCached = {};
  Future<void> _cacheNotificationAvatar(int chatId, String path) async {
    if (!Platform.isAndroid || path.isEmpty) return;
    if (!_notifAvatarCached.add(chatId)) return;
    try {
      final file = File(path);
      if (!file.existsSync()) {
        _notifAvatarCached.remove(chatId);
        return;
      }
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty || bytes.length > 2 * 1024 * 1024) {
        _notifAvatarCached.remove(chatId);
        return;
      }
      await const MethodChannel('nagigram/platform').invokeMethod(
        'cacheNotificationAvatar',
        {'chat_id': chatId, 'bytes': bytes},
      );
    } catch (_) {
      _notifAvatarCached.remove(chatId);
      // 通知头像缓存失败不影响会话头像展示。
    }
  }

  /// 静默下载会话头像（chatPhotoInfo.small）；失败不提示，等网络恢复后再重试。
  /// 会话头像统一排队串行下载：列表一次显示多个会话时，只让一个头像请求占用 Rust worker，
  /// 避免并发头像 RPC 排在用户点击打开的会话历史前面造成“打开会话空白、连接很慢”。
  Future<void> downloadAvatar(TgChat chat) async {
    if (demo ||
        chat.photoFileId <= 0 ||
        chat.photoRequested ||
        chat.photoLoading) {
      if (!demo &&
          chat.photoPath.isNotEmpty &&
          File(chat.photoPath).existsSync()) {
        unawaited(_cacheNotificationAvatar(chat.id, chat.photoPath));
      }
      return;
    }
    if (chat.photoPath.isNotEmpty && File(chat.photoPath).existsSync()) {
      unawaited(_cacheNotificationAvatar(chat.id, chat.photoPath));
      return;
    }
    final failedAt = _avatarFailAt[chat.id];
    if (failedAt != null &&
        DateTime.now().difference(failedAt) < _avatarRetryCooldown)
      return;
    chat.photoRequested = true;
    chat.photoLoading = true;
    if (!_avatarQueue.contains(chat)) _avatarQueue.add(chat);
    _pumpAvatarQueue();
  }

  void _pauseAvatars() {
    _avatarPaused++;
  }

  void _resumeAvatars() {
    if (_avatarPaused > 0) _avatarPaused--;
    if (_avatarPaused == 0 && !_disposed && _avatarQueue.isNotEmpty) {
      _pumpAvatarQueue();
    }
  }

  void _pumpAvatarQueue() {
    if (_avatarPumpRunning || _disposed || _avatarPaused > 0) return;
    _avatarPumpRunning = true;
    unawaited(_runAvatarQueue());
  }

  Future<void> _runAvatarQueue() async {
    try {
      while (!_disposed && _avatarPaused == 0 && _avatarQueue.isNotEmpty) {
        final chat = _avatarQueue.removeAt(0);
        await _downloadAvatarNow(chat);
      }
      // 被用户打开会话/翻页抢占时保留队列，等关键请求结束后继续。
    } finally {
      _avatarPumpRunning = false;
      if (!_disposed && _avatarPaused == 0 && _avatarQueue.isNotEmpty) {
        _pumpAvatarQueue();
      }
    }
  }

  Future<void> _downloadAvatarNow(TgChat chat) async {
    final fid = chat.photoFileId;
    var ok = false;
    try {
      final res = await invokeChecked('downloadFile', {
        'file_id': fid,
        'priority': downloadPriority,
        'offset': 0,
        'limit': 0,
        'synchronous': true,
      }, const Duration(seconds: 45));
      if (_disposed || chat.photoFileId != fid) return;
      final local = res['local'];
      final path = (local is Map) ? ((local['path'] as String?) ?? '') : '';
      final done = local is Map && local['is_downloading_completed'] == true;
      if (done && path.isNotEmpty && File(path).existsSync()) {
        chat.photoPath = path;
        ok = true;
        _avatarFailAt.remove(chat.id);
        _notifAvatarCached.remove(chat.id);
        unawaited(_cacheNotificationAvatar(chat.id, path));
      } else {
        _core.log('avatar chat ${chat.id} fid=$fid 未完成 path=$path');
      }
    } catch (e) {
      // 头像加载失败保持首字母占位，不打扰用户；日志留给排查跨 DC / 引用失效
      _core.log('avatar chat ${chat.id} fid=$fid 下载失败: $e');
    } finally {
      if (chat.photoFileId == fid) {
        chat.photoLoading = false;
        if (!ok) {
          // 网络恢复或文件引用刷新后允许再次尝试，而不是永久停留在占位字母。
          chat.photoRequested = false;
          _avatarFailAt[chat.id] = DateTime.now();
        }
      }
      if (!_disposed) notifyListeners();
    }
  }

  /// 静默下载当前账号头像（getMe 的 profile_photo.small）。
  Future<void> downloadMeAvatar() async {
    if (demo || mePhotoFileId <= 0 || mePhotoRequested || mePhotoLoading)
      return;
    if (mePhotoPath.isNotEmpty && File(mePhotoPath).existsSync()) return;
    final failedAt = _meAvatarFailAt;
    if (failedAt != null &&
        DateTime.now().difference(failedAt) < _avatarRetryCooldown)
      return;
    mePhotoRequested = true;
    mePhotoLoading = true;
    final fid = mePhotoFileId;
    var ok = false;
    try {
      final res = await invokeChecked('downloadFile', {
        'file_id': fid,
        'priority': 18,
        'offset': 0,
        'limit': 0,
        'synchronous': true,
      }, const Duration(seconds: 45));
      if (_disposed || mePhotoFileId != fid) return;
      final local = res['local'];
      final path = (local is Map) ? ((local['path'] as String?) ?? '') : '';
      final done = local is Map && local['is_downloading_completed'] == true;
      if (done && path.isNotEmpty && File(path).existsSync()) {
        mePhotoPath = path;
        ok = true;
        _meAvatarFailAt = null;
      } else {
        _core.log('avatar me fid=$fid 未完成 path=$path');
      }
    } catch (e) {
      // 静默失败，保留首字母占位
      _core.log('avatar me fid=$fid 下载失败: $e');
    } finally {
      if (mePhotoFileId == fid) {
        mePhotoLoading = false;
        if (!ok) {
          mePhotoRequested = false;
          _meAvatarFailAt = DateTime.now();
        }
      }
      if (!_disposed) notifyListeners();
    }
  }

  // ─────────────── 群聊发言人资料 ───────────────

  /// 获取群聊发言人资料（昵称与头像文件 id），避免每条消息都重复请求。
  Future<void> ensureUser(int userId) async {
    if (demo || userId <= 0 || _disposed) return;
    final existing = users[userId];
    if (existing != null && existing.loaded) {
      if (existing.photoFileId > 0 &&
          existing.photoPath.isEmpty &&
          !existing.photoRequested &&
          !existing.photoLoading) {
        unawaited(downloadUserAvatar(userId));
      }
      return;
    }
    if (existing?.loading == true) return;
    final info = users.putIfAbsent(userId, () => TgUserInfo());
    info.loading = true;
    try {
      final res = await invokeChecked('getUser', {
        'user_id': userId,
      }, const Duration(seconds: 15));
      if (_disposed) return;
      _applyUser(Map<String, dynamic>.from(res), notify: false);
      info.loaded = true;
    } catch (_) {
      info.loaded = true;
    } finally {
      info.loading = false;
    }
    if (!_disposed) {
      if (info.photoFileId > 0 &&
          info.photoPath.isEmpty &&
          !info.photoRequested) {
        unawaited(downloadUserAvatar(userId));
      }
      notifyListeners();
    }
  }

  Future<void> downloadUserAvatar(int userId) async {
    if (demo || userId <= 0) return;
    final info = users[userId];
    if (info == null ||
        info.photoFileId <= 0 ||
        info.photoRequested ||
        info.photoLoading)
      return;
    if (info.photoPath.isNotEmpty && File(info.photoPath).existsSync()) return;
    const priority = 8;
    info.photoRequested = true;
    info.photoLoading = true;
    final fid = info.photoFileId;
    try {
      final res = await invokeChecked('downloadFile', {
        'file_id': fid,
        'priority': priority,
        'offset': 0,
        'limit': 0,
        'synchronous': true,
      }, const Duration(seconds: 45));
      if (_disposed || info.photoFileId != fid) return;
      final local = res['local'];
      final path = (local is Map) ? ((local['path'] as String?) ?? '') : '';
      final done = local is Map && local['is_downloading_completed'] == true;
      if (done && path.isNotEmpty && File(path).existsSync())
        info.photoPath = path;
    } catch (_) {
      // 静默失败，保留首字母占位
    } finally {
      if (info.photoFileId == fid) info.photoLoading = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// 进入群聊后按消息懒加载发言人的昵称与头像。
  void ensureSenderProfile(TgMessage m) {
    if (demo || _disposed) return;
    if (m.senderUserId > 0) {
      unawaited(ensureUser(m.senderUserId));
    }
    if (m.senderChatId > 0) {
      final chat = chats[m.senderChatId];
      if (chat != null) {
        if (chat.photoFileId > 0 &&
            chat.photoPath.isEmpty &&
            !chat.photoRequested) {
          unawaited(downloadAvatar(chat));
        }
      } else if (_senderChatRequested.add(m.senderChatId)) {
        unawaited(
          invokeChecked('getChat', {
                'chat_id': m.senderChatId,
              }, const Duration(seconds: 15))
              .then((res) {
                if (_disposed) return;
                final raw = res['chat'] is Map
                    ? Map<String, dynamic>.from(res['chat'] as Map)
                    : res;
                if (raw['@type'] == 'chat' || raw['id'] is num) {
                  final c = TgChat.fromRaw(raw);
                  if (c.id != 0) {
                    chats[c.id] = c;
                    if (c.photoFileId > 0 && c.photoPath.isEmpty)
                      unawaited(downloadAvatar(c));
                    notifyListeners();
                  }
                }
              })
              .catchError((_) {}),
        );
      }
    }
  }

  /// 回复目标不在当前已加载消息列表中时，从 `reply_to.origin` 还原原始发送者名称。
  String replyOriginNameOf(TgMessage m) {
    final signature = m.replyOriginSignature.trim();
    if (signature.isNotEmpty) return signature;
    final hidden = m.replyOriginHiddenName.trim();
    if (hidden.isNotEmpty) return hidden;
    if (m.replyOriginUserId > 0) {
      final info = users[m.replyOriginUserId];
      if (info != null && info.name.isNotEmpty) return info.name;
      final cached = userNames[m.replyOriginUserId];
      if (cached != null && cached.isNotEmpty) return cached;
    }
    if (m.replyOriginChatId > 0) {
      final title = chats[m.replyOriginChatId]?.title.trim() ?? '';
      if (title.isNotEmpty) return title;
    }
    return '';
  }

  String senderNameOf(TgMessage m) {
    final signature = m.authorSignature.trim();
    if (signature.isNotEmpty) return signature;
    if (m.senderUserId > 0) {
      final info = users[m.senderUserId];
      if (info != null && info.name.isNotEmpty) return info.name;
      final cached = userNames[m.senderUserId];
      if (cached != null && cached.isNotEmpty) return cached;
      return '群成员';
    }
    if (m.senderChatId > 0) {
      final chat = chats[m.senderChatId];
      final title = chat?.title.trim() ?? '';
      return title.isNotEmpty ? title : '频道';
    }
    return '';
  }

  String senderAvatarOf(TgMessage m) {
    if (m.senderUserId > 0) {
      final info = users[m.senderUserId];
      if (info != null &&
          info.photoPath.isNotEmpty &&
          File(info.photoPath).existsSync()) {
        return info.photoPath;
      }
    }
    if (m.senderChatId > 0) {
      final chat = chats[m.senderChatId];
      if (chat != null &&
          chat.photoPath.isNotEmpty &&
          File(chat.photoPath).existsSync()) {
        return chat.photoPath;
      }
    }
    return '';
  }

  // ─────────────── media: documents ───────────────

  /// 下载完成后按平台另存到系统下载目录的 Telegram 官方文件夹，文件名尽量保留原名。
  Future<void> _exportDownloadedFile(
    String sourcePath,
    String rawName,
    String kind,
    int messageId,
  ) async {
    var name = rawName.trim();
    if (name.isEmpty) {
      final base = sourcePath.split(Platform.pathSeparator).last;
      if (base.isNotEmpty) {
        name = base;
      } else {
        final ext = kind == 'video'
            ? 'mp4'
            : (kind == 'voice' ? 'ogg' : (kind == 'audio' ? 'mp3' : 'bin'));
        name = DownloadsStore.fallbackName(
          id: '${kind}_$messageId',
          extension: ext,
        );
      }
    }
    await DownloadsStore.exportFile(sourcePath: sourcePath, originalName: name);
  }

  /// 下载文件消息到本地并写回 [TgMessage.docPath]；不会自动触发，由用户点「下载」调用。
  Future<void> downloadDocument(TgMessage m) async {
    if (!m.isDocument || m.docFileId <= 0 || m.docLoading) return;
    if (m.docPath.isNotEmpty && File(m.docPath).existsSync()) return;
    m.docLoading = true;
    m.docError = null;
    notifyListeners();
    try {
      if (demo) {
        await Future<void>.delayed(const Duration(milliseconds: 450));
        final dir = Directory(
          '${demoDataDir.isEmpty ? Directory.systemTemp.path : demoDataDir}${Platform.pathSeparator}demo',
        );
        dir.createSync(recursive: true);
        final safeName = m.docName.trim().isEmpty
            ? 'demo_document.bin'
            : m.docName.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
        final file = File('${dir.path}${Platform.pathSeparator}$safeName');
        file.writeAsStringSync(
          '这是演示模式生成的占位文件，用来验证文件消息的下载与打开流程。\n文件名：$safeName\n',
          flush: true,
        );
        m.docPath = file.path;
        return;
      }
      final res = await invokeChecked('downloadFile', {
        'file_id': m.docFileId,
        'priority': downloadPriority,
        'offset': 0,
        'limit': 0,
        'synchronous': true,
      }, const Duration(seconds: 180));
      final local = res['local'];
      final path = (local is Map) ? ((local['path'] as String?) ?? '') : '';
      final done = local is Map && local['is_downloading_completed'] == true;
      if (done && path.isNotEmpty && File(path).existsSync()) {
        m.docPath = path;
        unawaited(_exportDownloadedFile(path, m.docName, 'document', m.id));
      } else {
        m.docError = '文件下载未完成';
      }
    } catch (e) {
      m.docError = e.toString().replaceFirst('Exception: ', '');
    } finally {
      m.docLoading = false;
      notifyListeners();
    }
  }

  // ─────────────── media: voice / video / sticker ───────────────

  /// 下载语音消息到本地并写回 [TgMessage.voicePath]；由用户点「下载」调用。
  Future<void> downloadVoice(TgMessage m) async {
    if (!m.isVoice || m.voiceFileId <= 0 || m.voiceLoading) return;
    if (m.voicePath.isNotEmpty && File(m.voicePath).existsSync()) return;
    m.voiceLoading = true;
    m.voiceError = null;
    notifyListeners();
    try {
      if (demo) {
        await Future<void>.delayed(const Duration(milliseconds: 400));
        if (demoVoicePath.isNotEmpty && File(demoVoicePath).existsSync()) {
          m.voicePath = demoVoicePath;
        } else {
          final dir = Directory(
            '${demoDataDir.isEmpty ? Directory.systemTemp.path : demoDataDir}${Platform.pathSeparator}demo',
          )..createSync(recursive: true);
          final file = File(
            '${dir.path}${Platform.pathSeparator}demo_voice.wav',
          );
          m.voicePath = _writeDemoToneWav(
            file.path,
            seconds: 2,
            frequency: 520,
          );
        }
        return;
      }
      final res = await invokeChecked('downloadFile', {
        'file_id': m.voiceFileId,
        'priority': downloadPriority,
        'offset': 0,
        'limit': 0,
        'synchronous': true,
      }, const Duration(seconds: 120));
      final local = res['local'];
      final path = (local is Map) ? ((local['path'] as String?) ?? '') : '';
      final done = local is Map && local['is_downloading_completed'] == true;
      if (done && path.isNotEmpty && File(path).existsSync()) {
        m.voicePath = path;
        unawaited(_exportDownloadedFile(path, '', 'voice', m.id));
      } else {
        m.voiceError = '语音下载未完成';
      }
    } catch (e) {
      m.voiceError = e.toString().replaceFirst('Exception: ', '');
    } finally {
      m.voiceLoading = false;
      notifyListeners();
    }
  }

  /// 请求把语音消息转成文字；结果通过 updateMessageContent 回填到 [TgMessage]。
  Future<void> recognizeSpeech(TgMessage m) async {
    if (!m.isVoice || m.id == 0 || m.speechRecognitionPending) return;
    if (m.speechRecognitionText.isNotEmpty) return;
    m.speechRecognitionError = '';
    m.speechRecognitionPending = true;
    notifyListeners();
    try {
      if (demo) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        m.speechRecognitionPending = false;
        m.speechRecognitionText = '这是一条演示语音的转写结果，用来展示语音转文字。';
        notifyListeners();
        return;
      }
      await invokeChecked('recognizeSpeech', {
        'chat_id': m.chatId,
        'message_id': m.id,
      }, const Duration(seconds: 90));
      if (!_disposed) notifyListeners();
    } catch (e) {
      m.speechRecognitionPending = false;
      m.speechRecognitionError = speechRecognitionErrorLabel(
        e.toString().replaceFirst('Exception: ', ''),
      );
      if (!_disposed) notifyListeners();
    }
  }

  /// 点击消息内联键盘按钮：调用 TDLib `getCallbackQueryAnswer` 并把机器人答复交回界面。
  Future<TgCallbackAnswer> answerCallbackQuery(
    TgMessage message,
    TgInlineButton button, {
    String password = '',
  }) async {
    if (demo) {
      return const TgCallbackAnswer();
    }
    final payload = callbackQueryPayloadFor(button, password: password);
    final res = await invokeChecked('getCallbackQueryAnswer', {
      'chat_id': message.chatId,
      'message_id': message.id,
      'payload': payload,
    }, const Duration(seconds: 50));
    return TgCallbackAnswer.fromRaw(res);
  }

  /// 点击用户类型内联按钮时打开与该用户的私聊，返回会话 id。
  Future<int?> openUserChatById(int userId) async {
    if (userId <= 0) return null;
    for (final entry in contactUserIds.entries) {
      if (entry.value == userId) return entry.key;
    }
    if (demo) return null;
    try {
      final chatRaw = await invokeChecked('createPrivateChat', {
        'user_id': userId,
        'force': false,
      }, const Duration(seconds: 50));
      if (chatRaw['@type'] == 'chat' && chatRaw['id'] is num) {
        final chat = TgChat.fromRaw(Map<String, dynamic>.from(chatRaw));
        chats[chat.id] = chat;
        contactUserIds[chat.id] = userId;
        notifyListeners();
        return chat.id;
      }
      lastError = '打开用户会话失败';
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
    }
    return null;
  }

  /// 下载音频消息到本地并写回 [TgMessage.audioPath]；由用户点「播放」或「下载」调用。
  Future<void> downloadAudio(TgMessage m) async {
    if (!m.isAudio || m.audioFileId <= 0 || m.audioLoading) return;
    if (m.audioPath.isNotEmpty && File(m.audioPath).existsSync()) return;
    m.audioLoading = true;
    m.audioError = null;
    notifyListeners();
    try {
      if (demo) {
        await Future<void>.delayed(const Duration(milliseconds: 420));
        if (demoVoicePath.isNotEmpty && File(demoVoicePath).existsSync()) {
          m.audioPath = demoVoicePath;
        } else {
          final dir = Directory(
            '${demoDataDir.isEmpty ? Directory.systemTemp.path : demoDataDir}${Platform.pathSeparator}demo',
          )..createSync(recursive: true);
          final file = File(
            '${dir.path}${Platform.pathSeparator}demo_audio.wav',
          );
          m.audioPath = _writeDemoToneWav(
            file.path,
            seconds: 4,
            frequency: 392,
          );
        }
        return;
      }
      final res = await invokeChecked('downloadFile', {
        'file_id': m.audioFileId,
        'priority': downloadPriority,
        'offset': 0,
        'limit': 0,
        'synchronous': true,
      }, const Duration(seconds: 300));
      final local = res['local'];
      final path = (local is Map) ? ((local['path'] as String?) ?? '') : '';
      final done = local is Map && local['is_downloading_completed'] == true;
      if (done && path.isNotEmpty && File(path).existsSync()) {
        m.audioPath = path;
        unawaited(
          _exportDownloadedFile(
            path,
            m.audioFileName.trim().isNotEmpty
                ? m.audioFileName.trim()
                : '${m.audioLabel}.mp3',
            'audio',
            m.id,
          ),
        );
      } else {
        m.audioError = '音频下载未完成';
      }
    } catch (e) {
      m.audioError = e.toString().replaceFirst('Exception: ', '');
    } finally {
      m.audioLoading = false;
      notifyListeners();
    }
  }

  /// 下载加速：把后续要播放的音频提前加入 TDLib 下载列表，让多首媒体并行准备；
  /// 单文件的真实并发受 TDLib `downloadFile` 取消旧 range 请求限制，因此这里做多任务预取与提高优先级。
  void prefetchAudio(TgMessage m) {
    if (!accelerateDownloads || demo) return;
    if (!m.isAudio || m.audioFileId <= 0) return;
    if (m.audioPath.isNotEmpty && File(m.audioPath).existsSync()) return;
    if (m.id <= 0 || m.chatId <= 0) return;
    unawaited(
      invoke('addFileToDownloads', {
        'file_id': m.audioFileId,
        'chat_id': m.chatId,
        'message_id': m.id,
        'priority': 20,
      }).catchError((_) => <String, dynamic>{}),
    );
  }

  /// 准备视频播放地址：所有平台都启动 TDLib 后台下载，并通过本机 HTTP 流立即返回
  /// 可播放地址，实现真正的边下边播；播放器拖动进度时还会按需切换 TDLib 下载位置。
  Future<String?> prepareVideoPlayback(TgMessage m) async {
    if (!m.isVideo || m.videoFileId <= 0) return null;
    if (m.videoPath.isNotEmpty && File(m.videoPath).existsSync()) {
      return m.videoPath;
    }
    if (demo) {
      await downloadVideo(m);
      return m.videoPath.isNotEmpty && File(m.videoPath).existsSync()
          ? m.videoPath
          : null;
    }
    if (m.videoLocalPath.isNotEmpty &&
        m.videoTotalBytes > 0 &&
        m.videoDownloadedBytes >= m.videoTotalBytes) {
      if (File(m.videoLocalPath).existsSync()) {
        m.videoPath = m.videoLocalPath;
        return m.videoPath;
      }
    }
    VideoStreamServer.instance.onRequestOffset = _ensureVideoDownloadOffset;
    if (_videoPrepared.contains(m.videoFileId) &&
        m.videoLocalPath.isNotEmpty &&
        m.videoTotalBytes > 0) {
      await _ensureVideoDownloadOffset(m.videoFileId, 0);
      if (m.videoPath.isNotEmpty && File(m.videoPath).existsSync()) {
        return m.videoPath;
      }
      return _streamUrlFor(m);
    }
    return _startStreamingDownload(m);
  }

  Future<void> _ensureVideoDownloadOffset(
    int fileId,
    int offset, {
    bool force = false,
  }) async {
    if (demo || _disposed || fileId <= 0) return;
    if (offset < 0) offset = 0;
    final current = _videoStreamOffsets[fileId];
    if (!force && current == offset) return;
    final targets = _videoMessages[fileId];
    if (targets != null) {
      for (final m in targets) {
        if (m.videoPath.isNotEmpty && File(m.videoPath).existsSync()) return;
        if (m.videoTotalBytes > 0 &&
            m.videoDownloadedBytes >= m.videoTotalBytes) {
          return;
        }
      }
    }
    _videoStreamOffsets[fileId] = offset;
    await invoke('downloadFile', {
      'file_id': fileId,
      'priority': 32,
      'offset': offset,
      'limit': 0,
      'synchronous': false,
    }, const Duration(seconds: 30));
  }

  Future<String> _streamUrlFor(TgMessage m) {
    final total = m.videoTotalBytes > 0 ? m.videoTotalBytes : m.videoSize;
    final offset = _videoStreamOffsets[m.videoFileId] ?? 0;
    final available = offset == 0 ? m.videoDownloadedBytes : 0;
    return VideoStreamServer.instance.urlFor(
      fileId: m.videoFileId,
      path: m.videoLocalPath,
      totalBytes: total,
      availableBytes: available,
      completed:
          m.videoPath.isNotEmpty ||
          (total > 0 && m.videoDownloadedBytes >= total),
      downloadOffset: offset,
    );
  }

  Future<String?> _startStreamingDownload(TgMessage m) {
    final existing = _videoStartFutures[m.videoFileId];
    if (existing != null) return existing;
    final future = _doStartStreamingDownload(m);
    _videoStartFutures[m.videoFileId] = future;
    return future.whenComplete(() {
      if (identical(_videoStartFutures[m.videoFileId], future)) {
        _videoStartFutures.remove(m.videoFileId);
      }
    });
  }

  Future<String?> _doStartStreamingDownload(TgMessage m) async {
    m.videoLoading = true;
    m.videoError = null;
    if (m.videoTotalBytes <= 0) {
      m.videoTotalBytes = m.videoSize > 0 ? m.videoSize : 0;
    }
    notifyListeners();
    try {
      // 先把 MP4 的 moov 元数据区间取回本地，避免文件尾部的 moov 让播放器
      // 必须等顺序下载走到文件末尾才能起播。
      final prefetched = await _prefetchVideoMetadata(m);
      if (_disposed) return null;
      final res = await invokeChecked('downloadFile', {
        'file_id': m.videoFileId,
        'priority': 32,
        'offset': 0,
        'limit': 0,
        'synchronous': false,
      }, const Duration(seconds: 30));
      if (_disposed) return null;
      _videoStreamOffsets[m.videoFileId] = 0;
      _applyVideoFileState(m, res, markActive: true);
      if (m.videoPath.isNotEmpty && File(m.videoPath).existsSync()) {
        m.videoLoading = false;
        notifyListeners();
        return m.videoPath;
      }
      var path = m.videoLocalPath;
      if (path.isEmpty) {
        path =
            await _waitForVideoPath(
              m.videoFileId,
              const Duration(seconds: 4),
            ) ??
            '';
        if (path.isNotEmpty) m.videoLocalPath = path;
      }
      if (path.isEmpty) {
        m.videoError = '暂时无法获取视频缓存路径，请重试';
        m.videoLoading = false;
        notifyListeners();
        return null;
      }
      if (m.videoTotalBytes <= 0 && m.videoSize > 0) {
        m.videoTotalBytes = m.videoSize;
      }
      final url = await _streamUrlFor(m);
      if (prefetched != null) {
        VideoStreamServer.instance.markRange(
          m.videoFileId,
          prefetched.offset,
          prefetched.length,
        );
      }
      _videoPrepared.add(m.videoFileId);
      if (_disposed) return null;
      m.videoLoading = true;
      notifyListeners();
      return url;
    } catch (e) {
      _videoPrepared.remove(m.videoFileId);
      _videoStreamOffsets.remove(m.videoFileId);
      m.videoError = e.toString().replaceFirst('Exception: ', '');
      m.videoLoading = false;
      VideoStreamServer.instance.failFile(m.videoFileId, m.videoError);
      if (!_disposed) notifyListeners();
      return null;
    }
  }

  /// 解析 MP4 顶层 box，提前把 moov 元数据区间下载落盘；不是 MP4 或失败时静默跳过。
  Future<({int offset, int length})?> _prefetchVideoMetadata(
    TgMessage m,
  ) async {
    try {
      final total = m.videoTotalBytes > 0 ? m.videoTotalBytes : m.videoSize;
      if (total <= 8) return null;
      final name = m.videoName.trim().toLowerCase();
      if (name.contains('.') &&
          !(name.endsWith('.mp4') ||
              name.endsWith('.m4v') ||
              name.endsWith('.mov') ||
              name.endsWith('.3gp'))) {
        return null;
      }
      var boxOffset = 0;
      for (var i = 0; i < 32 && boxOffset + 8 <= total; i++) {
        final head = await _readRemoteVideoRange(m, boxOffset, 16);
        if (head == null || head.length < 8) return null;
        final size32 = _be32(head, 0);
        final type = String.fromCharCodes(head.sublist(4, 8));
        if (!_isMp4BoxType(type)) return null;
        var size = size32;
        if (size32 == 1) {
          if (head.length < 16) return null;
          size = _be64(head, 8);
        } else if (size32 == 0) {
          size = total - boxOffset;
        }
        if (size < 8 || boxOffset + size > total) return null;
        if (type == 'moov') {
          if (size > 64 * 1024 * 1024) return null;
          await _downloadRemoteVideoRange(m, boxOffset, size);
          return (offset: boxOffset, length: size);
        }
        boxOffset += size;
      }
    } catch (_) {}
    return null;
  }

  Future<void> _downloadRemoteVideoRange(
    TgMessage m,
    int offset,
    int limit,
  ) async {
    final res = await invokeChecked('downloadFile', {
      'file_id': m.videoFileId,
      'priority': 32,
      'offset': offset,
      'limit': limit,
      'synchronous': true,
    }, const Duration(seconds: 50));
    _applyVideoFileState(m, Map<String, dynamic>.from(res));
  }

  Future<List<int>?> _readRemoteVideoRange(
    TgMessage m,
    int offset,
    int length,
  ) async {
    await _downloadRemoteVideoRange(m, offset, length);
    final path = m.videoLocalPath;
    if (path.isEmpty) return null;
    final file = File(path);
    if (!await file.exists()) return null;
    final raf = await file.open(mode: FileMode.read);
    try {
      final fileLength = await raf.length();
      if (offset >= fileLength) return null;
      final count = math.min(length, fileLength - offset);
      if (count <= 0) return null;
      await raf.setPosition(offset);
      return await raf.read(count);
    } finally {
      await raf.close();
    }
  }

  bool _isMp4BoxType(String type) {
    if (type.length != 4) return false;
    for (final c in type.codeUnits) {
      if (c < 0x20 || c > 0x7e) return false;
    }
    return true;
  }

  int _be32(List<int> bytes, int offset) {
    return ((bytes[offset] & 0xff) << 24) |
        ((bytes[offset + 1] & 0xff) << 16) |
        ((bytes[offset + 2] & 0xff) << 8) |
        (bytes[offset + 3] & 0xff);
  }

  int _be64(List<int> bytes, int offset) {
    var value = 0;
    for (var i = 0; i < 8; i++) {
      value = (value * 256) + (bytes[offset + i] & 0xff);
    }
    return value;
  }

  Future<String?> _waitForVideoPath(int fileId, Duration timeout) {
    final known = _videoLocalPathFor(fileId);
    if (known.isNotEmpty) return Future.value(known);
    final completer = Completer<String>();
    _videoPathWaiters.putIfAbsent(fileId, () => []).add(completer);
    return completer.future.timeout(
      timeout,
      onTimeout: () {
        final list = _videoPathWaiters[fileId];
        if (list != null) {
          list.remove(completer);
          if (list.isEmpty) _videoPathWaiters.remove(fileId);
        }
        return '';
      },
    );
  }

  String _videoLocalPathFor(int fileId) {
    final targets = _videoMessages[fileId];
    if (targets == null) return '';
    for (final m in targets) {
      if (m.videoLocalPath.isNotEmpty) return m.videoLocalPath;
    }
    return '';
  }

  void _completeVideoPathWaiters(int fileId, String path) {
    final list = _videoPathWaiters.remove(fileId);
    if (list == null) return;
    for (final c in list) {
      if (!c.isCompleted) c.complete(path);
    }
  }

  void _applyVideoFileState(
    TgMessage m,
    Map<String, dynamic> file, {
    bool markActive = false,
  }) {
    final local = file['local'];
    if (local is! Map) return;
    final path = (local['path'] as String?) ?? '';
    final completed = local['is_downloading_completed'] == true;
    final offset = _int(local['download_offset']);
    final prefix = _int(local['downloaded_prefix_size']);
    final fileSize = _int(file['size']) > 0
        ? _int(file['size'])
        : _int(file['expected_size']);
    if (path.isNotEmpty && path != m.videoLocalPath) {
      m.videoLocalPath = path;
      _completeVideoPathWaiters(m.videoFileId, path);
    }
    if (fileSize > 0) m.videoTotalBytes = fileSize;
    if (m.videoTotalBytes <= 0 && m.videoSize > 0)
      m.videoTotalBytes = m.videoSize;
    var available = offset == 0 ? prefix : 0;
    if (completed && m.videoTotalBytes > 0)
      available = math.max(available, m.videoTotalBytes);
    if (available > m.videoDownloadedBytes) m.videoDownloadedBytes = available;
    if (completed) {
      m.videoLoading = false;
      m.videoError = null;
      if (path.isNotEmpty) {
        m.videoPath = path;
        unawaited(_exportDownloadedFile(path, m.videoName, 'video', m.id));
      }
      if (m.videoTotalBytes > 0) m.videoDownloadedBytes = m.videoTotalBytes;
    } else if (markActive) {
      m.videoLoading = true;
    }
  }

  void _notifyVideoProgress() {
    final now = DateTime.now();
    if (now.difference(_lastVideoProgressTickAt) <
        const Duration(milliseconds: 150)) {
      return;
    }
    _lastVideoProgressTickAt = now;
    if (!_disposed) videoProgressTick.value++;
  }

  void _applyFileUpdate(Map<String, dynamic> file) {
    final id = _int(file['id']);
    if (id <= 0) return;
    final local = file['local'];
    final path = local is Map ? ((local['path'] as String?) ?? '') : '';
    final completed = local is Map && local['is_downloading_completed'] == true;
    final offset = local is Map ? _int(local['download_offset']) : 0;
    final prefix = local is Map ? _int(local['downloaded_prefix_size']) : 0;
    final fileSize = _int(file['size']) > 0
        ? _int(file['size'])
        : _int(file['expected_size']);
    final targets = _videoMessages[id];
    var total = fileSize;
    if (total <= 0 && targets != null) {
      for (final m in targets) {
        if (m.videoTotalBytes > 0) {
          total = m.videoTotalBytes;
          break;
        }
        if (m.videoSize > 0) {
          total = m.videoSize;
          break;
        }
      }
    }
    var available = offset == 0 ? prefix : 0;
    if (completed && total > 0) available = math.max(available, total);
    VideoStreamServer.instance.updateFile(
      fileId: id,
      path: path,
      totalBytes: total,
      availableBytes: available,
      completed: completed,
      downloadOffset: offset,
      prefixBytes: prefix,
    );
    if (path.isNotEmpty) _completeVideoPathWaiters(id, path);
    if (targets == null || targets.isEmpty) return;
    var changed = false;
    var progressChanged = false;
    for (final m in targets.toList()) {
      if (path.isNotEmpty && path != m.videoLocalPath) {
        m.videoLocalPath = path;
        changed = true;
      }
      if (total > 0 && total != m.videoTotalBytes) {
        m.videoTotalBytes = total;
        changed = true;
      }
      if (available > m.videoDownloadedBytes) {
        m.videoDownloadedBytes = available;
        progressChanged = true;
      }
      if (completed) {
        if (path.isNotEmpty && m.videoPath != path) {
          m.videoPath = path;
          changed = true;
        }
        if (m.videoLoading) {
          m.videoLoading = false;
          changed = true;
        }
        if (m.videoError != null) {
          m.videoError = null;
          changed = true;
        }
      } else if (path.isNotEmpty &&
          !m.videoLoading &&
          m.videoDownloadedBytes > 0) {
        m.videoLoading = true;
        changed = true;
      }
    }
    if (changed) {
      if (!_disposed) notifyListeners();
    } else if (progressChanged) {
      _notifyVideoProgress();
    }
  }

  /// 下载视频消息到本地并写回 [TgMessage.videoPath]；用于非 Android 平台或收藏/网盘完整下载。
  Future<void> downloadVideo(TgMessage m) async {
    if (!m.isVideo || m.videoFileId <= 0 || m.videoLoading) return;
    if (m.videoPath.isNotEmpty && File(m.videoPath).existsSync()) return;
    m.videoLoading = true;
    m.videoError = null;
    notifyListeners();
    try {
      if (demo) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        final dir = Directory(
          '${demoDataDir.isEmpty ? Directory.systemTemp.path : demoDataDir}${Platform.pathSeparator}demo',
        )..createSync(recursive: true);
        final safeName = m.videoName.trim().isEmpty
            ? 'demo_video.mp4'
            : m.videoName.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
        final file = File('${dir.path}${Platform.pathSeparator}$safeName');
        file.writeAsStringSync(
          '这是演示模式生成的占位视频文件，用来验证视频消息的下载流程。\n文件名：$safeName\n',
          flush: true,
        );
        m.videoPath = file.path;
        m.videoLocalPath = file.path;
        return;
      }
      final res = await invokeChecked('downloadFile', {
        'file_id': m.videoFileId,
        'priority': downloadPriority,
        'offset': 0,
        'limit': 0,
        'synchronous': true,
      }, const Duration(minutes: 20));
      final local = res['local'];
      final path = (local is Map) ? ((local['path'] as String?) ?? '') : '';
      final done = local is Map && local['is_downloading_completed'] == true;
      if (done && path.isNotEmpty && File(path).existsSync()) {
        m.videoPath = path;
        m.videoLocalPath = path;
        unawaited(_exportDownloadedFile(path, m.videoName, 'video', m.id));
        final total = _int(res['size']) > 0 ? _int(res['size']) : m.videoSize;
        if (total > 0) {
          m.videoTotalBytes = total;
          m.videoDownloadedBytes = total;
        }
      } else {
        m.videoError = '视频下载未完成';
      }
    } catch (e) {
      m.videoError = e.toString().replaceFirst('Exception: ', '');
    } finally {
      m.videoLoading = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// 下载贴纸缩略图（webp/png）到本地并写回 [TgMessage.stickerPath]；进入会话时自动触发。
  Future<void> downloadSticker(TgMessage m) async {
    if (!m.isSticker || m.stickerFileId <= 0 || m.stickerLoading) return;
    if (m.stickerPath.isNotEmpty && File(m.stickerPath).existsSync()) return;
    m.stickerLoading = true;
    m.stickerError = null;
    notifyListeners();
    try {
      if (demo) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        if (demoStickerPath.isNotEmpty && File(demoStickerPath).existsSync()) {
          m.stickerPath = demoStickerPath;
        } else {
          m.stickerError = '演示贴纸文件不存在';
        }
        return;
      }
      final res = await invokeChecked('downloadFile', {
        'file_id': m.stickerFileId,
        'priority': downloadPriority,
        'offset': 0,
        'limit': 0,
        'synchronous': true,
      }, const Duration(seconds: 120));
      final local = res['local'];
      final path = (local is Map) ? ((local['path'] as String?) ?? '') : '';
      final done = local is Map && local['is_downloading_completed'] == true;
      if (done && path.isNotEmpty && File(path).existsSync()) {
        m.stickerPath = path;
        _markMessageCacheDirty(m.chatId);
      } else {
        m.stickerError = '贴纸下载未完成';
      }
    } catch (e) {
      m.stickerError = e.toString().replaceFirst('Exception: ', '');
    } finally {
      m.stickerLoading = false;
      notifyListeners();
    }
  }

  /// 静默下载视频缩略图；失败保持渐变占位，不打扰用户。
  Future<void> downloadVideoThumb(TgMessage m) async {
    if (demo ||
        !m.isVideo ||
        m.videoThumbFileId == 0 ||
        m.videoThumbRequested ||
        m.videoThumbLoading)
      return;
    if (m.videoThumbPath.isNotEmpty && File(m.videoThumbPath).existsSync())
      return;
    m.videoThumbRequested = true;
    m.videoThumbLoading = true;
    final fid = m.videoThumbFileId;
    try {
      final res = await invokeChecked('downloadFile', {
        'file_id': fid,
        'priority': 12,
        'offset': 0,
        'limit': 0,
        'synchronous': true,
      }, const Duration(seconds: 45));
      if (_disposed || m.videoThumbFileId != fid) return;
      final local = res['local'];
      final path = (local is Map) ? ((local['path'] as String?) ?? '') : '';
      final done = local is Map && local['is_downloading_completed'] == true;
      if (done && path.isNotEmpty && File(path).existsSync()) {
        m.videoThumbPath = path;
        _markMessageCacheDirty(m.chatId);
      }
    } catch (_) {
      // 缩略图加载失败保持占位，不打扰用户
    } finally {
      if (m.videoThumbFileId == fid) m.videoThumbLoading = false;
      if (!_disposed) notifyListeners();
    }
  }

  // ─────────────── cross-chat media search (videos / netdisk) ───────────────

  /// 跨主会话列表聚合媒体消息：
  /// - [filter] 传 TDLib SearchMessagesFilter 类型，例如 searchMessagesFilterVideo /
  ///   searchMessagesFilterDocument / searchMessagesFilterPhoto；
  /// - 返回本页消息与下一页游标；演示模式从本地演示消息里按类型过滤。
  Future<MediaSlice> searchMedia(
    String filter, {
    String offset = '',
    int limit = 40,
  }) async {
    if (demo) {
      final all = <TgMessage>[];
      final seen = <String>{};
      for (final list in messages.values) {
        for (final m in list) {
          final match = switch (filter) {
            'searchMessagesFilterVideo' => m.isVideo,
            'searchMessagesFilterDocument' => m.isDocument,
            'searchMessagesFilterPhoto' => m.isPhoto,
            'searchMessagesFilterAudio' => m.isAudio,
            _ => false,
          };
          if (!match) continue;
          if (seen.add('${m.chatId}:${m.id}')) all.add(m);
        }
      }
      all.sort((a, b) => b.date.compareTo(a.date));
      final start = int.tryParse(offset) ?? 0;
      if (start >= all.length) {
        return MediaSlice(messages: const [], nextOffset: '', hasMore: false);
      }
      final end = (start + limit).clamp(0, all.length);
      return MediaSlice(
        messages: all.sublist(start, end),
        nextOffset: end < all.length ? '$end' : '',
        hasMore: end < all.length,
        total: all.length,
      );
    }

    final res = await invokeChecked('searchMessages', {
      'chat_list': {'@type': 'chatListMain'},
      'query': '',
      'offset': offset,
      'limit': limit,
      'filter': {'@type': filter},
      'min_date': 0,
      'max_date': 0,
    }, const Duration(seconds: 30));

    dynamic rawList = res['messages'];
    dynamic found = res['found_messages'];
    if (rawList == null && found is Map) rawList = found['messages'];
    final out = <TgMessage>[];
    final seen = <String>{};
    if (rawList is List) {
      for (final item in rawList) {
        if (item is! Map) continue;
        Map<String, dynamic> raw;
        if (item['message'] is Map) {
          raw = Map<String, dynamic>.from(item['message'] as Map);
          raw['chat_id'] ??= item['chat_id'];
        } else {
          raw = Map<String, dynamic>.from(item);
        }
        final m = TgMessage.fromRaw(raw);
        if (m.id == 0) continue;
        if (!seen.add('${m.chatId}:${m.id}')) continue;
        out.add(m);
      }
    }

    String next = '';
    final directNext = res['next_offset'];
    if (directNext is String) {
      next = directNext;
    } else if (found is Map && found['next_offset'] is String) {
      next = found['next_offset'] as String;
    }
    final total = (res['total_count'] is num)
        ? (res['total_count'] as num).toInt()
        : 0;
    return MediaSlice(
      messages: out,
      nextOffset: next,
      hasMore: next.isNotEmpty && out.isNotEmpty,
      total: total,
    );
  }

  /// 最近通话：调用 TDLib `searchCallMessages`，解析 `messageCall` 通话记录。
  /// `onlyMissed` 为 true 时只返回未接来电；`offset` 为 TDLib 下一页游标。
  Future<MediaSlice> searchCallMessages({
    String offset = '',
    int limit = 40,
    bool onlyMissed = false,
  }) async {
    if (demo) {
      final all = <TgMessage>[];
      final seen = <String>{};
      for (final list in messages.values) {
        for (final m in list) {
          if (!m.isCall) continue;
          if (onlyMissed && !m.callMissed) continue;
          if (seen.add('${m.chatId}:${m.id}')) all.add(m);
        }
      }
      all.sort((a, b) => b.date.compareTo(a.date));
      final start = int.tryParse(offset) ?? 0;
      if (start >= all.length) {
        return MediaSlice(messages: const [], nextOffset: '', hasMore: false);
      }
      final end = (start + limit).clamp(0, all.length);
      return MediaSlice(
        messages: all.sublist(start, end),
        nextOffset: end < all.length ? '$end' : '',
        hasMore: end < all.length,
        total: all.length,
      );
    }

    final res = await invokeChecked('searchCallMessages', {
      'offset': offset,
      'limit': limit,
      'only_missed': onlyMissed,
    }, const Duration(seconds: 30));
    final rawList = res['messages'];
    final out = <TgMessage>[];
    final seen = <String>{};
    if (rawList is List) {
      for (final item in rawList) {
        if (item is! Map) continue;
        final raw = Map<String, dynamic>.from(item);
        final m = TgMessage.fromRaw(raw);
        if (m.id == 0 || !m.isCall) continue;
        if (!seen.add('${m.chatId}:${m.id}')) continue;
        out.add(m);
      }
    }
    final next = res['next_offset'];
    final nextOffset = next is String ? next : '';
    final total = res['total_count'] is num
        ? (res['total_count'] as num).toInt()
        : 0;
    return MediaSlice(
      messages: out,
      nextOffset: nextOffset,
      hasMore: nextOffset.isNotEmpty && out.isNotEmpty,
      total: total,
    );
  }

  /// 话题标签搜索：在指定会话或全部主会话里搜索包含 #标签 的消息。
  Future<MediaSlice> searchHashtagMessages({
    required String tag,
    int? chatId,
    String offset = '',
    int limit = 50,
  }) async {
    final clean = tag.trim().replaceFirst(RegExp(r'^#+'), '');
    if (clean.isEmpty) {
      return MediaSlice(messages: const [], nextOffset: '', hasMore: false);
    }
    final query = '#$clean';
    final lowerQuery = query.toLowerCase();
    if (demo) {
      final all = <TgMessage>[];
      final seen = <String>{};
      final sources = (chatId != null && chatId != 0)
          ? [messagesOf(chatId)]
          : messages.values.toList();
      for (final list in sources) {
        for (final m in list) {
          final body = '${m.translatableText} ${m.caption} ${m.text}'
              .toLowerCase();
          if (!body.contains(lowerQuery)) continue;
          if (!seen.add('${m.chatId}:${m.id}')) continue;
          all.add(m);
        }
      }
      all.sort((a, b) => b.date.compareTo(a.date));
      final start = int.tryParse(offset) ?? 0;
      if (start >= all.length) {
        return MediaSlice(messages: const [], nextOffset: '', hasMore: false);
      }
      final end = (start + limit).clamp(0, all.length);
      return MediaSlice(
        messages: all.sublist(start, end),
        nextOffset: end < all.length ? '$end' : '',
        hasMore: end < all.length,
      );
    }

    if (chatId != null && chatId != 0) {
      final fromMessageId = int.tryParse(offset) ?? 0;
      final res = await invokeChecked('searchChatMessages', {
        'chat_id': chatId,
        'query': query,
        'from_message_id': fromMessageId,
        'offset': fromMessageId == 0 ? 0 : -1,
        'limit': limit,
        'filter': {'@type': 'searchMessagesFilterEmpty'},
        'topic_id': null,
        'sender_id': null,
      }, const Duration(seconds: 30));
      final out = <TgMessage>[];
      final seen = <String>{};
      final rawList = res['messages'];
      if (rawList is List) {
        for (final raw in rawList) {
          if (raw is! Map) continue;
          final m = TgMessage.fromRaw(Map<String, dynamic>.from(raw));
          if (m.id == 0) continue;
          if (m.chatId == 0) m.chatId = chatId;
          if (!seen.add('${m.chatId}:${m.id}')) continue;
          out.add(m);
        }
      }
      final next = out.length >= limit ? '${out.last.id}' : '';
      return MediaSlice(
        messages: out,
        nextOffset: next,
        hasMore: next.isNotEmpty,
      );
    }

    // 传 null 搜索全部非私密会话，主列表与归档会话都包含在内。
    final res = await invokeChecked('searchMessages', {
      'chat_list': null,
      'query': query,
      'offset': offset,
      'limit': limit,
      'filter': {'@type': 'searchMessagesFilterEmpty'},
      'min_date': 0,
      'max_date': 0,
    }, const Duration(seconds: 30));

    dynamic rawList = res['messages'];
    dynamic found = res['found_messages'];
    if (rawList == null && found is Map) rawList = found['messages'];
    final out = <TgMessage>[];
    final seen = <String>{};
    if (rawList is List) {
      for (final item in rawList) {
        if (item is! Map) continue;
        Map<String, dynamic> raw;
        if (item['message'] is Map) {
          raw = Map<String, dynamic>.from(item['message'] as Map);
          raw['chat_id'] ??= item['chat_id'];
        } else {
          raw = Map<String, dynamic>.from(item);
        }
        final m = TgMessage.fromRaw(raw);
        if (m.id == 0) continue;
        if (!seen.add('${m.chatId}:${m.id}')) continue;
        out.add(m);
      }
    }
    String next = '';
    final directNext = res['next_offset'];
    if (directNext is String) {
      next = directNext;
    } else if (found is Map && found['next_offset'] is String) {
      next = found['next_offset'] as String;
    }
    final totalRaw = res['total_count'];
    final total = totalRaw is num
        ? totalRaw.toInt()
        : (found is Map && found['total_count'] is num
              ? (found['total_count'] as num).toInt()
              : 0);
    return MediaSlice(
      messages: out,
      nextOffset: next,
      hasMore: next.isNotEmpty && out.isNotEmpty,
      total: total,
    );
  }

  /// 公开帖子标签搜索：调用 TDLib `searchPublicMessagesByTag` 搜索公开频道帖子，
  /// 不要求已关注频道；结果里的频道信息按需 `getChat` 补全并缓存供列表展示。
  Future<MediaSlice> searchPublicHashtagMessages({
    required String tag,
    String offset = '',
    int limit = 30,
  }) async {
    final clean = tag.trim().replaceFirst(RegExp(r'^#+'), '');
    if (clean.isEmpty) {
      return MediaSlice(messages: const [], nextOffset: '', hasMore: false);
    }
    if (demo) {
      return MediaSlice(messages: const [], nextOffset: '', hasMore: false);
    }
    final res = await invokeChecked('searchPublicMessagesByTag', {
      'tag': '#$clean',
      'offset': offset,
      'limit': limit,
    }, const Duration(seconds: 30));
    final out = <TgMessage>[];
    final seen = <String>{};
    final rawList = res['messages'];
    if (rawList is List) {
      for (final item in rawList) {
        if (item is! Map) continue;
        Map<String, dynamic> raw;
        if (item['message'] is Map) {
          raw = Map<String, dynamic>.from(item['message'] as Map);
          raw['chat_id'] ??= item['chat_id'];
        } else {
          raw = Map<String, dynamic>.from(item);
        }
        final m = TgMessage.fromRaw(raw);
        if (m.id == 0) continue;
        if (!seen.add('${m.chatId}:${m.id}')) continue;
        out.add(m);
      }
    }
    await _ensurePublicResultChats(out);
    final nextRaw = res['next_offset'];
    final next = nextRaw is String ? nextRaw : '';
    final totalRaw = res['total_count'];
    final total = totalRaw is num ? totalRaw.toInt() : 0;
    return MediaSlice(
      messages: out,
      nextOffset: next,
      hasMore: next.isNotEmpty && out.isNotEmpty,
      total: total,
    );
  }

  Future<void> _ensurePublicResultChats(List<TgMessage> messages) async {
    final missing = <int>{};
    for (final m in messages) {
      if (m.chatId != 0 && !chats.containsKey(m.chatId)) missing.add(m.chatId);
    }
    if (missing.isEmpty) return;
    await Future.wait(
      missing.map((id) async {
        try {
          final raw = await invokeChecked('getChat', {
            'chat_id': id,
          }, const Duration(seconds: 20));
          if (raw['@type'] == 'chat' && raw['id'] is num) {
            final chat = TgChat.fromRaw(Map<String, dynamic>.from(raw));
            chats[chat.id] = chat;
            unawaited(downloadAvatar(chat));
          }
        } catch (_) {
          // 频道信息补全失败时列表仍按占位标题展示，不阻塞搜索结果。
        }
      }),
    );
    if (!_disposed) notifyListeners();
  }

  /// 合并内存与磁盘消息缓存，供离线搜索使用；内存中的消息优先（内容更新）。
  List<TgMessage> _localSearchPool({int? chatId}) {
    final map = <String, TgMessage>{};
    final store = _store;
    if (chatId != null) {
      final disk = store?.readMessagesSync(chatId) ?? const <TgMessage>[];
      for (final m in disk) {
        if (m.id == 0) continue;
        final key = '${m.chatId == 0 ? chatId : m.chatId}:${m.id}';
        map[key] = m;
      }
      final memory = messages[chatId];
      if (memory != null) {
        for (final m in memory) {
          if (m.id == 0) continue;
          final key = '${m.chatId == 0 ? chatId : m.chatId}:${m.id}';
          map[key] = m;
        }
      }
    } else {
      final disk = store?.readAllCachedMessagesSync() ?? const <TgMessage>[];
      for (final m in disk) {
        if (m.id == 0) continue;
        map['${m.chatId}:${m.id}'] = m;
      }
      for (final list in messages.values) {
        for (final m in list) {
          if (m.id == 0) continue;
          map['${m.chatId}:${m.id}'] = m;
        }
      }
    }
    return map.values.toList(growable: false);
  }

  MediaSlice _localSearchSlice(
    String query,
    String offset,
    int limit, {
    int? chatId,
  }) {
    final lower = query.toLowerCase();
    final all = <TgMessage>[];
    for (final m in _localSearchPool(chatId: chatId)) {
      final body = '${m.translatableText} ${m.caption} ${m.text}'.toLowerCase();
      if (!body.contains(lower)) continue;
      all.add(m);
    }
    all.sort((a, b) {
      final byDate = b.date.compareTo(a.date);
      if (byDate != 0) return byDate;
      final byId = b.id.compareTo(a.id);
      if (byId != 0) return byId;
      return b.chatId.compareTo(a.chatId);
    });
    final start = int.tryParse(offset) ?? 0;
    if (start < 0 || start >= all.length) {
      return MediaSlice(messages: const [], nextOffset: '', hasMore: false);
    }
    final end = (start + limit).clamp(0, all.length);
    return MediaSlice(
      messages: all.sublist(start, end),
      nextOffset: end < all.length ? '$end' : '',
      hasMore: end < all.length,
    );
  }

  /// 全站内容搜索：按关键词搜索全部主会话消息；带 # 的关键词自动走话题搜索。
  Future<MediaSlice> searchContentMessages({
    required String query,
    String offset = '',
    int limit = 50,
  }) async {
    final q = query.trim();
    if (q.isEmpty) {
      return MediaSlice(messages: const [], nextOffset: '', hasMore: false);
    }
    if (q.startsWith('#')) {
      return searchHashtagMessages(tag: q, offset: offset, limit: limit);
    }
    if (demo) {
      final lower = q.toLowerCase();
      final all = <TgMessage>[];
      final seen = <String>{};
      for (final list in messages.values) {
        for (final m in list) {
          final body = '${m.translatableText} ${m.caption} ${m.text}'
              .toLowerCase();
          if (!body.contains(lower)) continue;
          if (!seen.add('${m.chatId}:${m.id}')) continue;
          all.add(m);
        }
      }
      all.sort((a, b) => b.date.compareTo(a.date));
      final start = int.tryParse(offset) ?? 0;
      if (start >= all.length) {
        return MediaSlice(messages: const [], nextOffset: '', hasMore: false);
      }
      final end = (start + limit).clamp(0, all.length);
      return MediaSlice(
        messages: all.sublist(start, end),
        nextOffset: end < all.length ? '$end' : '',
        hasMore: end < all.length,
      );
    }
    final Map<String, dynamic> res;
    try {
      res = await invokeChecked('searchMessages', {
        'chat_list': {'@type': 'chatListMain'},
        'query': q,
        'offset': offset,
        'limit': limit,
        'filter': {'@type': 'searchMessagesFilterEmpty'},
        'min_date': 0,
        'max_date': 0,
      }, const Duration(seconds: 30));
    } catch (_) {
      // 离线或搜索服务不可用时，退回到本地会话 · 消息缓存里查找。
      final local = _localSearchSlice(q, offset, limit);
      if (local.messages.isNotEmpty || offset.isNotEmpty) return local;
      rethrow;
    }
    dynamic rawList = res['messages'];
    dynamic found = res['found_messages'];
    if (rawList == null && found is Map) rawList = found['messages'];
    final out = <TgMessage>[];
    final seen = <String>{};
    if (rawList is List) {
      for (final item in rawList) {
        if (item is! Map) continue;
        Map<String, dynamic> raw;
        if (item['message'] is Map) {
          raw = Map<String, dynamic>.from(item['message'] as Map);
          raw['chat_id'] ??= item['chat_id'];
        } else {
          raw = Map<String, dynamic>.from(item);
        }
        final m = TgMessage.fromRaw(raw);
        if (m.id == 0) continue;
        if (!seen.add('${m.chatId}:${m.id}')) continue;
        out.add(m);
      }
    }
    String next = '';
    final directNext = res['next_offset'];
    if (directNext is String) {
      next = directNext;
    } else if (found is Map && found['next_offset'] is String) {
      next = found['next_offset'] as String;
    }
    return MediaSlice(
      messages: out,
      nextOffset: next,
      hasMore: next.isNotEmpty && out.isNotEmpty,
    );
  }

  /// 会话内搜索：只在指定会话的消息里按关键词查找，返回按时间倒序的结果。
  Future<MediaSlice> searchChatContentMessages({
    required int chatId,
    required String query,
    String offset = '',
    int limit = 40,
  }) async {
    final q = query.trim();
    if (q.isEmpty || chatId == 0) {
      return MediaSlice(messages: const [], nextOffset: '', hasMore: false);
    }
    if (demo) {
      return searchMessagesInList(
        messagesOf(chatId),
        q,
        offset: offset,
        limit: limit,
      );
    }
    final fromMessageId = int.tryParse(offset) ?? 0;
    final Map<String, dynamic> res;
    try {
      res = await invokeChecked('searchChatMessages', {
        'chat_id': chatId,
        'query': q,
        'from_message_id': fromMessageId,
        'offset': fromMessageId == 0 ? 0 : -1,
        'limit': limit,
        'filter': {'@type': 'searchMessagesFilterEmpty'},
        'topic_id': null,
        'sender_id': null,
      }, const Duration(seconds: 30));
    } catch (_) {
      // 离线搜索当前会话已缓存的最近消息。
      final local = _localSearchSlice(q, offset, limit, chatId: chatId);
      if (local.messages.isNotEmpty || offset.isNotEmpty) return local;
      rethrow;
    }
    final out = <TgMessage>[];
    final seen = <int>{};
    final rawList = res['messages'];
    if (rawList is List) {
      for (final raw in rawList) {
        if (raw is! Map) continue;
        final m = TgMessage.fromRaw(Map<String, dynamic>.from(raw));
        if (m.id == 0 || !seen.add(m.id)) continue;
        if (m.chatId == 0) m.chatId = chatId;
        out.add(m);
      }
    }
    final next = out.length >= limit ? '${out.last.id}' : '';
    return MediaSlice(
      messages: out,
      nextOffset: next,
      hasMore: next.isNotEmpty,
    );
  }

  /// 我的收藏：读取 Telegram 收藏夹（Saved Messages）里的消息。
  /// 演示模式取「收藏夹」会话；真实模式按自己的用户 id 作为收藏夹 chat_id 调 searchChatMessages。
  Future<MediaSlice> fetchSavedMessages({
    String offset = '',
    int limit = 40,
  }) async {
    if (demo) {
      final saved = chats.values.where(
        (c) => c.id == 5 || c.title == '收藏夹' || c.title == 'Saved Messages',
      );
      final all = <TgMessage>[];
      if (saved.isNotEmpty) {
        final id = saved.first.id;
        all.addAll(messagesOf(id));
      }
      all.sort((a, b) => b.date.compareTo(a.date));
      final start = int.tryParse(offset) ?? 0;
      if (start >= all.length) {
        return MediaSlice(messages: const [], nextOffset: '', hasMore: false);
      }
      final end = (start + limit).clamp(0, all.length);
      return MediaSlice(
        messages: all.sublist(start, end),
        nextOffset: end < all.length ? '$end' : '',
        hasMore: end < all.length,
      );
    }

    var uid = meId;
    if (uid <= 0) {
      final me = await invokeChecked(
        'getMe',
        null,
        const Duration(seconds: 15),
      );
      uid = _int(me['id']);
      if (uid > 0) meId = uid;
    }
    if (uid <= 0) throw Exception('无法读取收藏夹');
    final fromId = int.tryParse(offset) ?? 0;
    final res = await invokeChecked('searchChatMessages', {
      'chat_id': uid,
      'query': '',
      'from_message_id': fromId,
      'offset': 0,
      'limit': limit,
      'filter': {'@type': 'searchMessagesFilterEmpty'},
      'topic_id': null,
      'sender_id': null,
    }, const Duration(seconds: 30));

    final out = <TgMessage>[];
    final seen = <String>{};
    final rawList = res['messages'];
    if (rawList is List) {
      for (final raw in rawList) {
        if (raw is! Map) continue;
        final m = TgMessage.fromRaw(Map<String, dynamic>.from(raw));
        if (m.id == 0) continue;
        if (m.chatId <= 0) m.chatId = uid;
        if (!seen.add('${m.chatId}:${m.id}')) continue;
        final hasContent =
            m.translatableText.trim().isNotEmpty ||
            m.hasWebPage ||
            m.isPhoto ||
            m.isDocument ||
            m.isVideo ||
            m.isVoice ||
            m.isSticker;
        if (!hasContent) continue;
        out.add(m);
      }
    }
    final oldestId = out.isEmpty ? 0 : out.last.id;
    final hasMore = rawList is List && rawList.length >= limit && oldestId > 0;
    return MediaSlice(
      messages: out,
      nextOffset: hasMore ? '$oldestId' : '',
      hasMore: hasMore,
    );
  }

  // ─────────────── channel timeline ───────────────

  /// 聚合已加入频道的最近帖子，按时间倒序（首页，一次性加载）。
  Future<List<TimelinePost>> fetchTimeline({
    int perChannel = 12,
    int limit = 40,
  }) async {
    final slice = await fetchTimelineSlice(
      perChannel: perChannel,
      limit: limit,
    );
    return slice.posts;
  }

  /// 分页拉取频道 Timeline：
  /// - [cursors] 记录每个频道上次加载到的最旧消息 id（没有记录表示该频道从头开始）；
  /// - 返回本页帖子、更新后的游标，以及已经确认没有更早帖子的频道集合；
  /// - 真实模式对每个频道调用 getChatHistory(from_message_id=cursor, offset=0, limit=perChannel)；
  /// - 演示模式首次调用返回全部帖子，之后返回空页并标记所有频道已到底。
  Future<TimelineSlice> fetchTimelineSlice({
    Map<int, int> cursors = const {},
    int perChannel = 12,
    int limit = 40,
  }) async {
    final posts = <TimelinePost>[];
    final next = <int, int>{...cursors};
    final exhausted = <int>{};

    if (demo) {
      for (final c in chats.values.where((c) => c.isChannel)) {
        if (cursors.containsKey(c.id)) {
          exhausted.add(c.id);
          continue;
        }
        for (final m in messagesOf(c.id)) {
          posts.add(TimelinePost(chatId: c.id, chatTitle: c.title, message: m));
        }
        next[c.id] = 0; // 只要出现游标就表示该频道在演示模式下已经全部取过
      }
      posts.sort((a, b) => b.message.date.compareTo(a.message.date));
      return TimelineSlice(
        posts: posts.take(limit).toList(),
        cursors: next,
        exhausted: exhausted,
      );
    }

    final channelList =
        chats.values.where((c) => c.isChannel && c.inMainList).toList()
          ..sort((a, b) => b.lastDate.compareTo(a.lastDate));
    for (final c in channelList.take(12)) {
      if (exhausted.contains(c.id)) continue;
      try {
        final res = await invokeChecked('getChatHistory', {
          'chat_id': c.id,
          'from_message_id': cursors[c.id] ?? 0,
          'offset': 0,
          'limit': perChannel,
          'only_local': false,
        }, const Duration(seconds: 20));
        final rawMsgs = res['messages'];
        if (rawMsgs is! List || rawMsgs.isEmpty) {
          exhausted.add(c.id);
          continue;
        }
        var oldestId = 0;
        for (final raw in rawMsgs) {
          if (raw is! Map) continue;
          final m = TgMessage.fromRaw(Map<String, dynamic>.from(raw));
          if (oldestId == 0 || (m.id > 0 && m.id < oldestId)) oldestId = m.id;
          if (m.translatableText.trim().isEmpty) continue;
          posts.add(TimelinePost(chatId: c.id, chatTitle: c.title, message: m));
        }
        if (oldestId == 0) {
          exhausted.add(c.id);
        } else {
          next[c.id] = oldestId;
        }
      } catch (_) {
        // 单个频道拉取失败不影响其它频道；不推进它的游标，下次还可以重试
      }
    }
    posts.sort((a, b) => b.message.date.compareTo(a.message.date));
    return TimelineSlice(
      posts: posts.take(limit).toList(),
      cursors: next,
      exhausted: exhausted,
    );
  }

  int _nextDemoMessageId(int chatId) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var maxId = 0;
    for (final m in messages[chatId] ?? const <TgMessage>[]) {
      if (m.id > maxId) maxId = m.id;
    }
    return maxId >= now ? maxId + 1 : now;
  }

  Future<void> sendText(
    int chatId,
    String text, {
    int? replyToMessageId,
    List<Map<String, dynamic>> entities = const [],
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final replyId = replyToMessageId ?? 0;
    if (demo) {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final m = TgMessage(
        id: _nextDemoMessageId(chatId),
        chatId: chatId,
        isOutgoing: true,
        date: now,
        text: trimmed,
        replyToMessageId: replyId > 0 ? replyId : 0,
      );
      messages.putIfAbsent(chatId, () => []).add(m);
      final c = chats[chatId];
      if (c != null) {
        c.lastText = trimmed;
        c.lastDate = now;
        c.lastMessageId = m.id;
      }
      notifyListeners();
      return;
    }
    final payload = <String, dynamic>{
      'chat_id': chatId,
      'input_message_content': {
        '@type': 'inputMessageText',
        'text': {
          '@type': 'formattedText',
          'text': trimmed,
          'entities': entities,
        },
      },
    };
    if (replyId > 0) {
      payload['reply_to'] = {
        '@type': 'inputMessageReplyToMessage',
        'message_id': replyId,
        'quote': null,
        'checklist_task_id': 0,
        'poll_option_id': '',
      };
    }
    final resp = await invokeChecked(
      'sendMessage',
      payload,
      const Duration(seconds: 50),
    );
    if (resp['@type'] == 'message') {
      final m = TgMessage.fromRaw(Map<String, dynamic>.from(resp));
      _upsertMessage(m);
      final c = chats[chatId];
      if (c != null) {
        c.lastText = m.text;
        c.lastDate = m.date;
        c.lastMessageId = m.id;
      }
      notifyListeners();
    }
  }

  /// 发送本地图片、视频、音频或普通文件。
  Future<void> sendLocalMedia(
    int chatId,
    PickedLocalFile file, {
    required LocalMediaKind kind,
    String caption = '',
    int? replyToMessageId,
  }) async {
    final trimmedCaption = caption.trim();
    final replyId = replyToMessageId ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (demo) {
      late final TgMessage m;
      switch (kind) {
        case LocalMediaKind.photo:
          m = TgMessage(
            id: _nextDemoMessageId(chatId),
            chatId: chatId,
            isOutgoing: true,
            date: now,
            text: trimmedCaption.isEmpty ? '[图片]' : '[图片] $trimmedCaption',
            caption: trimmedCaption,
            isPhoto: true,
            photoPath: file.path,
            replyToMessageId: replyId > 0 ? replyId : 0,
          );
          break;
        case LocalMediaKind.video:
          m = TgMessage(
            id: _nextDemoMessageId(chatId),
            chatId: chatId,
            isOutgoing: true,
            date: now,
            text: trimmedCaption.isEmpty ? '[视频]' : '[视频] $trimmedCaption',
            caption: trimmedCaption,
            isVideo: true,
            videoName: file.name,
            videoSize: file.size,
            videoDuration: file.durationSeconds,
            videoPath: file.path,
            replyToMessageId: replyId > 0 ? replyId : 0,
          );
          break;
        case LocalMediaKind.voice:
          m = TgMessage(
            id: _nextDemoMessageId(chatId),
            chatId: chatId,
            isOutgoing: true,
            date: now,
            text: trimmedCaption.isEmpty ? '[语音]' : '[语音] $trimmedCaption',
            caption: trimmedCaption,
            isVoice: true,
            voiceDuration: file.durationSeconds > 0 ? file.durationSeconds : 1,
            voiceSize: file.size,
            voicePath: file.path,
            replyToMessageId: replyId > 0 ? replyId : 0,
          );
          break;
        case LocalMediaKind.audio:
          final title = mediaTitleFromFileName(file.name);
          m = TgMessage(
            id: _nextDemoMessageId(chatId),
            chatId: chatId,
            isOutgoing: true,
            date: now,
            text: trimmedCaption.isEmpty
                ? '[音频] $title'
                : '[音频] $trimmedCaption',
            caption: trimmedCaption,
            isAudio: true,
            audioTitle: title,
            audioFileName: file.name,
            audioSize: file.size,
            audioDuration: file.durationSeconds,
            audioPath: file.path,
            replyToMessageId: replyId > 0 ? replyId : 0,
          );
          break;
        case LocalMediaKind.file:
          m = TgMessage(
            id: _nextDemoMessageId(chatId),
            chatId: chatId,
            isOutgoing: true,
            date: now,
            text: trimmedCaption.isEmpty
                ? '[文件] ${file.name}'
                : '[文件] $trimmedCaption',
            caption: trimmedCaption,
            isDocument: true,
            docName: file.name,
            docSize: file.size,
            docPath: file.path,
            replyToMessageId: replyId > 0 ? replyId : 0,
          );
          break;
      }
      messages.putIfAbsent(chatId, () => []).add(m);
      final c = chats[chatId];
      if (c != null) {
        c.lastText = m.text;
        c.lastDate = now;
        c.lastMessageId = m.id;
      }
      notifyListeners();
      return;
    }
    final localFile = {'@type': 'inputFileLocal', 'path': file.path};
    final content = localMediaInputContent(
      kind: kind,
      localFile: localFile,
      fileName: file.name,
      caption: trimmedCaption,
      durationSeconds: file.durationSeconds,
      width: file.width,
      height: file.height,
    );
    final payload = <String, dynamic>{
      'chat_id': chatId,
      'input_message_content': content,
    };
    if (replyId > 0) {
      payload['reply_to'] = {
        '@type': 'inputMessageReplyToMessage',
        'message_id': replyId,
        'quote': null,
        'checklist_task_id': 0,
        'poll_option_id': '',
      };
    }
    final resp = await invokeChecked(
      'sendMessage',
      payload,
      const Duration(seconds: 120),
    );
    if (resp['@type'] == 'message') {
      final m = TgMessage.fromRaw(Map<String, dynamic>.from(resp));
      if (m.date <= 0) m.date = now;
      switch (kind) {
        case LocalMediaKind.photo:
          m.isPhoto = true;
          if (m.photoPath.isEmpty) m.photoPath = file.path;
          break;
        case LocalMediaKind.video:
          m.isVideo = true;
          if (m.videoName.isEmpty) m.videoName = file.name;
          if (m.videoSize <= 0) m.videoSize = file.size;
          if (m.videoDuration <= 0 && file.durationSeconds > 0) {
            m.videoDuration = file.durationSeconds;
          }
          if (m.videoPath.isEmpty) m.videoPath = file.path;
          break;
        case LocalMediaKind.voice:
          m.isVoice = true;
          if (m.voiceDuration <= 0 && file.durationSeconds > 0) {
            m.voiceDuration = file.durationSeconds;
          }
          if (m.voiceSize <= 0) m.voiceSize = file.size;
          if (m.voicePath.isEmpty) m.voicePath = file.path;
          break;
        case LocalMediaKind.audio:
          m.isAudio = true;
          if (m.audioTitle.isEmpty) {
            m.audioTitle = mediaTitleFromFileName(file.name);
          }
          if (m.audioFileName.isEmpty) m.audioFileName = file.name;
          if (m.audioSize <= 0) m.audioSize = file.size;
          if (m.audioDuration <= 0 && file.durationSeconds > 0) {
            m.audioDuration = file.durationSeconds;
          }
          if (m.audioPath.isEmpty) m.audioPath = file.path;
          break;
        case LocalMediaKind.file:
          m.isDocument = true;
          if (m.docName.isEmpty) m.docName = file.name;
          if (m.docSize <= 0) m.docSize = file.size;
          if (m.docPath.isEmpty) m.docPath = file.path;
          break;
      }
      _upsertMessage(m);
      final c = chats[chatId];
      if (c != null) {
        c.lastText = m.text;
        c.lastDate = m.date;
        c.lastMessageId = m.id;
      }
      notifyListeners();
    }
  }

  /// 把多张图片或多个视频作为 Telegram 相册（sendMultiMedia）发送。
  Future<void> sendLocalAlbum(
    int chatId,
    List<PickedLocalFile> files, {
    required LocalMediaKind kind,
    String caption = '',
    int? replyToMessageId,
  }) async {
    if (files.length < 2) return;
    final trimmedCaption = caption.trim();
    final replyId = replyToMessageId ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final isVideo = kind == LocalMediaKind.video;
    if (demo) {
      final albumId = DateTime.now().microsecondsSinceEpoch;
      final list = messages.putIfAbsent(chatId, () => []);
      var index = 0;
      TgMessage? last;
      for (final file in files) {
        final cap = index == 0 ? trimmedCaption : '';
        final m = isVideo
            ? TgMessage(
                id: _nextDemoMessageId(chatId),
                chatId: chatId,
                isOutgoing: true,
                date: now,
                text: cap.isEmpty ? '[视频]' : '[视频] $cap',
                caption: cap,
                isVideo: true,
                videoName: file.name,
                videoSize: file.size,
                videoDuration: file.durationSeconds,
                videoPath: file.path,
                mediaAlbumId: albumId,
                replyToMessageId: replyId > 0 ? replyId : 0,
              )
            : TgMessage(
                id: _nextDemoMessageId(chatId),
                chatId: chatId,
                isOutgoing: true,
                date: now,
                text: cap.isEmpty ? '[图片]' : '[图片] $cap',
                caption: cap,
                isPhoto: true,
                photoPath: file.path,
                mediaAlbumId: albumId,
                replyToMessageId: replyId > 0 ? replyId : 0,
              );
        list.add(m);
        last = m;
        index++;
      }
      if (last != null) {
        final c = chats[chatId];
        if (c != null) {
          c.lastText = last.text;
          c.lastDate = now;
          c.lastMessageId = last.id;
        }
      }
      notifyListeners();
      return;
    }
    final payload = <String, dynamic>{
      'chat_id': chatId,
      'caption': trimmedCaption,
      'items': files
          .map(
            (f) => <String, dynamic>{
              'kind': isVideo ? 'video' : 'photo',
              'path': f.path,
              'name': f.name,
              'mime': f.mime,
              'duration': f.durationSeconds,
              'width': f.width,
              'height': f.height,
            },
          )
          .toList(growable: false),
    };
    if (replyId > 0) {
      payload['reply_to'] = {
        '@type': 'inputMessageReplyToMessage',
        'message_id': replyId,
        'quote': null,
        'checklist_task_id': 0,
        'poll_option_id': '',
      };
    }
    final resp = await invokeChecked(
      'sendAlbum',
      payload,
      const Duration(seconds: 300),
    );
    final rawMessages = resp['messages'];
    if (rawMessages is List) {
      var index = 0;
      TgMessage? last;
      for (final raw in rawMessages) {
        if (raw is! Map) continue;
        final m = TgMessage.fromRaw(Map<String, dynamic>.from(raw));
        if (m.id <= 0) continue;
        if (m.chatId == 0) m.chatId = chatId;
        if (m.date <= 0) m.date = now;
        final file = files[index < files.length ? index : files.length - 1];
        if (isVideo) {
          m.isVideo = true;
          if (m.videoName.isEmpty) m.videoName = file.name;
          if (m.videoSize <= 0) m.videoSize = file.size;
          if (m.videoDuration <= 0 && file.durationSeconds > 0) {
            m.videoDuration = file.durationSeconds;
          }
          if (m.videoPath.isEmpty) m.videoPath = file.path;
        } else {
          m.isPhoto = true;
          if (m.photoPath.isEmpty) m.photoPath = file.path;
        }
        if (index == 0 &&
            m.caption.trim().isEmpty &&
            trimmedCaption.isNotEmpty) {
          m.caption = trimmedCaption;
        }
        _upsertMessage(m);
        last = m;
        index++;
      }
      if (last != null) {
        final c = chats[chatId];
        if (c != null) {
          c.lastText = last.text;
          c.lastDate = last.date;
          c.lastMessageId = last.id;
        }
      }
    }
    notifyListeners();
  }

  /// 创建并发送投票或测验消息（inputMediaPoll）。
  Future<void> sendPoll(
    int chatId, {
    required String question,
    required List<String> options,
    bool anonymous = true,
    bool allowsMultipleAnswers = false,
    bool quiz = false,
    int correctOptionIndex = -1,
    int? replyToMessageId,
  }) async {
    final q = question.trim();
    final opts = options
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList(growable: false);
    if (q.isEmpty || opts.length < 2) return;
    final replyId = replyToMessageId ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (demo) {
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final pollOptions = <TgPollOption>[];
      for (var i = 0; i < opts.length; i++) {
        pollOptions.add(
          TgPollOption(
            text: opts[i],
            optionValue: base64Encode(utf8.encode('demo-$stamp-$i')),
          ),
        );
      }
      final poll = TgPoll(
        question: q,
        options: pollOptions,
        isAnonymous: anonymous,
        allowsMultipleAnswers: allowsMultipleAnswers,
        isQuiz: quiz,
        correctOptionId: quiz ? correctOptionIndex : -1,
      );
      final m = TgMessage(
        id: _nextDemoMessageId(chatId),
        chatId: chatId,
        isOutgoing: true,
        date: now,
        text: '[投票] $q',
        poll: poll,
        replyToMessageId: replyId > 0 ? replyId : 0,
      );
      messages.putIfAbsent(chatId, () => []).add(m);
      final c = chats[chatId];
      if (c != null) {
        c.lastText = m.text;
        c.lastDate = now;
        c.lastMessageId = m.id;
      }
      notifyListeners();
      return;
    }
    final content = <String, dynamic>{
      '@type': 'inputMessagePoll',
      'question': {'@type': 'formattedText', 'text': q, 'entities': []},
      'options': opts,
      'is_anonymous': anonymous,
      'allows_multiple_answers': allowsMultipleAnswers,
      'is_quiz': quiz,
      'correct_option_index': quiz ? correctOptionIndex : -1,
    };
    final payload = <String, dynamic>{
      'chat_id': chatId,
      'input_message_content': content,
    };
    if (replyId > 0) {
      payload['reply_to'] = {
        '@type': 'inputMessageReplyToMessage',
        'message_id': replyId,
        'quote': null,
        'checklist_task_id': 0,
        'poll_option_id': '',
      };
    }
    final resp = await invokeChecked(
      'sendPoll',
      payload,
      const Duration(seconds: 120),
    );
    if (resp['@type'] == 'message') {
      final m = TgMessage.fromRaw(Map<String, dynamic>.from(resp));
      if (m.id > 0) {
        if (m.chatId == 0) m.chatId = chatId;
        if (m.date <= 0) m.date = now;
        _upsertMessage(m);
        final c = chats[chatId];
        if (c != null) {
          c.lastText = m.text;
          c.lastDate = m.date;
          c.lastMessageId = m.id;
        }
        notifyListeners();
      }
    }
  }

  /// 给投票消息投票；[optionValues] 是 TgPollOption.optionValue 列表。
  Future<void> votePoll(
    int chatId,
    int messageId,
    List<String> optionValues,
  ) async {
    if (optionValues.isEmpty) return;
    if (demo) {
      final list = messages[chatId];
      final i = list?.indexWhere((m) => m.id == messageId) ?? -1;
      if (list == null || i < 0) return;
      final msg = list[i];
      final poll = msg.poll;
      if (poll == null || poll.isClosed) return;
      final selected = <String>{};
      if (poll.allowsMultipleAnswers) {
        selected.addAll(poll.chosenOptionValues);
        for (final v in optionValues) {
          if (!selected.remove(v)) selected.add(v);
        }
      } else {
        selected.addAll(optionValues);
      }
      final newOptions = <TgPollOption>[];
      var total = 0;
      for (final opt in poll.options) {
        final was = opt.isChosen;
        final now = selected.contains(opt.optionValue);
        var count = opt.voterCount;
        if (was && !now && count > 0) count--;
        if (!was && now) count++;
        total += count;
        newOptions.add(
          TgPollOption(
            text: opt.text,
            optionValue: opt.optionValue,
            voterCount: count,
            votePercentage: 0,
            isChosen: now,
            isCorrect: opt.isCorrect,
          ),
        );
      }
      final withPct = newOptions
          .map(
            (o) => TgPollOption(
              text: o.text,
              optionValue: o.optionValue,
              voterCount: o.voterCount,
              votePercentage: total > 0
                  ? (o.voterCount * 100 / total).round()
                  : 0,
              isChosen: o.isChosen,
              isCorrect: o.isCorrect,
            ),
          )
          .toList(growable: false);
      msg.poll = TgPoll(
        question: poll.question,
        options: withPct,
        totalVoterCount: total,
        isClosed: poll.isClosed,
        isAnonymous: poll.isAnonymous,
        isQuiz: poll.isQuiz,
        allowsMultipleAnswers: poll.allowsMultipleAnswers,
        correctOptionId: poll.correctOptionId,
        explanation: poll.explanation,
        openPeriod: poll.openPeriod,
        closeDate: poll.closeDate,
      );
      notifyListeners();
      return;
    }
    await invokeChecked('sendVote', {
      'chat_id': chatId,
      'message_id': messageId,
      'options': optionValues,
    }, const Duration(seconds: 30));
  }

  /// 主动向 Telegram 拉取一次投票结果；Rust 会把 updateMessagePoll 转成 updateMessageContent。
  Future<void> refreshPollResults(int chatId, int messageId) async {
    if (demo) return;
    await invokeChecked('getPollResults', {
      'chat_id': chatId,
      'message_id': messageId,
    }, const Duration(seconds: 30));
  }

  /// 搜索 Telegram 贴纸；空关键词返回服务端推荐结果。
  Future<List<TgStickerResult>> searchStickers(
    String query, {
    int limit = 30,
  }) async {
    if (demo) return const <TgStickerResult>[];
    final resp = await invokeChecked('searchStickers', {
      'query': query.trim(),
      'limit': limit,
    }, const Duration(seconds: 30));
    final raw = resp['stickers'];
    if (raw is! List) return const <TgStickerResult>[];
    final out = <TgStickerResult>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final s = TgStickerResult.fromJson(Map<String, dynamic>.from(item));
      if (s.id > 0 && s.thumbFileId > 0) out.add(s);
    }
    return out;
  }

  Future<String?> _loadStickerThumb(TgStickerResult sticker) async {
    final cached = _stickerThumbCache[sticker.thumbFileId];
    if (cached != null && cached.isNotEmpty && File(cached).existsSync()) {
      return cached;
    }
    if (demo || sticker.thumbFileId <= 0) return null;
    final res = await invokeChecked('downloadFile', {
      'file_id': sticker.thumbFileId,
      'priority': downloadPriority,
      'offset': 0,
      'limit': 0,
      'synchronous': true,
    }, const Duration(seconds: 60));
    final local = res['local'];
    final path = (local is Map) ? ((local['path'] as String?) ?? '') : '';
    final done = local is Map && local['is_downloading_completed'] == true;
    if (done && path.isNotEmpty && File(path).existsSync()) {
      _stickerThumbCache[sticker.thumbFileId] = path;
      return path;
    }
    return null;
  }

  /// 下载贴纸搜索结果的缩略图，同一文件只发起一次请求。
  Future<String?> downloadStickerThumb(TgStickerResult sticker) {
    final cached = _stickerThumbCache[sticker.thumbFileId];
    if (cached != null && cached.isNotEmpty && File(cached).existsSync()) {
      return Future<String?>.value(cached);
    }
    final existing = _stickerThumbFutures[sticker.thumbFileId];
    if (existing != null) return existing;
    final future = _loadStickerThumb(sticker);
    _stickerThumbFutures[sticker.thumbFileId] = future;
    future.then(
      (path) {
        if (path == null) _stickerThumbFutures.remove(sticker.thumbFileId);
      },
      onError: (_) {
        _stickerThumbFutures.remove(sticker.thumbFileId);
      },
    );
    return future;
  }

  /// 发送贴纸；响应里的消息会写入本地消息列表并更新会话预览。
  Future<void> sendSticker(
    int chatId,
    TgStickerResult sticker, {
    int? replyToMessageId,
  }) async {
    final replyId = replyToMessageId ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (demo) {
      final m = TgMessage(
        id: _nextDemoMessageId(chatId),
        chatId: chatId,
        isOutgoing: true,
        date: now,
        text: '[贴纸]',
        isSticker: true,
        stickerFileId: sticker.id,
        stickerEmoji: sticker.emoji,
        stickerPath: demoStickerPath,
        replyToMessageId: replyId > 0 ? replyId : 0,
      );
      _upsertMessage(m);
      final c = chats[chatId];
      if (c != null) {
        c.lastText = m.text;
        c.lastDate = now;
        c.lastMessageId = m.id;
      }
      notifyListeners();
      return;
    }
    final payload = <String, dynamic>{
      'chat_id': chatId,
      'sticker_id': sticker.id,
      'access_hash': sticker.accessHash,
      'file_reference': sticker.fileReference,
    };
    if (replyId > 0) {
      payload['reply_to'] = {
        '@type': 'inputMessageReplyToMessage',
        'message_id': replyId,
        'quote': null,
        'checklist_task_id': 0,
        'poll_option_id': '',
      };
    }
    final resp = await invokeChecked(
      'sendSticker',
      payload,
      const Duration(seconds: 60),
    );
    if (resp['@type'] == 'message') {
      final m = TgMessage.fromRaw(Map<String, dynamic>.from(resp));
      if (m.date <= 0) m.date = now;
      _upsertMessage(m);
      final c = chats[chatId];
      if (c != null) {
        c.lastText = m.text;
        c.lastDate = m.date;
        c.lastMessageId = m.id;
      }
      notifyListeners();
    }
  }

  /// 定时发送文字消息；到点前不会进入本地聊天记录，可在「定时消息」里查看或取消。
  Future<void> scheduleMessage(
    int chatId,
    String text,
    int scheduleDate, {
    int? replyToMessageId,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final replyId = replyToMessageId ?? 0;
    if (demo) {
      final list = _demoScheduledMessages.putIfAbsent(
        chatId,
        () => <TgMessage>[],
      );
      var nextId = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      for (final x in list) {
        if (x.id >= nextId) nextId = x.id + 1;
      }
      list.add(
        TgMessage(
          id: nextId,
          chatId: chatId,
          isOutgoing: true,
          date: scheduleDate,
          text: trimmed,
          replyToMessageId: replyId > 0 ? replyId : 0,
        ),
      );
      notifyListeners();
      return;
    }
    final payload = <String, dynamic>{
      'chat_id': chatId,
      'input_message_content': {
        '@type': 'inputMessageText',
        'text': {
          '@type': 'formattedText',
          'text': trimmed,
          'entities': const <Map<String, dynamic>>[],
        },
      },
      'schedule_date': scheduleDate,
    };
    if (replyId > 0) {
      payload['reply_to'] = {
        '@type': 'inputMessageReplyToMessage',
        'message_id': replyId,
        'quote': null,
        'checklist_task_id': 0,
        'poll_option_id': '',
      };
    }
    await invokeChecked(
      'scheduleMessage',
      payload,
      const Duration(seconds: 50),
    );
  }

  /// 读取当前会话尚未发送的定时消息，按计划时间升序返回。
  Future<List<TgMessage>> scheduledMessages(int chatId) async {
    if (demo) {
      final list = List<TgMessage>.from(
        _demoScheduledMessages[chatId] ?? const <TgMessage>[],
      );
      list.sort((a, b) => a.date.compareTo(b.date));
      return list;
    }
    final resp = await invokeChecked('getScheduledMessages', {
      'chat_id': chatId,
    }, const Duration(seconds: 30));
    final raw = resp['messages'];
    if (raw is! List) return const <TgMessage>[];
    final out = <TgMessage>[];
    for (final item in raw) {
      if (item is! Map) continue;
      out.add(TgMessage.fromRaw(Map<String, dynamic>.from(item)));
    }
    out.sort((a, b) => a.date.compareTo(b.date));
    return out;
  }

  Future<void> deleteScheduledMessage(int chatId, int messageId) async {
    if (messageId <= 0) return;
    if (demo) {
      final list = _demoScheduledMessages[chatId];
      if (list != null) {
        list.removeWhere((m) => m.id == messageId);
        notifyListeners();
      }
      return;
    }
    await invokeChecked('deleteScheduledMessage', {
      'chat_id': chatId,
      'message_id': messageId,
    }, const Duration(seconds: 30));
  }

  /// 根据会话构造联系人名片数据（演示模式与本地回退使用）。
  TgContact _contactCardFromChat(int chatId, TgChat chat) {
    final title = chat.title.trim();
    final space = title.indexOf(' ');
    final first = title.isEmpty
        ? '联系人'
        : (space > 0 ? title.substring(0, space).trim() : title);
    final last = space > 0 ? title.substring(space + 1).trim() : '';
    return TgContact(
      userId: contactUserIds[chatId] ?? 0,
      phoneNumber: (contactPhones[chatId] ?? '').trim(),
      firstName: first,
      lastName: last,
    );
  }

  /// 把本地联系人的名片发送到指定会话（inputMessageContact）。
  Future<void> sendContactByChatId(
    int chatId,
    int contactChatId, {
    int? replyToMessageId,
  }) async {
    final contactChat = chats[contactChatId];
    if (contactChat == null) {
      lastError = '联系人不存在';
      throw Exception(lastError);
    }
    final replyId = replyToMessageId ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    TgContact contact;
    if (demo) {
      contact = _contactCardFromChat(contactChatId, contactChat);
      final label = contact.displayLabel.isEmpty ? '联系人' : contact.displayLabel;
      final m = TgMessage(
        id: _nextDemoMessageId(chatId),
        chatId: chatId,
        isOutgoing: true,
        date: now,
        text: '[联系人] $label',
        contact: contact,
        replyToMessageId: replyId > 0 ? replyId : 0,
      );
      messages.putIfAbsent(chatId, () => []).add(m);
      final c = chats[chatId];
      if (c != null) {
        c.lastText = m.text;
        c.lastDate = now;
        c.lastMessageId = m.id;
      }
      notifyListeners();
      return;
    }
    var uid = contactUserIds[contactChatId] ?? 0;
    if (uid <= 0 && contactChat.isPrivate && contactChatId > 0) {
      uid = contactChatId;
    }
    var phone = (contactPhones[contactChatId] ?? '').trim();
    var username = (contactUsernames[contactChatId] ?? '').trim();
    var first = '';
    var last = '';
    if (uid > 0) {
      try {
        final userRaw = await invokeChecked('getUser', {
          'user_id': uid,
        }, const Duration(seconds: 20));
        if (userRaw['@type'] == 'user') {
          if (phone.isEmpty) {
            phone = ((userRaw['phone_number'] as String?) ?? '').trim();
          }
          final fetchedUsername = activeUsernameFromUser(userRaw);
          if (fetchedUsername.isNotEmpty) {
            username = fetchedUsername;
            contactUsernames[contactChatId] = fetchedUsername;
          }
          first = ((userRaw['first_name'] as String?) ?? '').trim();
          last = ((userRaw['last_name'] as String?) ?? '').trim();
        }
      } catch (_) {
        // 获取用户详情失败时继续使用本地已缓存的资料。
      }
    }
    if (first.isEmpty && last.isEmpty) {
      final title = contactChat.title.trim();
      final space = title.indexOf(' ');
      first = space > 0 ? title.substring(0, space).trim() : title;
      last = space > 0 ? title.substring(space + 1).trim() : '';
    }
    if (first.isEmpty) first = '联系人';
    if (phone.isEmpty) {
      final fallbackText = contactShareText(
        displayName: '$first $last'.trim(),
        username: username,
        userId: uid,
      );
      if (fallbackText.isEmpty) {
        lastError = '该联系人未公开手机号或用户名，无法发送名片';
        throw Exception(lastError);
      }
      final link = contactProfileUrl(username: username, userId: uid);
      final linkOffset = link.isEmpty ? -1 : fallbackText.lastIndexOf(link);
      final entities = <Map<String, dynamic>>[
        if (linkOffset >= 0)
          {
            '@type': 'textEntity',
            'offset': linkOffset,
            'length': link.length,
            'type': {'@type': 'textEntityTypeTextUrl', 'url': link},
          },
      ];
      await sendText(
        chatId,
        fallbackText,
        replyToMessageId: replyId > 0 ? replyId : null,
        entities: entities,
      );
      return;
    }
    contact = TgContact(
      userId: uid,
      phoneNumber: phone,
      firstName: first,
      lastName: last,
    );
    final payload = <String, dynamic>{
      'chat_id': chatId,
      'input_message_content': {
        '@type': 'inputMessageContact',
        'contact': {
          '@type': 'contact',
          'phone_number': phone,
          'first_name': first,
          'last_name': last,
          'vcard': '',
          'user_id': uid,
        },
      },
    };
    if (replyId > 0) {
      payload['reply_to'] = {
        '@type': 'inputMessageReplyToMessage',
        'message_id': replyId,
        'quote': null,
        'checklist_task_id': 0,
        'poll_option_id': '',
      };
    }
    final resp = await invokeChecked(
      'sendMessage',
      payload,
      const Duration(seconds: 50),
    );
    if (resp['@type'] == 'message') {
      final m = TgMessage.fromRaw(Map<String, dynamic>.from(resp));
      if (m.date <= 0) m.date = now;
      if (!m.isContact) {
        m.contact = contact;
        m.text = '[联系人] ${contact.displayLabel}';
      }
      _upsertMessage(m);
      final c = chats[chatId];
      if (c != null) {
        c.lastText = m.text;
        c.lastDate = m.date;
        c.lastMessageId = m.id;
      }
      notifyListeners();
    }
  }

  /// 点击联系人名片时打开对应的私聊；没有 Telegram 用户 id 时按手机号导入查找。
  Future<int?> openContactChat(TgContact contact) async {
    lastError = null;
    final name = contact.displayLabel.trim();
    if (demo) {
      for (final c in chats.values) {
        if (!c.isPrivate) continue;
        if (contact.userId > 0 && c.id == contact.userId) return c.id;
        if (name.isNotEmpty && c.title.trim() == name) return c.id;
      }
      final id = -810000 - chats.length;
      final title = name.isNotEmpty
          ? name
          : (contact.phoneNumber.trim().isEmpty
                ? '联系人'
                : contact.phoneNumber.trim());
      chats[id] = TgChat(
        id: id,
        title: title,
        type: 'private',
        order: -chats.length,
        lastDate: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      );
      notifyListeners();
      return id;
    }
    try {
      var uid = contact.userId;
      if (uid <= 0) {
        final phone = normalizeContactPhone(contact.phoneNumber);
        if (!isValidContactPhone(phone)) {
          lastError = '该联系人没有可用手机号';
          return null;
        }
        final imported = await invokeChecked('importContacts', {
          'contacts': [
            {
              '@type': 'importedContact',
              'phone_number': phone,
              'first_name': contact.firstName.trim(),
              'last_name': contact.lastName.trim(),
              'note': {
                '@type': 'formattedText',
                'text': '',
                'entities': <Object>[],
              },
            },
          ],
        }, const Duration(seconds: 30));
        final userIds = imported['user_ids'] is List
            ? imported['user_ids'] as List
            : const [];
        for (final value in userIds) {
          final id = value is num ? value.toInt() : 0;
          if (id > 0) {
            uid = id;
            break;
          }
        }
        if (uid <= 0) {
          lastError = '该手机号未注册 Telegram';
          return null;
        }
      }
      final chatRaw = await invokeChecked('createPrivateChat', {
        'user_id': uid,
        'force': false,
      }, const Duration(seconds: 50));
      if (chatRaw['@type'] == 'chat' && chatRaw['id'] is num) {
        final chat = TgChat.fromRaw(Map<String, dynamic>.from(chatRaw));
        chats[chat.id] = chat;
        contactUserIds[chat.id] = uid;
        if (contact.phoneNumber.trim().isNotEmpty) {
          contactPhones[chat.id] =
              contactPhones[chat.id] ?? contact.phoneNumber.trim();
        }
        notifyListeners();
        return chat.id;
      }
      lastError = '打开联系人会话失败';
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
    }
    return null;
  }

  /// 编辑自己发送的文本消息。
  Future<void> editText(int chatId, int messageId, String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    if (demo) {
      final list = messages[chatId];
      final i = list?.indexWhere((m) => m.id == messageId) ?? -1;
      if (list != null && i >= 0) {
        final m = list[i];
        m.text = trimmed;
        m.caption = trimmed;
        m.translation = null;
        m.translationLinks = const [];
        m.translationError = null;
        m.editDate = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        notifyListeners();
      }
      return;
    }
    final resp = await invokeChecked('editMessageText', {
      'chat_id': chatId,
      'message_id': messageId,
      'reply_markup': null,
      'input_message_content': {
        '@type': 'inputMessageText',
        'text': {'@type': 'formattedText', 'text': trimmed, 'entities': []},
      },
    }, const Duration(seconds: 50));
    if (resp['@type'] == 'message') {
      _upsertMessage(TgMessage.fromRaw(Map<String, dynamic>.from(resp)));
      notifyListeners();
    } else {
      final list = messages[chatId];
      final i = list?.indexWhere((m) => m.id == messageId) ?? -1;
      if (list != null && i >= 0) {
        list[i].text = trimmed;
        list[i].caption = trimmed;
        list[i].editDate = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        notifyListeners();
      }
    }
  }

  /// 删除消息；自己的消息优先尝试对所有人撤回，失败时退回仅本地删除。
  Future<void> deleteMessage(int chatId, int messageId, {bool? revoke}) =>
      deleteMessages(chatId, [messageId], revoke: revoke);

  /// 批量删除消息。[revoke] 为 null 时全部为自己发送则对所有人撤回，失败退回仅本地删除；
  /// 显式传 false 表示仅从当前设备删除，显式传 true 表示对所有人删除且失败不静默降级。
  Future<void> deleteMessages(
    int chatId,
    List<int> messageIds, {
    bool? revoke,
  }) async {
    final ids = messageIds.toSet().toList();
    if (ids.isEmpty) return;
    if (demo) {
      final list = messages[chatId];
      if (list != null) {
        list.removeWhere((m) => ids.contains(m.id));
        notifyListeners();
      }
      return;
    }
    final list = messages[chatId];
    final mine = ids.every(
      (id) => list?.any((m) => m.id == id && m.isOutgoing) ?? false,
    );
    final effectiveRevoke = revoke ?? mine;
    try {
      await invokeChecked('deleteMessages', {
        'chat_id': chatId,
        'message_ids': ids,
        'revoke': effectiveRevoke,
      }, const Duration(seconds: 50));
    } catch (_) {
      if (revoke != null || !mine) rethrow;
      await invokeChecked('deleteMessages', {
        'chat_id': chatId,
        'message_ids': ids,
        'revoke': false,
      }, const Duration(seconds: 50));
    }
    messages[chatId]?.removeWhere((m) => ids.contains(m.id));
    _markMessageCacheDirty(chatId);
    notifyListeners();
  }

  /// 转发单条消息到另一个会话。
  Future<void> forwardMessage({
    required int fromChatId,
    required int messageId,
    required int toChatId,
  }) => forwardMessages(
    fromChatId: fromChatId,
    messageIds: [messageId],
    toChatId: toChatId,
  );

  /// 批量转发消息到另一个会话，保持传入顺序。
  Future<void> forwardMessages({
    required int fromChatId,
    required List<int> messageIds,
    required int toChatId,
  }) async {
    final ids = messageIds.toSet().toList();
    if (ids.isEmpty) return;
    if (demo) {
      final list = messages[fromChatId] ?? const <TgMessage>[];
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final target = chats[toChatId];
      var sent = 0;
      for (final messageId in ids) {
        final i = list.indexWhere((m) => m.id == messageId);
        if (i < 0) continue;
        final src = list[i];
        final copy = TgMessage(
          id: _nextDemoMessageId(toChatId),
          chatId: toChatId,
          isOutgoing: true,
          date: now,
          text: src.text,
          contact: src.contact,
          caption: src.caption,
          textLinks: src.textLinks,
          captionLinks: src.captionLinks,
          webPageUrl: src.webPageUrl,
          webPageDisplayUrl: src.webPageDisplayUrl,
          webPageTitle: src.webPageTitle,
          webPageDescription: src.webPageDescription,
          webPageSiteName: src.webPageSiteName,
          isPhoto: src.isPhoto,
          photoFileId: src.photoFileId,
          photoPath: src.photoPath,
          isDocument: src.isDocument,
          docFileId: src.docFileId,
          docName: src.docName,
          docSize: src.docSize,
          docPath: src.docPath,
          isVoice: src.isVoice,
          voiceFileId: src.voiceFileId,
          voiceDuration: src.voiceDuration,
          voiceSize: src.voiceSize,
          voicePath: src.voicePath,
          isAudio: src.isAudio,
          audioFileId: src.audioFileId,
          audioTitle: src.audioTitle,
          audioPerformer: src.audioPerformer,
          audioFileName: src.audioFileName,
          audioDuration: src.audioDuration,
          audioSize: src.audioSize,
          audioPath: src.audioPath,
          isVideo: src.isVideo,
          videoFileId: src.videoFileId,
          videoName: src.videoName,
          videoSize: src.videoSize,
          videoDuration: src.videoDuration,
          videoPath: src.videoPath,
          videoThumbFileId: src.videoThumbFileId,
          videoThumbPath: src.videoThumbPath,
          isSticker: src.isSticker,
          stickerFileId: src.stickerFileId,
          stickerEmoji: src.stickerEmoji,
          stickerPath: src.stickerPath,
          mediaAlbumId: src.mediaAlbumId,
        );
        messages.putIfAbsent(toChatId, () => []).add(copy);
        sent++;
        if (target != null) {
          target.lastText = copy.text;
          target.lastDate = now;
          target.lastMessageId = copy.id;
        }
      }
      if (sent > 0) notifyListeners();
      return;
    }
    final resp = await invokeChecked('forwardMessages', {
      'chat_id': toChatId,
      'from_chat_id': fromChatId,
      'message_ids': ids,
      'options': null,
      'send_copy': false,
      'remove_caption': false,
    }, const Duration(seconds: 50));
    final batch = resp['messages'];
    if (batch is List) {
      for (final raw in batch) {
        if (raw is Map) {
          final m = TgMessage.fromRaw(Map<String, dynamic>.from(raw));
          _upsertMessage(m);
        }
      }
      final target = chats[toChatId];
      if (target != null && batch.isNotEmpty) {
        final raw = batch.last;
        if (raw is Map) {
          final m = TgMessage.fromRaw(Map<String, dynamic>.from(raw));
          target.lastText = m.text;
          target.lastDate = m.date;
          target.lastMessageId = m.id;
        }
      }
      notifyListeners();
    }
  }

  /// 置顶或取消置顶会话内的一条消息。
  Future<void> pinMessage(int chatId, int messageId, {bool pin = true}) async {
    if (demo) {
      final list = messages[chatId];
      final i = list?.indexWhere((m) => m.id == messageId) ?? -1;
      if (list != null && i >= 0) {
        list[i].isPinned = pin;
        notifyListeners();
      }
      return;
    }
    if (pin) {
      await invokeChecked('pinChatMessage', {
        'chat_id': chatId,
        'message_id': messageId,
        'disable_notification': true,
        'only_for_self': true,
      }, const Duration(seconds: 20));
    } else {
      await invokeChecked('unpinChatMessage', {
        'chat_id': chatId,
        'message_id': messageId,
      }, const Duration(seconds: 20));
    }
    final list = messages[chatId];
    final i = list?.indexWhere((m) => m.id == messageId) ?? -1;
    if (list != null && i >= 0) {
      list[i].isPinned = pin;
      notifyListeners();
    }
  }

  /// 给消息添加表情回应；如果当前账号已经选过该表情则取消回应。
  /// 先在本地立即更新，再等 Rust 下发 updateMessageReactions 校正。
  Future<void> toggleReaction(int chatId, int messageId, String emoji) async {
    final list = messages[chatId];
    final i = list?.indexWhere((m) => m.id == messageId) ?? -1;
    if (list == null || i < 0) return;
    final msg = list[i];
    final removing = msg.hasChosenReaction(emoji);
    if (demo) {
      final updated = <TgReaction>[];
      for (final r in msg.reactions) {
        if (r.emoji == emoji) {
          if (removing) {
            if (r.count > 1) {
              updated.add(TgReaction(emoji: r.emoji, count: r.count - 1));
            }
          } else {
            updated.add(
              TgReaction(emoji: r.emoji, count: r.count + 1, chosen: true),
            );
          }
        } else if (r.chosen) {
          // 自研客户端与 Telegram 一样单账号同一消息只选一个表情。
          updated.add(TgReaction(emoji: r.emoji, count: r.count - 1));
        } else {
          updated.add(r);
        }
      }
      if (!removing && !updated.any((r) => r.emoji == emoji)) {
        updated.add(TgReaction(emoji: emoji, count: 1, chosen: true));
      }
      msg.reactions = updated.where((r) => r.count > 0).toList()
        ..sort((a, b) => b.count.compareTo(a.count));
      notifyListeners();
      return;
    }
    await invokeChecked('sendReaction', {
      'chat_id': chatId,
      'message_id': messageId,
      'emoji': removing ? '' : emoji,
    }, const Duration(seconds: 20));
  }

  /// 读取 Telegram 默认的新会话消息自动删除时间（秒），0 表示关闭。
  Future<int> fetchDefaultAutoDeleteSeconds() async {
    if (demo) return 0;
    final raw = await invokeChecked(
      'getDefaultMessageAutoDeleteTime',
      null,
      const Duration(seconds: 15),
    );
    return (raw['time'] is num) ? (raw['time'] as num).toInt() : 0;
  }

  /// 设置新会话默认的消息自动删除时间（秒），必须是 0 或 86400 的整数倍且不超过 365 天。
  Future<void> setDefaultAutoDeleteSeconds(int seconds) async {
    if (demo) return;
    final safe = seconds <= 0 ? 0 : (seconds / 86400).floor() * 86400;
    await invokeChecked('setDefaultMessageAutoDeleteTime', {
      'message_auto_delete_time': {
        '@type': 'messageAutoDeleteTime',
        'time': safe.clamp(0, 365 * 86400),
      },
    }, const Duration(seconds: 15));
  }

  /// 所有已加载会话里的消息（按 chatId:id 去重），供下载管理与存储统计使用。
  List<TgMessage> get allCachedMessages {
    final seen = <String>{};
    final out = <TgMessage>[];
    for (final list in messages.values) {
      for (final m in list) {
        if (seen.add('${m.chatId}:${m.id}')) out.add(m);
      }
    }
    return out;
  }

  String localPathOf(TgMessage m, String kind) {
    switch (kind) {
      case 'video':
        return m.videoPath;
      case 'doc':
        return m.docPath;
      case 'voice':
        return m.voicePath;
      case 'audio':
        return m.audioPath;
      default:
        return '';
    }
  }

  bool isDownloadingKind(TgMessage m, String kind) {
    switch (kind) {
      case 'video':
        return m.videoLoading;
      case 'doc':
        return m.docLoading;
      case 'voice':
        return m.voiceLoading;
      case 'audio':
        return m.audioLoading;
      default:
        return false;
    }
  }

  /// 读取已下载媒体的真实分类占用。
  ///
  /// 真实账号走 TDLib `getStorageStatistics`，不依赖消息是否已加载到内存；
  /// 演示模式或接口失败时再回退到当前已加载消息的本地文件大小。
  Future<MediaStorageStats> loadMediaStorageStats() async {
    if (!demo && handle > 0) {
      try {
        final raw = await invokeChecked('getStorageStatistics', {
          'chat_limit': 100,
        }, const Duration(seconds: 30));
        return mediaStorageStatsFromTd(raw);
      } catch (_) {}
    }
    return _mediaStorageStatsFromLoadedMessages();
  }

  MediaStorageStats _mediaStorageStatsFromLoadedMessages() {
    var video = 0;
    var doc = 0;
    var voice = 0;
    var audio = 0;
    var image = 0;
    final seen = <String>{};
    int len(String path) {
      if (path.isEmpty || !seen.add(path)) return 0;
      try {
        final f = File(path);
        return f.existsSync() ? f.lengthSync() : 0;
      } catch (_) {
        return 0;
      }
    }

    for (final m in allCachedMessages) {
      video += len(m.videoPath);
      doc += len(m.docPath);
      voice += len(m.voicePath);
      audio += len(m.audioPath);
      image += len(m.photoPath);
      image += len(m.videoThumbPath);
      image += len(m.stickerPath);
    }
    return MediaStorageStats(
      videoBytes: video,
      docBytes: doc,
      voiceBytes: voice,
      audioBytes: audio,
      imageBytes: image,
    );
  }

  void _clearLocalMediaState(TgMessage m, String kind) {
    switch (kind) {
      case 'video':
        m.videoPath = '';
        m.videoLocalPath = '';
        m.videoDownloadedBytes = 0;
        m.videoLoading = false;
        m.videoError = null;
        break;
      case 'doc':
        m.docPath = '';
        m.docLoading = false;
        m.docError = null;
        break;
      case 'voice':
        m.voicePath = '';
        m.voiceLoading = false;
        m.voiceError = null;
        break;
      case 'audio':
        m.audioPath = '';
        m.audioLoading = false;
        m.audioError = null;
        break;
    }
  }

  /// 删除某条消息已下载到本地的媒体文件并清空运行期路径，返回释放的字节数。
  Future<int> deleteLocalMedia(TgMessage m, String kind) async {
    final path = localPathOf(m, kind);
    var freed = 0;
    if (path.isNotEmpty) {
      final f = File(path);
      try {
        if (await f.exists()) {
          freed = await f.length();
          await f.delete();
        }
      } catch (_) {}
    }
    _clearLocalMediaState(m, kind);
    notifyListeners();
    return freed;
  }

  /// 清空所有已下载的视频、文件、语音、音频缓存，返回释放的字节数。
  ///
  /// 真实账号调用 TDLib `optimizeStorage` 清理全部未加载会话的磁盘缓存；
  /// 只有接口失败或演示模式才回退为逐条删除已加载消息的本地文件。
  Future<int> clearAllLocalMedia({
    bool videos = true,
    bool documents = true,
    bool voices = true,
    bool audios = true,
  }) async {
    if (!demo && handle > 0) {
      final fileTypes = <Map<String, String>>[
        if (videos) ...const [
          {'@type': 'fileTypeVideo'},
          {'@type': 'fileTypeVideoNote'},
          {'@type': 'fileTypeAnimation'},
        ],
        if (documents) const {'@type': 'fileTypeDocument'},
        if (voices) const {'@type': 'fileTypeVoiceNote'},
        if (audios) const {'@type': 'fileTypeAudio'},
      ];
      if (fileTypes.isNotEmpty) {
        try {
          final res = await invokeChecked('optimizeStorage', {
            'size': 0,
            'ttl': 0,
            'count': 0,
            'immunity_delay': 0,
            'file_types': fileTypes,
            'chat_ids': <int>[],
            'exclude_chat_ids': <int>[],
            'return_deleted_file_statistics': true,
            'chat_limit': 100,
          }, const Duration(seconds: 90));
          final freed = res['size'] is num ? (res['size'] as num).toInt() : 0;
          for (final m in allCachedMessages) {
            if (videos && (m.isVideo || m.videoPath.isNotEmpty)) {
              _clearLocalMediaState(m, 'video');
            }
            if (documents && (m.isDocument || m.docPath.isNotEmpty)) {
              _clearLocalMediaState(m, 'doc');
            }
            if (voices && (m.isVoice || m.voicePath.isNotEmpty)) {
              _clearLocalMediaState(m, 'voice');
            }
            if (audios && (m.isAudio || m.audioPath.isNotEmpty)) {
              _clearLocalMediaState(m, 'audio');
            }
          }
          notifyListeners();
          return freed;
        } catch (_) {}
      }
    }
    var freed = 0;
    for (final m in allCachedMessages) {
      if (videos && (m.isVideo || m.videoPath.isNotEmpty)) {
        freed += await deleteLocalMedia(m, 'video');
      }
      if (documents && (m.isDocument || m.docPath.isNotEmpty)) {
        freed += await deleteLocalMedia(m, 'doc');
      }
      if (voices && (m.isVoice || m.voicePath.isNotEmpty)) {
        freed += await deleteLocalMedia(m, 'voice');
      }
      if (audios && (m.isAudio || m.audioPath.isNotEmpty)) {
        freed += await deleteLocalMedia(m, 'audio');
      }
    }
    notifyListeners();
    return freed;
  }

  void notifyDownloadState() => notifyListeners();

  void _registerVideoMessage(TgMessage m) {
    if (!m.isVideo || m.videoFileId <= 0) return;
    _videoMessages.putIfAbsent(m.videoFileId, () => <TgMessage>{}).add(m);
    if (m.videoLocalPath.isEmpty && m.videoPath.isNotEmpty)
      m.videoLocalPath = m.videoPath;
    if (m.videoTotalBytes <= 0 && m.videoSize > 0)
      m.videoTotalBytes = m.videoSize;
    if (m.videoPath.isNotEmpty &&
        m.videoTotalBytes > 0 &&
        m.videoDownloadedBytes < m.videoTotalBytes) {
      m.videoDownloadedBytes = m.videoTotalBytes;
    }
  }

  void _unregisterVideoMessage(TgMessage m) {
    if (m.videoFileId <= 0) return;
    final set = _videoMessages[m.videoFileId];
    if (set == null) return;
    set.remove(m);
    if (set.isEmpty) _videoMessages.remove(m.videoFileId);
  }

  bool _upsertMessage(TgMessage m) {
    final list = messages.putIfAbsent(m.chatId, () => []);
    final idx = list.indexWhere((x) => x.id == m.id);
    if (idx >= 0) {
      final old = list[idx];
      final oldMarkup = old.rawSource?['reply_markup']?.toString() ?? '';
      final newMarkup = m.rawSource?['reply_markup']?.toString() ?? '';
      final changed =
          old.text != m.text ||
          old.editDate != m.editDate ||
          oldMarkup != newMarkup;
      _unregisterVideoMessage(old);
      if (old.translation != null) m.translation = old.translation;
      if (m.speechRecognitionText.isEmpty &&
          old.speechRecognitionText.isNotEmpty) {
        m.speechRecognitionText = old.speechRecognitionText;
      }
      if (m.photoPath.isEmpty && old.photoPath.isNotEmpty)
        m.photoPath = old.photoPath;
      if (m.docPath.isEmpty && old.docPath.isNotEmpty) m.docPath = old.docPath;
      if (m.voicePath.isEmpty && old.voicePath.isNotEmpty)
        m.voicePath = old.voicePath;
      if (m.videoPath.isEmpty && old.videoPath.isNotEmpty)
        m.videoPath = old.videoPath;
      if (m.videoLocalPath.isEmpty && old.videoLocalPath.isNotEmpty)
        m.videoLocalPath = old.videoLocalPath;
      if (m.videoDownloadedBytes == 0 && old.videoDownloadedBytes > 0)
        m.videoDownloadedBytes = old.videoDownloadedBytes;
      if (m.videoTotalBytes == 0 && old.videoTotalBytes > 0)
        m.videoTotalBytes = old.videoTotalBytes;
      if (m.videoThumbPath.isEmpty && old.videoThumbPath.isNotEmpty)
        m.videoThumbPath = old.videoThumbPath;
      if (old.videoLoading && m.videoPath.isEmpty)
        m.videoLoading = old.videoLoading;
      if (m.stickerPath.isEmpty && old.stickerPath.isNotEmpty)
        m.stickerPath = old.stickerPath;
      list[idx] = m;
      _registerVideoMessage(m);
      _markMessageCacheDirty(m.chatId);
      return changed;
    } else {
      list.add(m);
      list.sort((a, b) => a.id.compareTo(b.id));
      _registerVideoMessage(m);
      _markMessageCacheDirty(m.chatId);
      return true;
    }
  }

  void _replaceMessage(int chatId, int oldId, TgMessage fresh) {
    final list = messages.putIfAbsent(chatId, () => []);
    final i = list.indexWhere((x) => x.id == oldId);
    if (i >= 0) {
      final old = list[i];
      _unregisterVideoMessage(old);
      fresh.translation = old.translation;
      if (fresh.videoPath.isEmpty && old.videoPath.isNotEmpty)
        fresh.videoPath = old.videoPath;
      if (fresh.videoLocalPath.isEmpty && old.videoLocalPath.isNotEmpty)
        fresh.videoLocalPath = old.videoLocalPath;
      if (fresh.videoDownloadedBytes == 0 && old.videoDownloadedBytes > 0)
        fresh.videoDownloadedBytes = old.videoDownloadedBytes;
      if (fresh.videoTotalBytes == 0 && old.videoTotalBytes > 0)
        fresh.videoTotalBytes = old.videoTotalBytes;
      list[i] = fresh;
      list.sort((a, b) => a.id.compareTo(b.id));
      _registerVideoMessage(fresh);
      _markMessageCacheDirty(chatId);
    } else {
      _upsertMessage(fresh);
    }
  }

  // ─────────────── 登录邮箱 · 通行密钥 ───────────────

  Future<Map<String, dynamic>?> sendLoginEmailCode(String email) async {
    final value = email.trim();
    if (!value.contains('@') || !value.contains('.')) {
      lastError = '请输入有效的邮箱地址';
      return null;
    }
    if (demo) {
      final parts = value.split('@');
      final local = parts.first;
      final domain = parts.length > 1 ? parts.last : 'example.com';
      final pattern = '${local.isEmpty ? 'x' : local[0]}***@$domain';
      return {'email_pattern': pattern, 'length': 6};
    }
    try {
      final res = await invokeChecked('sendLoginEmailCode', {
        'email': value,
      }, const Duration(seconds: 30));
      return Map<String, dynamic>.from(res);
    } catch (e) {
      lastError = _friendlyEmailError(e);
      return null;
    }
  }

  Future<bool> verifyLoginEmailCode(String code) async {
    if (code.trim().isEmpty) {
      lastError = '请输入邮箱验证码';
      return false;
    }
    if (demo) {
      _demoLoginEmailPattern = _demoLoginEmailPattern.isEmpty
          ? 'r***@example.com'
          : _demoLoginEmailPattern;
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('verifyLoginEmailCode', {
        'code': code.trim(),
      }, const Duration(seconds: 30));
      notifyListeners();
      return true;
    } catch (e) {
      lastError = _friendlyEmailError(e);
      return false;
    }
  }

  String _friendlyEmailError(Object e) {
    final raw = e.toString().replaceFirst('Exception: ', '');
    if (raw.contains('EMAIL_INVALID')) return '邮箱地址无效';
    if (raw.contains('EMAIL_CODE_INVALID')) return '邮箱验证码不正确';
    if (raw.contains('EMAIL_CODE_EXPIRED')) return '邮箱验证码已过期，请重新获取';
    if (raw.contains('PASSWORD_REQUIRED') || raw.contains('SESSION_PASSWORD_NEEDED')) {
      return '请先在两步验证中设置密码后再修改登录邮箱';
    }
    return raw;
  }

  Future<List<TgPasskey>> fetchPasskeys() async {
    if (demo) return const [];
    try {
      final res = await invokeChecked('getPasskeys', const {}, const Duration(seconds: 20));
      final list = res['passkeys'];
      final out = <TgPasskey>[];
      if (list is List) {
        for (final raw in list) {
          if (raw is Map) {
            out.add(TgPasskey(
              id: (raw['id'] ?? '').toString(),
              name: (raw['name'] ?? '').toString(),
              date: _int(raw['date']),
              lastUsageDate: _int(raw['last_usage_date']),
            ));
          }
        }
      }
      return out;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return const [];
    }
  }

  Future<bool> addPasskey() async {
    if (demo) return false;
    try {
      await invokeChecked('addPasskey', const {}, const Duration(seconds: 45));
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  Future<bool> deletePasskey(String id) async {
    if (demo) return true;
    try {
      await invokeChecked('deletePasskey', {
        'passkey_id': id,
      }, const Duration(seconds: 20));
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  // ─────────────── 动态 Stories ───────────────

  void _preserveStoryState(TgStoryPeer fresh, Iterable<TgStoryPeer> oldPeers) {
    for (final old in oldPeers) {
      if (old.chatId != fresh.chatId) continue;
      if (fresh.photoPath.isEmpty && old.photoPath.isNotEmpty) {
        fresh.photoPath = old.photoPath;
      }
      for (final story in fresh.stories) {
        for (final prev in old.stories) {
          if (prev.id != story.id) continue;
          if (story.localPath.isEmpty) story.localPath = prev.localPath;
          if (story.thumbLocalPath.isEmpty) story.thumbLocalPath = prev.thumbLocalPath;
          if (story.sentReaction.isEmpty) story.sentReaction = prev.sentReaction;
        }
      }
    }
  }

  void _ensureSelfStoryPeer() {
    if (storyPeers.any((p) => p.isSelf)) return;
    final self = TgStoryPeer(
      chatId: meId > 0 ? meId : 1,
      title: meName.isEmpty ? '我的动态' : meName,
      username: _demoEditableUsername,
      photoFileId: mePhotoFileId,
      photoPath: mePhotoPath,
      isSelf: true,
    );
    storyPeers.insert(0, self);
  }

  Future<void> loadStories({bool force = false}) async {
    if (storiesLoading) return;
    if (storiesLoaded && !force) return;
    if (demo) {
      final selfId = meId > 0 ? meId : 1;
      final existing = storyPeers.where((p) => p.isSelf).toList();
      if (existing.isEmpty) {
        storyPeers
          ..clear()
          ..add(TgStoryPeer(
            chatId: selfId,
            title: meName.isEmpty ? '我的动态' : meName,
            username: _demoEditableUsername,
            photoFileId: mePhotoFileId,
            photoPath: mePhotoPath,
            isSelf: true,
          ));
      }
      storiesLoaded = true;
      storiesError = '';
      notifyListeners();
      return;
    }
    storiesLoading = true;
    storiesError = '';
    notifyListeners();
    try {
      final res = await invokeChecked('getAllStories', const {}, const Duration(seconds: 30));
      final rawPeers = res['peers'];
      final oldPeers = List<TgStoryPeer>.from(storyPeers);
      final fresh = <TgStoryPeer>[];
      if (rawPeers is List) {
        for (final raw in rawPeers) {
          if (raw is Map) {
            final peer = TgStoryPeer.fromJson(Map<String, dynamic>.from(raw));
            if (peer.chatId == 0) continue;
            _preserveStoryState(peer, oldPeers);
            fresh.add(peer);
          }
        }
      }
      storyPeers
        ..clear()
        ..addAll(fresh);
      storiesLoaded = true;
      _ensureSelfStoryPeer();
    } catch (e) {
      storiesError = e.toString().replaceFirst('Exception: ', '');
    } finally {
      storiesLoading = false;
      notifyListeners();
    }
  }

  Future<void> refreshStories() => loadStories(force: true);

  Future<void> loadPeerStories(int chatId) async {
    if (demo || chatId == 0) return;
    try {
      final res = await invokeChecked('getPeerStories', {
        'chat_id': chatId,
      }, const Duration(seconds: 25));
      final fresh = TgStoryPeer.fromJson(Map<String, dynamic>.from(res));
      _preserveStoryState(fresh, storyPeers);
      final idx = storyPeers.indexWhere((p) => p.chatId == chatId);
      if (idx >= 0) {
        storyPeers[idx] = fresh;
      } else if (fresh.hasStories) {
        storyPeers.add(fresh);
      }
      notifyListeners();
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
    }
  }

  Future<String> _downloadStoryFile(int fileId) async {
    if (fileId == 0) return '';
    final cached = _storyFilePaths[fileId];
    if (cached != null && File(cached).existsSync()) return cached;
    final running = _storyDownloadFutures[fileId];
    if (running != null) return running;
    final future = () async {
      if (demo) return '';
      final res = await invokeChecked('downloadFile', {
        'file_id': fileId,
        'priority': downloadPriority,
        'offset': 0,
        'limit': 0,
        'synchronous': true,
      }, const Duration(seconds: 120));
      final local = res['local'];
      final path = (local is Map) ? ((local['path'] as String?) ?? '') : '';
      final done = local is Map && local['is_downloading_completed'] == true;
      if (done && path.isNotEmpty && File(path).existsSync()) {
        _storyFilePaths[fileId] = path;
        return path;
      }
      return '';
    }();
    _storyDownloadFutures[fileId] = future;
    try {
      return await future;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return '';
    } finally {
      _storyDownloadFutures.remove(fileId);
    }
  }

  /// 下载动态主图；视频动态则下载封面缩略图。完成后把本地路径写到 story 并通知界面。
  Future<void> ensureStoryMedia(TgStory story) async {
    if (story.mediaLoading) return;
    if (story.isVideo) {
      if (story.thumbLocalPath.isNotEmpty && File(story.thumbLocalPath).existsSync()) return;
    } else {
      if (story.localPath.isNotEmpty && File(story.localPath).existsSync()) return;
    }
    if (demo) return;
    story.mediaLoading = true;
    story.mediaError = '';
    notifyListeners();
    try {
      if (story.isVideo) {
        final fid = story.thumbnailFileId != 0 ? story.thumbnailFileId : story.fileId;
        final path = await _downloadStoryFile(fid);
        if (path.isNotEmpty) {
          story.thumbLocalPath = path;
        } else {
          story.mediaError = '动态封面加载失败';
        }
      } else {
        final path = await _downloadStoryFile(story.fileId);
        if (path.isNotEmpty) {
          story.localPath = path;
        } else {
          story.mediaError = '动态图片加载失败';
        }
      }
    } finally {
      story.mediaLoading = false;
      notifyListeners();
    }
  }

  /// 下载视频动态的完整视频文件，供系统播放器打开。
  Future<String> downloadStoryVideo(TgStory story) async {
    if (story.localPath.isNotEmpty && File(story.localPath).existsSync()) return story.localPath;
    if (story.mediaLoading) return '';
    story.mediaLoading = true;
    story.mediaError = '';
    notifyListeners();
    try {
      final path = await _downloadStoryFile(story.fileId);
      if (path.isNotEmpty) {
        story.localPath = path;
      } else {
        story.mediaError = '动态视频加载失败';
      }
      return path;
    } finally {
      story.mediaLoading = false;
      notifyListeners();
    }
  }

  Future<void> ensureStoryAvatar(TgStoryPeer peer) async {
    if (peer.photoFileId <= 0) return;
    if (peer.photoPath.isNotEmpty && File(peer.photoPath).existsSync()) return;
    if (peer.photoLoading) return;
    peer.photoLoading = true;
    notifyListeners();
    try {
      final path = await _downloadStoryFile(peer.photoFileId);
      if (path.isNotEmpty) peer.photoPath = path;
    } finally {
      peer.photoLoading = false;
      notifyListeners();
    }
  }

  Future<bool> sendStory({
    required String path,
    required String mediaType,
    String caption = '',
    String privacy = 'public',
    int duration = 0,
    int width = 0,
    int height = 0,
    String mime = '',
  }) async {
    if (path.isEmpty) {
      lastError = '请选择要发布的照片或视频';
      return false;
    }
    if (demo) {
      _ensureSelfStoryPeer();
      final self = storyPeers.firstWhere((p) => p.isSelf);
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      self.stories.insert(
        0,
        TgStory(
          id: ++_demoStorySeq,
          date: now,
          expireDate: now + 86400,
          out: true,
          caption: caption.trim(),
          kind: mediaType == 'video' ? 'video' : 'photo',
          width: width,
          height: height,
          duration: duration,
          privacy: privacy,
          localPath: mediaType == 'video' ? '' : path,
          thumbLocalPath: mediaType == 'video' ? path : '',
        ),
      );
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('sendStory', {
        'path': path,
        'media_type': mediaType,
        'caption': caption.trim(),
        'privacy': privacy,
        'duration': duration,
        'width': width,
        'height': height,
        'mime': mime,
      }, const Duration(seconds: 120));
      await loadStories(force: true);
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  Future<bool> deleteStory(int chatId, int storyId) async {
    if (demo) {
      for (final peer in storyPeers) {
        peer.stories.removeWhere((s) => s.id == storyId);
      }
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('deleteStory', {
        'chat_id': chatId,
        'story_id': storyId,
      }, const Duration(seconds: 25));
      for (final peer in storyPeers) {
        if (peer.chatId == chatId) peer.stories.removeWhere((s) => s.id == storyId);
      }
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  Future<bool> toggleStoryPinned(int chatId, int storyId, bool pinned) async {
    if (demo) {
      for (final peer in storyPeers) {
        if (peer.chatId != chatId) continue;
        for (final s in peer.stories) {
          if (s.id == storyId) s.pinned = pinned;
        }
      }
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('toggleStoryPinned', {
        'chat_id': chatId,
        'story_id': storyId,
        'pinned': pinned,
      }, const Duration(seconds: 25));
      for (final peer in storyPeers) {
        if (peer.chatId != chatId) continue;
        for (final s in peer.stories) {
          if (s.id == storyId) s.pinned = pinned;
        }
      }
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  Future<void> markStoriesRead(int chatId, int maxId) async {
    if (chatId == 0 || maxId <= 0) return;
    for (final peer in storyPeers) {
      if (peer.chatId == chatId && !peer.isSelf) {
        if (maxId > peer.maxReadId) peer.maxReadId = maxId;
      }
    }
    notifyListeners();
    if (demo) return;
    try {
      await invokeChecked('readStories', {
        'chat_id': chatId,
        'max_id': maxId,
      }, const Duration(seconds: 20));
    } catch (_) {
      // 已读上报失败不影响浏览动态。
    }
  }

  Future<bool> reactStory(int chatId, int storyId, String reaction) async {
    if (demo) {
      for (final peer in storyPeers) {
        for (final s in peer.stories) {
          if (s.id == storyId) {
            final was = s.sentReaction;
            s.sentReaction = reaction;
            if (was.isEmpty && reaction.isNotEmpty) s.reactionsCount++;
            if (was.isNotEmpty && reaction.isEmpty && s.reactionsCount > 0) s.reactionsCount--;
          }
        }
      }
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('reactStory', {
        'chat_id': chatId,
        'story_id': storyId,
        'reaction': reaction,
      }, const Duration(seconds: 25));
      for (final peer in storyPeers) {
        if (peer.chatId != chatId) continue;
        for (final s in peer.stories) {
          if (s.id != storyId) continue;
          final was = s.sentReaction;
          s.sentReaction = reaction;
          if (was.isEmpty && reaction.isNotEmpty) s.reactionsCount++;
          if (was.isNotEmpty && reaction.isEmpty && s.reactionsCount > 0) s.reactionsCount--;
        }
      }
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  Future<bool> hideStoryPeer(int chatId, {bool hidden = true}) async {
    if (demo) {
      storyPeers.removeWhere((p) => p.chatId == chatId);
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('hideStoryPeer', {
        'chat_id': chatId,
        'hidden': hidden,
      }, const Duration(seconds: 25));
      if (hidden) storyPeers.removeWhere((p) => p.chatId == chatId);
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  Future<bool> replyStory(int chatId, int storyId, String text) async {
    if (text.trim().isEmpty) return false;
    if (demo) return true;
    try {
      await invokeChecked('replyStory', {
        'chat_id': chatId,
        'story_id': storyId,
        'text': text.trim(),
      }, const Duration(seconds: 40));
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  Future<TgStoryViewsPage?> fetchStoryViews(
    int chatId,
    int storyId, {
    String offset = '',
    int limit = 50,
  }) async {
    if (demo) return const TgStoryViewsPage();
    try {
      final res = await invokeChecked('getStoryViewsList', {
        'chat_id': chatId,
        'story_id': storyId,
        'offset': offset,
        'limit': limit,
      }, const Duration(seconds: 30));
      return TgStoryViewsPage.fromJson(Map<String, dynamic>.from(res));
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return null;
    }
  }

  Future<String?> exportStoryLink(int chatId, int storyId) async {
    if (demo) return 'https://t.me/story/$storyId';
    try {
      final res = await invokeChecked('exportStoryLink', {
        'chat_id': chatId,
        'story_id': storyId,
      }, const Duration(seconds: 20));
      return ((res['link'] as String?) ?? '').trim();
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return null;
    }
  }

  Future<List<TgStory>> _fetchStoryList(String method, int chatId) async {
    if (demo) {
      for (final peer in storyPeers) {
        if (peer.chatId == chatId) {
          return List<TgStory>.from(peer.stories);
        }
      }
      return const [];
    }
    try {
      final res = await invokeChecked(method, {
        'chat_id': chatId,
        'offset_id': 0,
        'limit': 50,
      }, const Duration(seconds: 30));
      final list = res['stories'];
      final out = <TgStory>[];
      if (list is List) {
        for (final raw in list) {
          if (raw is Map) out.add(TgStory.fromJson(Map<String, dynamic>.from(raw)));
        }
      }
      return out;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return const [];
    }
  }

  Future<List<TgStory>> fetchPinnedStories(int chatId) =>
      _fetchStoryList('getPinnedStories', chatId);

  Future<List<TgStory>> fetchArchivedStories(int chatId) =>
      _fetchStoryList('getStoriesArchive', chatId);

  // ─────────────── 论坛话题 Forum Topics ───────────────

  Future<TgForumTopicsPage> fetchForumTopics({
    required int chatId,
    String query = '',
    int offsetDate = 0,
    int offsetId = 0,
    int offsetTopic = 0,
    int limit = 40,
  }) async {
    if (demo) return const TgForumTopicsPage();
    final res = await invokeChecked('getForumTopics', {
      'chat_id': chatId,
      'query': query,
      'offset_date': offsetDate,
      'offset_id': offsetId,
      'offset_topic': offsetTopic,
      'limit': limit,
    }, const Duration(seconds: 35));
    return TgForumTopicsPage.fromJson(Map<String, dynamic>.from(res));
  }

  Future<bool> createForumTopic(int chatId, String title) async {
    if (demo) return true;
    try {
      await invokeChecked('createForumTopic', {
        'chat_id': chatId,
        'title': title.trim(),
      }, const Duration(seconds: 30));
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  Future<bool> toggleForumTopicPinned(int chatId, int topicId, bool pinned) async {
    if (demo) return true;
    try {
      await invokeChecked('toggleForumTopicPinned', {
        'chat_id': chatId,
        'topic_id': topicId,
        'pinned': pinned,
      }, const Duration(seconds: 25));
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  Future<bool> setForumTopicClosed(int chatId, int topicId, bool closed) async {
    if (demo) return true;
    try {
      await invokeChecked('setForumTopicClosed', {
        'chat_id': chatId,
        'topic_id': topicId,
        'closed': closed,
      }, const Duration(seconds: 25));
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  Future<List<TgMessage>> fetchForumTopicMessages({
    required int chatId,
    required int topicId,
    int fromMessageId = 0,
    int limit = 50,
  }) async {
    if (demo) return const [];
    final res = await invokeChecked('getChatHistory', {
      'chat_id': chatId,
      'from_message_id': fromMessageId,
      'offset': 0,
      'limit': limit,
      'only_local': false,
      'thread_id': topicId,
    }, const Duration(seconds: 45));
    final rawList = res['messages'];
    final out = <TgMessage>[];
    if (rawList is List) {
      for (final raw in rawList) {
        if (raw is Map) {
          final m = TgMessage.fromRaw(Map<String, dynamic>.from(raw));
          if (m.id > 0) out.add(m);
        }
      }
    }
    out.sort((a, b) => a.id.compareTo(b.id));
    return out;
  }

  Future<TgMessage?> sendForumTopicText(int chatId, int topicId, String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    if (demo) {
      return TgMessage(
        id: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        chatId: chatId,
        isOutgoing: true,
        date: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        text: trimmed,
      );
    }
    try {
      final resp = await invokeChecked('sendMessage', {
        'chat_id': chatId,
        'thread_id': topicId,
        'input_message_content': {
          '@type': 'inputMessageText',
          'text': {
            '@type': 'formattedText',
            'text': trimmed,
            'entities': const [],
          },
        },
      }, const Duration(seconds: 50));
      if (resp['@type'] == 'message') {
        return TgMessage.fromRaw(Map<String, dynamic>.from(resp));
      }
      return null;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return null;
    }
  }

  // ─────────────── privacy check ───────────────

  static const privacyDefs = <List<String>>[
    ['userPrivacySettingShowPhoneNumber', '手机号可见性', '谁能看到你的手机号'],
    ['userPrivacySettingShowStatus', '最后上线时间', '谁能看到你的在线状态'],
    ['userPrivacySettingShowProfilePhoto', '头像可见性', '谁能看到你的头像'],
    ['userPrivacySettingShowBio', '个人简介可见性', '谁能看到你的个人简介'],
    ['userPrivacySettingShowBirthday', '生日可见性', '谁能看到你的出生日期'],
    ['userPrivacySettingShowLinkInForwardedMessages', '转发消息中的链接', '转发消息时是否保留用户名链接'],
    ['userPrivacySettingAllowVoiceMessages', '语音消息', '谁可以给你发送语音消息'],
    ['userPrivacySettingAllowCalls', '语音与视频通话', '谁可以给你打 Telegram 电话'],
    ['userPrivacySettingAllowFindingByPhoneNumber', '通过手机号找到我', '别人能否凭手机号搜到你'],
    ['userPrivacySettingAllowChatInvites', '群组与频道邀请', '谁可以把你拉进群组或频道'],
  ];

  Future<List<PrivacyCheckItem>> fetchPrivacyChecks() async {
    final out = <PrivacyCheckItem>[];
    for (final d in privacyDefs) {
      if (demo) {
        const demoStates = ['所有人', '联系人', '所有人', '联系人', '我的联系人', '所有人', '所有人', '联系人', '不允许', '我的联系人'];
        final idx = privacyDefs.indexOf(d);
        final label = idx >= 0 && idx < demoStates.length
            ? demoStates[idx]
            : '所有人';
        out.add(
          PrivacyCheckItem(
            setting: d[0],
            label: d[1],
            desc: d[2],
            current: label,
            supported: true,
            isPublic: label == '所有人',
          ),
        );
        continue;
      }
      try {
        final res = await invokeChecked('getUserPrivacySettingRules', {
          'setting': {'@type': d[0]},
        }, const Duration(seconds: 15));
        final rules = (res['rules'] is List)
            ? (res['rules'] as List)
            : const [];
        final types = rules
            .whereType<Map>()
            .map((e) => e['@type']?.toString() ?? '')
            .toList();
        final isPublic = types.contains('userPrivacySettingRuleAllowAll');
        out.add(
          PrivacyCheckItem(
            setting: d[0],
            label: d[1],
            desc: d[2],
            current: _ruleLabel(types),
            supported: true,
            isPublic: isPublic,
          ),
        );
      } catch (_) {
        out.add(
          PrivacyCheckItem(
            setting: d[0],
            label: d[1],
            desc: d[2],
            current: '不支持查询',
            supported: false,
            isPublic: false,
          ),
        );
      }
    }
    return out;
  }

  String _ruleLabel(List<String> types) {
    if (types.isEmpty) return '未知';
    if (types.contains('userPrivacySettingRuleAllowAll')) return '所有人';
    if (types.contains('userPrivacySettingRuleAllowContacts')) return '联系人';
    if (types.contains('userPrivacySettingRuleRestrictAll')) return '不允许';
    if (types.contains('userPrivacySettingRuleAllowUsers')) return '指定用户';
    if (types.contains('userPrivacySettingRuleAllowChatMembers'))
      return '指定群成员';
    if (types.contains('userPrivacySettingRuleRestrictContacts')) return '非联系人';
    return '自定义';
  }

  Future<void> setPrivacyRule(String setting, String ruleType) async {
    if (demo) return;
    await invokeChecked('setUserPrivacySettingRules', {
      'setting': {'@type': setting},
      'rules': {
        '@type': 'userPrivacySettingRules',
        'rules': [
          {'@type': ruleType},
        ],
      },
    }, const Duration(seconds: 15));
  }

  // ─────────────── demo（仅 TELEGRAM_DEMO=1 时用于界面自检/截图） ───────────────

  /// variant 0 = 主示例账号（Alice 等 6 个会话）；variant 1 = 「工作号」示例账号（Bob 等 3 个会话）
  /// loginPreview = true 时保留种子数据但先停在登录页（手机号步骤），用于演示/验证扫码登录界面。
  // ─────────────── 黑名单 ───────────────

  Future<List<TgBlockedUser>> fetchBlockedUsers({
    int offset = 0,
    int limit = 100,
  }) async {
    if (demo) {
      final out = <TgBlockedUser>[];
      for (final chat in chats.values) {
        final uid = contactUserIds[chat.id] ?? chat.id;
        if (!_demoBlockedUserIds.contains(chat.id) &&
            !_demoBlockedUserIds.contains(uid)) {
          continue;
        }
        out.add(
          TgBlockedUser(
            userId: uid,
            name: chat.title,
            username: contactUsernames[uid] ?? '@${chat.title.toLowerCase()}',
            blockedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
          ),
        );
      }
      return out;
    }
    try {
      final raw = await invokeChecked('getBlockedUsers', {
        'offset': offset,
        'limit': limit,
      }, const Duration(seconds: 30));
      final list = raw['users'];
      if (list is! List) return const [];
      final out = <TgBlockedUser>[];
      for (final item in list) {
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        final uid = _int(map['id']);
        if (uid <= 0) continue;
        final name = tdUserDisplayName(map);
        out.add(
          TgBlockedUser(
            userId: uid,
            name: name.isEmpty ? '已拉黑用户' : name,
            username: tdUserUsername(map),
            blockedAt: _int(map['blocked_at']),
          ),
        );
      }
      return out;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return const [];
    }
  }

  Future<bool> setUserBlocked(int chatId, bool blocked) async {
    if (demo) {
      final uid = contactUserIds[chatId] ?? chatId;
      if (blocked) {
        _demoBlockedUserIds.add(chatId);
        _demoBlockedUserIds.add(uid);
      } else {
        _demoBlockedUserIds.remove(chatId);
        _demoBlockedUserIds.remove(uid);
      }
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked(blocked ? 'blockUser' : 'unblockUser', {
        'chat_id': chatId,
      }, const Duration(seconds: 20));
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  // ─────────────── 两步验证 ───────────────

  Future<TgPasswordState?> fetchPasswordState() async {
    if (demo) {
      return TgPasswordState(
        hasPassword: _demoPassword.isNotEmpty,
        hint: _demoPasswordHint,
        loginEmailPattern: _demoLoginEmailPattern,
      );
    }
    try {
      final raw = await invokeChecked(
        'getPasswordState',
        const {},
        const Duration(seconds: 20),
      );
      return TgPasswordState(
        hasPassword: raw['has_password'] == true,
        hasRecovery: raw['has_recovery'] == true,
        hasSecureValues: raw['has_secure_values'] == true,
        hint: ((raw['hint'] as String?) ?? '').trim(),
        emailPattern: ((raw['email_unconfirmed_pattern'] as String?) ?? '')
            .trim(),
        loginEmailPattern: ((raw['login_email_pattern'] as String?) ?? '')
            .trim(),
        pendingResetDate: _int(raw['pending_reset_date']),
      );
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return null;
    }
  }

  Future<bool> updatePassword({
    required String currentPassword,
    required String newPassword,
    String hint = '',
  }) async {
    if (demo) {
      if (_demoPassword.isNotEmpty && currentPassword != _demoPassword) {
        lastError = '当前两步验证密码不正确';
        return false;
      }
      if (newPassword.isNotEmpty && newPassword.length < 4) {
        lastError = '两步验证密码至少需要 4 个字符';
        return false;
      }
      _demoPassword = newPassword;
      _demoPasswordHint = newPassword.isEmpty ? '' : hint.trim();
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('updatePassword', {
        'current_password': currentPassword,
        'new_password': newPassword,
        'hint': hint,
      }, const Duration(seconds: 30));
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  // ─────────────── 群组与频道管理 ───────────────

  Future<TgChatManagement?> fetchChatManagement(int chatId) async {
    if (demo) {
      final info = await fetchChatInfo(chatId);
      final chat = chats[chatId];
      if (info == null || chat == null) return null;
      final members = <TgChatMember>[];
      for (final m in info.members) {
        final role = _demoMemberRoles['$chatId:${m.userId}'];
        if (role == '已移除') continue;
        members.add(
          TgChatMember(
            userId: m.userId,
            name: m.name,
            username: m.username,
            statusLabel: role ?? m.statusLabel,
            photoFileId: m.photoFileId,
            photoPath: m.photoPath,
          ),
        );
      }
      final links = _demoInviteLinkLists.putIfAbsent(chatId, () {
        final primary = _demoInviteLinks[chatId] ?? '';
        return primary.isEmpty
            ? <TgInviteLink>[]
            : [TgInviteLink(link: primary, permanent: true, date: 1700000000)];
      });
      return TgChatManagement(
        chatId: chatId,
        isChannel: chat.isChannel,
        slowModeSeconds: _demoSlowModes[chatId] ?? 0,
        signaturesEnabled: _demoSignatures[chatId] ?? chat.isChannel,
        historyTtl: _demoHistoryTtl[chatId] ?? 0,
        members: members,
        inviteLinks: List.unmodifiable(links),
      );
    }
    try {
      final raw = await invokeChecked('getChatManagement', {
        'chat_id': chatId,
      }, const Duration(seconds: 40));
      final rawMembers = raw['members'];
      var members = <TgChatMember>[];
      if (rawMembers is List) {
        final lookup = await _loadMemberUsers(rawMembers);
        members = parseTdChatMembers(rawMembers, userLookup: lookup);
      }
      var links = <TgInviteLink>[];
      try {
        final rawLinks = await invokeChecked('listChatInviteLinks', {
          'chat_id': chatId,
        }, const Duration(seconds: 25));
        final list = rawLinks['invite_links'];
        if (list is List) {
          for (final item in list) {
            if (item is! Map) continue;
            links.add(_parseInviteLink(item));
          }
        }
      } catch (_) {}
      return TgChatManagement(
        chatId: chatId,
        isChannel: raw['is_channel'] == true,
        slowModeSeconds: _int(raw['slow_mode_seconds']),
        signaturesEnabled: raw['signatures_enabled'] == true,
        historyTtl: _int(raw['history_ttl']),
        members: members,
        inviteLinks: links,
      );
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return null;
    }
  }

  TgInviteLink _parseInviteLink(Map<dynamic, dynamic> raw) {
    return TgInviteLink(
      link: ((raw['invite_link'] as String?) ?? '').trim(),
      name: ((raw['name'] as String?) ?? '').trim(),
      date: _int(raw['date']),
      expireDate: _int(raw['expire_date']),
      usageLimit: _int(raw['member_limit']),
      usage: _int(raw['usage']),
      requestNeeded: raw['request_needed'] == true,
      revoked: raw['is_revoked'] == true,
      permanent: raw['is_permanent'] == true,
    );
  }

  Future<bool> setChatMemberRole(int chatId, int userId, String role) async {
    if (demo) {
      final label = switch (role) {
        'admin' => '管理员',
        'member' => '成员',
        'ban' || 'kick' => '已移除',
        _ => '成员',
      };
      _demoMemberRoles['$chatId:$userId'] = label;
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('setChatMemberRole', {
        'chat_id': chatId,
        'user_id': userId,
        'role': role,
      }, const Duration(seconds: 25));
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  Future<bool> removeChatMember(int chatId, int userId) =>
      setChatMemberRole(chatId, userId, 'kick');

  Future<bool> setChatSlowMode(int chatId, int seconds) async {
    if (demo) {
      _demoSlowModes[chatId] = seconds;
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('setChatSlowMode', {
        'chat_id': chatId,
        'seconds': seconds,
      }, const Duration(seconds: 20));
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  Future<bool> toggleChatSignatures(int chatId, bool enabled) async {
    if (demo) {
      _demoSignatures[chatId] = enabled;
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('toggleChatSignatures', {
        'chat_id': chatId,
        'enabled': enabled,
      }, const Duration(seconds: 20));
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  Future<bool> setChatHistoryTtl(int chatId, int period) async {
    if (demo) {
      _demoHistoryTtl[chatId] = period;
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('setChatHistoryTtl', {
        'chat_id': chatId,
        'period': period,
      }, const Duration(seconds: 20));
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  Future<bool> setChatPhoto(int chatId, PickedLocalFile file) async {
    if (demo) {
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('setChatPhoto', {
        'chat_id': chatId,
        'path': file.path,
      }, const Duration(seconds: 60));
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  Future<TgInviteLink?> createChatInviteLinkNamed(
    int chatId, {
    String name = '',
    int memberLimit = 0,
  }) async {
    if (demo) {
      final link = 'https://t.me/+demo${DateTime.now().millisecondsSinceEpoch}';
      final item = TgInviteLink(
        link: link,
        name: name.trim(),
        date: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        usageLimit: memberLimit,
        permanent: memberLimit <= 0,
      );
      _demoInviteLinkLists
          .putIfAbsent(chatId, () => <TgInviteLink>[])
          .add(item);
      notifyListeners();
      return item;
    }
    try {
      final raw = await invokeChecked('createChatInviteLink', {
        'chat_id': chatId,
        if (name.trim().isNotEmpty) 'name': name.trim(),
        if (memberLimit > 0) 'member_limit': memberLimit,
      }, const Duration(seconds: 25));
      notifyListeners();
      return _parseInviteLink(raw);
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return null;
    }
  }

  Future<bool> revokeChatInviteLink(int chatId, String link) async {
    if (demo) {
      final list = _demoInviteLinkLists[chatId];
      if (list == null) return false;
      final index = list.indexWhere((e) => e.link == link);
      if (index < 0) return false;
      final old = list[index];
      list[index] = TgInviteLink(
        link: old.link,
        name: old.name,
        date: old.date,
        expireDate: old.expireDate,
        usageLimit: old.usageLimit,
        usage: old.usage,
        requestNeeded: old.requestNeeded,
        revoked: true,
        permanent: old.permanent,
      );
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('revokeChatInviteLink', {
        'chat_id': chatId,
        'invite_link': link,
      }, const Duration(seconds: 25));
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  // ─────────────── GIF 搜索与发送 ───────────────

  Future<TgGifSearchPage?> searchGifs(
    int chatId,
    String query, {
    String offset = '',
  }) async {
    if (demo) {
      final results = <TgGifResult>[];
      final clean = query.trim();
      final titles = clean.isEmpty
          ? ['庆祝', '加载中', '好的', '开心']
          : ['$clean 结果 1', '$clean 结果 2', '$clean 结果 3'];
      for (var i = 0; i < titles.length; i++) {
        results.add(
          TgGifResult(
            id: 'demo-gif-$i',
            title: titles[i],
            documentId: 0,
            accessHash: 0,
            fileReference: '',
            thumbFileId: 0,
            mimeType: 'image/gif',
            width: 240,
            height: 160,
          ),
        );
      }
      return TgGifSearchPage(
        queryId: ++_demoGifQueryId,
        nextOffset: '',
        results: results,
      );
    }
    try {
      final raw = await invokeChecked('searchGifs', {
        'chat_id': chatId,
        'query': query,
        'offset': offset,
      }, const Duration(seconds: 35));
      final list = raw['results'];
      final out = <TgGifResult>[];
      if (list is List) {
        for (final item in list) {
          if (item is! Map) continue;
          final doc = item['document'];
          if (doc is! Map) continue;
          out.add(
            TgGifResult(
              id: ((item['id'] as String?) ?? '').trim(),
              title: ((item['title'] as String?) ?? '').trim(),
              description: ((item['description'] as String?) ?? '').trim(),
              documentId: _int(doc['id']),
              accessHash: _int(doc['access_hash']),
              fileReference: ((doc['file_reference'] as String?) ?? ''),
              thumbFileId: _int(doc['thumb_file_id']),
              mimeType: ((doc['mime_type'] as String?) ?? ''),
              width: _int(item['width']),
              height: _int(item['height']),
            ),
          );
        }
      }
      return TgGifSearchPage(
        queryId: _int(raw['query_id']),
        nextOffset: ((raw['next_offset'] as String?) ?? '').trim(),
        results: out,
      );
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return null;
    }
  }

  Future<String?> downloadGifThumb(TgGifResult gif) {
    if (gif.thumbFileId <= 0) return Future<String?>.value(null);
    return downloadStickerThumb(
      TgStickerResult(
        id: gif.documentId,
        accessHash: gif.accessHash,
        fileReference: gif.fileReference,
        thumbFileId: gif.thumbFileId,
        mimeType: gif.mimeType,
        width: gif.width,
        height: gif.height,
      ),
    );
  }

  Future<bool> sendGif(
    int chatId,
    int queryId,
    String resultId, {
    int? replyToMessageId,
  }) async {
    if (demo) {
      final msg = TgMessage(
        id: _demoNextMessageId(chatId),
        chatId: chatId,
        isOutgoing: true,
        date: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        text: '[GIF]',
        isSticker: true,
        stickerEmoji: 'GIF',
      );
      messages.putIfAbsent(chatId, () => <TgMessage>[]).add(msg);
      final chat = chats[chatId];
      if (chat != null) {
        chat.lastText = '[GIF]';
        chat.lastDate = msg.date;
        chat.lastMessageId = msg.id;
        chat.order = msg.date;
      }
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('sendGif', {
        'chat_id': chatId,
        'query_id': queryId,
        'result_id': resultId,
        if (replyToMessageId != null && replyToMessageId > 0)
          'reply_to': {
            '@type': 'inputMessageReplyToMessage',
            'message_id': replyToMessageId,
          },
      }, const Duration(seconds: 35));
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  Future<bool> stopPoll(int chatId, int messageId) async {
    if (demo) {
      final list = messages[chatId];
      if (list == null) return false;
      final index = list.indexWhere((m) => m.id == messageId);
      if (index < 0) return false;
      final m = list[index];
      final poll = m.poll;
      if (poll == null) return false;
      m.poll = TgPoll(
        question: poll.question,
        options: poll.options,
        totalVoterCount: poll.totalVoterCount,
        isClosed: true,
        isAnonymous: poll.isAnonymous,
        isQuiz: poll.isQuiz,
        allowsMultipleAnswers: poll.allowsMultipleAnswers,
        correctOptionId: poll.correctOptionId,
        explanation: poll.explanation,
        openPeriod: poll.openPeriod,
        closeDate: poll.closeDate,
      );
      notifyListeners();
      return true;
    }
    try {
      await invokeChecked('stopPoll', {
        'chat_id': chatId,
        'message_id': messageId,
      }, const Duration(seconds: 30));
      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  // ─────────────── 语音与视频通话 ───────────────

  TgCall? _callFromResponse(Map<String, dynamic> raw) {
    final callRaw = raw['call'];
    if (callRaw is Map) {
      return TgCall.fromRaw(Map<String, dynamic>.from(callRaw));
    }
    if (raw['id'] != null) {
      return TgCall.fromRaw(raw);
    }
    return null;
  }

  Future<TgCall?> startCall(
    int userId, {
    bool video = false,
    String? gAHashHex,
  }) async {
    if (demo) {
      lastError = '演示模式不支持通话';
      return null;
    }
    try {
      final raw = await invokeChecked('startCall', {
        'user_id': userId,
        'video': video,
        if (gAHashHex != null && gAHashHex.isNotEmpty) 'g_a_hash': gAHashHex,
      }, const Duration(seconds: 35));
      final call = _callFromResponse(raw);
      if (call != null) {
        calls[call.id] = call;
        notifyListeners();
      }
      return call;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return null;
    }
  }

  Future<TgCall?> acceptCall(int callId, {String? gBHex}) async {
    if (demo) return null;
    try {
      final raw = await invokeChecked('acceptCall', {
        'call_id': callId,
        if (gBHex != null && gBHex.isNotEmpty) 'g_b': gBHex,
      }, const Duration(seconds: 35));
      final call = _callFromResponse(raw);
      if (call != null) {
        calls[call.id] = call;
        notifyListeners();
      }
      return call;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return null;
    }
  }

  Future<TgCall?> confirmCall(
    int callId,
    String gBHex, {
    int? keyFingerprint,
  }) async {
    if (demo) return null;
    try {
      final raw = await invokeChecked('confirmCall', {
        'call_id': callId,
        if (keyFingerprint != null) ...{
          'g_a': gBHex,
          'key_fingerprint': keyFingerprint,
        } else
          'g_b': gBHex,
      }, const Duration(seconds: 35));
      final call = _callFromResponse(raw);
      if (call != null) {
        calls[call.id] = call;
        notifyListeners();
      }
      return call;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return null;
    }
  }

  Future<bool> discardCall(
    int callId, {
    String reason = 'hangup',
    int duration = 0,
    bool? video,
  }) async {
    if (demo) return true;
    try {
      await invokeChecked('discardCall', {
        'call_id': callId,
        'reason': reason,
        'duration': duration,
        'video': video ?? (calls[callId]?.video ?? false),
      }, const Duration(seconds: 25));
      final old = calls[callId];
      if (old != null) {
        calls[callId] = TgCall(
          id: old.id,
          accessHash: old.accessHash,
          userId: old.userId,
          video: old.video,
          outgoing: old.outgoing,
          state: 'discarded',
          keyFingerprint: old.keyFingerprint,
          started: old.started,
          connections: old.connections,
        );
        notifyListeners();
      }
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  Future<bool> sendCallSignaling(int callId, String payload) async {
    if (demo) return false;
    try {
      await invokeChecked('sendCallSignaling', {
        'call_id': callId,
        'payload': payload,
      }, const Duration(seconds: 25));
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  /// 发送由外部通话媒体引擎加密好的原始信令数据。
  Future<bool> sendCallRawSignaling(int callId, List<int> data) async {
    if (demo || data.isEmpty) return false;
    try {
      final hex = StringBuffer();
      for (final b in data) {
        hex.write((b & 0xff).toRadixString(16).padLeft(2, '0'));
      }
      await invokeChecked('sendCallRawSignaling', {
        'call_id': callId,
        'data_hex': hex.toString(),
      }, const Duration(seconds: 25));
      return true;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return false;
    }
  }

  Future<Map<String, dynamic>?> _callEngineRequest(
    String method,
    Map<String, dynamic> args, {
    Duration timeout = const Duration(seconds: 35),
  }) async {
    if (demo) {
      lastError = '演示模式不支持通话媒体引擎';
      return null;
    }
    try {
      final raw = await invokeChecked(method, args, timeout);
      return Map<String, dynamic>.from(raw);
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return null;
    }
  }

  Future<bool> callEngineAvailable() async {
    final r = await _callEngineRequest('callEngineStatus', const {});
    if (r == null) return false;
    if (r['available'] != true) {
      lastError = (r['error'] ?? lastError).toString();
      return false;
    }
    return true;
  }

  Future<Map<String, dynamic>?> callEngineDhConfig() =>
      _callEngineRequest('callEngineGetDhConfig', const {});

  Future<bool> callEngineCreateCall(int userId) async {
    final r = await _callEngineRequest('callEngineCreateCall', {
      'user_id': userId,
    });
    return r != null;
  }

  Future<String?> callEngineInitExchange(
    int userId, {
    required int g,
    required String pHex,
    required String randomHex,
    String? gAHashHex,
  }) async {
    final r = await _callEngineRequest('callEngineInitExchange', {
      'user_id': userId,
      'g': g,
      'p_hex': pHex,
      'random_hex': randomHex,
      if (gAHashHex != null && gAHashHex.isNotEmpty) 'g_a_hash_hex': gAHashHex,
    });
    final key = r?['key_hex']?.toString() ?? '';
    return key.isEmpty ? null : key;
  }

  Future<Map<String, dynamic>?> callEngineExchangeKeys(
    int userId,
    String gAOrBHex, {
    int keyFingerprint = 0,
  }) => _callEngineRequest('callEngineExchangeKeys', {
    'user_id': userId,
    'g_a_or_b_hex': gAOrBHex,
    'key_fingerprint': keyFingerprint,
  });

  Future<bool> callEngineSetAudio(int userId, {bool video = false}) async {
    final r = await _callEngineRequest('callEngineSetAudio', {
      'user_id': userId,
      'video': video,
    });
    if (r == null) return false;
    if (Platform.isAndroid) {
      if (video) {
        try {
          final ok = await _cameraChannel.invokeMethod<bool>('startCamera');
          if (ok != true) {
            final keep = lastError ?? '';
            await callEngineStop(userId);
            lastError = keep.isEmpty ? '打开摄像头失败' : keep;
            return false;
          }
          _cameraCallUserId = userId;
        } on MissingPluginException {
          // 没有系统摄像头桥接时仅使用音频。
        } catch (e) {
          lastError = '打开摄像头失败：$e';
          return false;
        }
      } else {
        await _stopCameraBridge();
      }
    }
    return true;
  }

  Future<bool> callEngineConnect(
    int userId,
    List<TgCallConnection> connections, {
    bool p2pAllowed = true,
  }) async {
    final r = await _callEngineRequest('callEngineConnect', {
      'user_id': userId,
      'p2p_allowed': p2pAllowed,
      'connections': connections
          .map(
            (c) => {
              'id': c.id,
              'ip': c.ip,
              'ipv6': c.ipv6,
              'port': c.port,
              'turn': c.turn,
              'stun': c.stun,
              'tcp': c.tcp,
              'username': c.username,
              'password': c.password,
              'peer_tag': c.peerTag,
            },
          )
          .toList(),
    });
    return r != null;
  }

  Future<bool> callEngineSendSignaling(int userId, List<int> data) async {
    if (data.isEmpty) return false;
    final hex = StringBuffer();
    for (final b in data) {
      hex.write((b & 0xff).toRadixString(16).padLeft(2, '0'));
    }
    final r = await _callEngineRequest('callEngineSendSignaling', {
      'user_id': userId,
      'data_hex': hex.toString(),
    }, timeout: const Duration(seconds: 20));
    return r != null;
  }

  Future<bool> callEngineMute(int userId, bool mute) async {
    final r = await _callEngineRequest(
      mute ? 'callEngineMute' : 'callEngineUnmute',
      {'user_id': userId},
      timeout: const Duration(seconds: 15),
    );
    return r != null;
  }

  Future<void> callEngineStop(int userId) async {
    await _stopCameraBridge();
    await _callEngineRequest('callEngineStop', {
      'user_id': userId,
    }, timeout: const Duration(seconds: 10));
  }

  Future<TgCall?> getCallState(int callId) async {
    if (demo) return calls[callId];
    try {
      final raw = await invokeChecked('getCallState', {
        'call_id': callId,
      }, const Duration(seconds: 20));
      final call = _callFromResponse(raw);
      if (call != null) calls[call.id] = call;
      return call;
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      return null;
    }
  }

  int _demoNextMessageId(int chatId) {
    final list = messages[chatId] ?? const <TgMessage>[];
    var maxId = 0;
    for (final m in list) {
      if (m.id > maxId) maxId = m.id;
    }
    return maxId + 1;
  }

  void initDemo({int variant = 0, bool loginPreview = false}) {
    demo = true;
    authState = 'ready';
    connectionState = 'connectionStateReady';
    meName = variant == 0 ? 'Rinagi' : '工作号 · Rinagi';
    mePhone = variant == 0 ? '+86 138****0000' : '+86 139****0001';
    tdVersion = '1.8.72 (demo)';
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    void seed(TgChat chat, List<TgMessage> msgs) {
      chats[chat.id] = chat;
      messages[chat.id] = msgs;
      if (msgs.isNotEmpty) {
        final last = msgs.reduce((a, b) => a.date >= b.date ? a : b);
        chat.lastText = last.text;
        chat.lastDate = last.date;
        chat.lastMessageId = last.id;
      }
    }

    if (variant == 1) {
      // 「工作号」示例账号：只放自己的工作会话，不与主账号混在一起
      seed(
        TgChat(
          id: 11,
          title: 'Bob',
          type: 'private',
          order: 5000,
          unreadCount: 1,
        ),
        [
          TgMessage(
            id: 1101,
            chatId: 11,
            isOutgoing: false,
            date: now - 2400,
            text: 'Did you get the design doc I sent?',
          ),
          TgMessage(
            id: 1102,
            chatId: 11,
            isOutgoing: true,
            date: now - 2200,
            text: '刚发你邮箱了，附件是 v2 版。',
          ),
          TgMessage(
            id: 1103,
            chatId: 11,
            isOutgoing: false,
            date: now - 1500,
            text: 'Got it, thanks!',
          ),
        ],
      );
      seed(
        TgChat(
          id: 12,
          title: '设计评审组',
          type: 'group',
          order: 4000,
          unreadCount: 3,
        ),
        [
          TgMessage(
            id: 1201,
            chatId: 12,
            isOutgoing: false,
            date: now - 5400,
            text: '本周设计评审改到周四下午 3 点，会议室 B。',
          ),
          TgMessage(
            id: 1202,
            chatId: 12,
            isOutgoing: true,
            date: now - 5200,
            text: '收到，我把多账号切换的稿子也带上。',
          ),
          TgMessage(
            id: 1203,
            chatId: 12,
            isOutgoing: false,
            date: now - 5000,
            text: '记得把新版图标一起带过去。',
          ),
        ],
      );
      seed(TgChat(id: 13, title: 'Rust 周刊', type: 'channel', order: 3000), [
        TgMessage(
          id: 1301,
          chatId: 13,
          isOutgoing: false,
          date: now - 9000,
          text: '本周 Rust 生态：Tauri 2 稳定版发布，桌面应用选择更多了。',
        ),
        TgMessage(
          id: 1302,
          chatId: 13,
          isOutgoing: false,
          date: now - 8000,
          text: 'Cargo 1.101 预告：并行前端构建进入测试。',
        ),
      ]);
      contactUserIds[11] = 880011;
      contactPhones[11] = '+86 139 0000 0011';
      notifyListeners();
      return;
    }

    seed(
      TgChat(
        id: 1,
        title: 'Alice',
        type: 'private',
        order: 5000,
        unreadCount: 2,
      ),
      [
        TgMessage(
          id: 101,
          chatId: 1,
          isOutgoing: false,
          date: now - 3600,
          text: 'Hey! Have you tried the new Rust + Flutter Nagigram client?',
        ),
        TgMessage(
          id: 102,
          chatId: 1,
          isOutgoing: true,
          date: now - 3500,
          text: '刚刚把骨架搭好，正在接入自研协议层。',
        ),
        TgMessage(
          id: 103,
          chatId: 1,
          isOutgoing: false,
          date: now - 1800,
          text: 'Looks great! Can it translate messages?',
        ),
        TgMessage(
          id: 107,
          chatId: 1,
          isOutgoing: false,
          date: now - 1500,
          text: '项目仓库：https://github.com/ciaotanjiajun/Nagigram',
        ),
        TgMessage(
          id: 105,
          chatId: 1,
          isOutgoing: false,
          date: now - 900,
          text: '[文件] Rust-Flutter-架构笔记.pdf',
          isDocument: true,
          docFileId: 9901,
          docName: 'Rust-Flutter-架构笔记.pdf',
          docSize: 1245184,
        ),
        TgMessage(
          id: 104,
          chatId: 1,
          isOutgoing: false,
          date: now - 600,
          text: '这个翻译按钮好用的话我就长期用了。',
        ),
        TgMessage(
          id: 106,
          chatId: 1,
          isOutgoing: false,
          date: now - 300,
          text: '[语音]',
          isVoice: true,
          voiceFileId: 9902,
          voiceDuration: 6,
          voiceSize: 1059144,
        ),
        TgMessage(
          id: 109,
          chatId: 1,
          isOutgoing: false,
          date: now - 260,
          text: '[视频] 相册示例 · 海边日落',
          caption: '周末拍的三个片段，自动合并成一个相册气泡。',
          isVideo: true,
          videoFileId: 9911,
          videoName: '相册示例-海边日落.mp4',
          videoSize: 6291456,
          videoDuration: 24,
          mediaAlbumId: 8801,
        ),
        TgMessage(
          id: 110,
          chatId: 1,
          isOutgoing: false,
          date: now - 255,
          text: '[视频] 相册示例 · 晚风',
          isVideo: true,
          videoFileId: 9912,
          videoName: '相册示例-晚风.mp4',
          videoSize: 4194304,
          videoDuration: 16,
          mediaAlbumId: 8801,
        ),
        TgMessage(
          id: 111,
          chatId: 1,
          isOutgoing: false,
          date: now - 250,
          text: '[视频] 相册示例 · 城市灯光',
          isVideo: true,
          videoFileId: 9913,
          videoName: '相册示例-城市灯光.mp4',
          videoSize: 8388608,
          videoDuration: 38,
          mediaAlbumId: 8801,
        ),
        TgMessage(
          id: 108,
          chatId: 1,
          isOutgoing: false,
          date: now - 200,
          text: '[音频] 云端漫步',
          isAudio: true,
          audioFileId: 9905,
          audioTitle: '云端漫步',
          audioPerformer: 'Nagigram Demo',
          audioFileName: 'cloud-walk.mp3',
          audioDuration: 186,
          audioSize: 4325376,
        ),
        TgMessage(
          id: 112,
          chatId: 1,
          isOutgoing: false,
          date: now - 170,
          text: '[联系人] Carol Wang',
          contact: const TgContact(
            userId: 880002,
            phoneNumber: '+86 138 0013 8000',
            firstName: 'Carol',
            lastName: 'Wang',
          ),
        ),
        TgMessage(
          id: 113,
          chatId: 1,
          isOutgoing: false,
          date: now - 4200,
          text: '[通话] 未接来电',
          isCall: true,
          callUniqueId: 7001,
          callDuration: 0,
          callIsVideo: false,
          callDiscardReason: 'callDiscardReasonMissed',
        ),
        TgMessage(
          id: 114,
          chatId: 1,
          isOutgoing: true,
          date: now - 3800,
          text: '[通话] 已拨出',
          isCall: true,
          callUniqueId: 7002,
          callDuration: 185,
          callIsVideo: true,
          callDiscardReason: 'callDiscardReasonHungUp',
        ),
        TgMessage(
          id: 115,
          chatId: 1,
          isOutgoing: false,
          date: now - 3400,
          text: '[通话] 已接听',
          isCall: true,
          callUniqueId: 7003,
          callDuration: 64,
          callIsVideo: false,
          callDiscardReason: 'callDiscardReasonHungUp',
        ),
      ],
    );
    contactUserIds[1] = 880001;
    contactPhones[1] = '+86 138 0000 1001';
    seed(
      TgChat(
        id: 2,
        title: 'Flutter 中文社区',
        type: 'group',
        order: 4000,
        unreadCount: 5,
      ),
      [
        TgMessage(
          id: 201,
          chatId: 2,
          isOutgoing: false,
          date: now - 7200,
          text: '欢迎加入 Flutter 中文社区，本周六有线上分享：自研 MTProto 协议从 0 到 1。',
        ),
        TgMessage(
          id: 202,
          chatId: 2,
          isOutgoing: false,
          date: now - 7100,
          text: '🔥 代开发票 低价代办 加微信 abc123 · 示例广告 · 可在设置里添加「代开发票」关键词测试广告过滤',
        ),
        TgMessage(
          id: 203,
          chatId: 2,
          isOutgoing: false,
          date: now - 7000,
          text: 'Rust FFI + Flutter 的组合在桌面端确实很稳。',
        ),
        TgMessage(
          id: 204,
          chatId: 2,
          isOutgoing: true,
          date: now - 6900,
          text: '收到，周六见。',
        ),
        TgMessage(
          id: 205,
          chatId: 2,
          isOutgoing: false,
          date: now - 6800,
          text: '[贴纸]',
          isSticker: true,
          stickerFileId: 9903,
          stickerEmoji: '🐱',
        ),
      ],
    );
    seed(
      TgChat(
        id: 3,
        title: 'Telegram 官方频道',
        type: 'channel',
        order: 3000,
        unreadCount: 1,
      ),
      [
        TgMessage(
          id: 301,
          chatId: 3,
          isOutgoing: false,
          date: now - 86400,
          text: 'Telegram 客户端更新：新的隐私设置与会话分组体验。',
        ),
        TgMessage(
          id: 302,
          chatId: 3,
          isOutgoing: false,
          date: now - 86000,
          text: 'Channels can now publish richer media posts with faster loading.',
        ),
        TgMessage(
          id: 303,
          chatId: 3,
          isOutgoing: false,
          date: now - 85000,
          text: '[图片] 傍晚的山间小屋',
          caption: '傍晚的山间小屋，分享给大家',
          isPhoto: true,
          photoPath: demoPhotoPath,
        ),
        TgMessage(
          id: 304,
          chatId: 3,
          isOutgoing: false,
          date: now - 84000,
          text: '[视频] 新版本功能速览',
          caption: '新版本功能速览：多账号切换与语音、视频、贴纸消息。',
          isVideo: true,
          videoFileId: 9904,
          videoName: 'Telegram-新版本功能速览.mp4',
          videoSize: 8388608,
          videoDuration: 42,
        ),
        TgMessage(
          id: 305,
          chatId: 3,
          isOutgoing: false,
          date: now - 83800,
          text: '[音频] 夜航星',
          isAudio: true,
          audioFileId: 9906,
          audioTitle: '夜航星',
          audioPerformer: 'Demo Studio',
          audioFileName: 'night-flight.mp3',
          audioDuration: 214,
          audioSize: 5242880,
        ),
      ],
    );
    seed(TgChat(id: 6, title: 'Rust 日报', type: 'channel', order: 2500), [
      TgMessage(
        id: 601,
        chatId: 6,
        isOutgoing: false,
        date: now - 90000,
        text: 'Rust 1.100 发布：编译速度与错误提示继续改进。',
      ),
      TgMessage(
        id: 602,
        chatId: 6,
        isOutgoing: false,
        date: now - 4000,
        text: 'Rust + Flutter 桌面开发实践：用零依赖 FFI 把核心逻辑放到 Rust 里。',
      ),
    ]);
    seed(TgChat(id: 4, title: '妈妈', type: 'private', order: 2000), [
      TgMessage(
        id: 401,
        chatId: 4,
        isOutgoing: false,
        date: now - 172800,
        text: '晚饭吃了吗？早点休息。',
      ),
      TgMessage(
        id: 402,
        chatId: 4,
        isOutgoing: true,
        date: now - 171000,
        text: '吃了，马上就睡～',
      ),
    ]);
    seed(TgChat(id: 5, title: '收藏夹', type: 'private', order: 1000), [
      TgMessage(
        id: 501,
        chatId: 5,
        isOutgoing: true,
        date: now - 259200,
        text: 'Saved Messages：把想收藏的链接先丢到这里。',
      ),
      TgMessage(
        id: 502,
        chatId: 5,
        isOutgoing: true,
        date: now - 172800,
        text: '项目仓库：https://github.com/ciaotanjiajun/Nagigram',
      ),
      TgMessage(
        id: 503,
        chatId: 5,
        isOutgoing: true,
        date: now - 86400,
        text: 'Rust + Flutter 桌面开发实践：Rust 负责核心逻辑，Flutter 负责界面。',
      ),
      TgMessage(
        id: 504,
        chatId: 5,
        isOutgoing: true,
        date: now - 86300,
        text: '[音频] 午后咖啡',
        isAudio: true,
        audioFileId: 9907,
        audioTitle: '午后咖啡',
        audioPerformer: 'Nagigram Demo',
        audioFileName: 'afternoon-coffee.mp3',
        audioDuration: 165,
        audioSize: 3984588,
      ),
    ]);
    if (loginPreview) {
      authState = 'wait_phone';
    }
    notifyListeners();
  }
}

List<int> _hexBytes(String hex) {
  final clean = hex.replaceAll(RegExp(r'[^0-9a-fA-F]'), '');
  final out = <int>[];
  for (var i = 0; i + 1 < clean.length; i += 2) {
    out.add(int.parse(clean.substring(i, i + 2), radix: 16));
  }
  return out;
}
