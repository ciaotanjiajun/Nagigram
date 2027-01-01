import 'link_text.dart';

/// 从 TDLib 的 chatPhotoInfo / profilePhoto 里取第一个可用文件 id（优先 small）。
int photoFileIdFrom(dynamic photo) {
  if (photo is! Map) return 0;
  for (final key in ['small', 'big']) {
    final f = photo[key];
    if (f is Map) {
      final raw = f['id'];
      final id = raw is num
          ? raw.toInt()
          : (raw is String ? int.tryParse(raw) ?? 0 : 0);
      if (id > 0) return id;
    }
  }
  return 0;
}

/// 读取消息内容里的链接预览：TDLib 1.8.72 起字段名为 `link_preview`，
/// 旧版本以及兼容测试数据使用 `web_page`，两套都兼容。
Map<String, dynamic>? linkPreviewFromContent(Map<String, dynamic>? content) {
  if (content == null) return null;
  for (final key in const ['link_preview', 'web_page']) {
    final raw = content[key];
    if (raw is Map) {
      final url = ((raw['url'] as String?) ?? '').trim();
      if (url.isNotEmpty) return Map<String, dynamic>.from(raw);
    }
  }
  return null;
}

/// `linkPreview.title/description` 在新版 TDLib 里可能是字符串或 formattedText。
String linkPreviewText(dynamic raw) {
  if (raw is String) return raw.trim();
  if (raw is Map) {
    final text = raw['text'];
    if (text is String) return text.trim();
  }
  return '';
}

/// TDLib 对象 → 界面模型的轻量封装（不引入任何第三方依赖）。
/// 把 TDLib 风格的 `UserStatus` 转成联系人页副标题文案。
String formatTdUserStatus(dynamic status, {DateTime? now}) {
  if (status is! Map) return '';
  switch (status['@type']) {
    case 'userStatusOnline':
      return '在线';
    case 'userStatusRecently':
      return '最近曾上线';
    case 'userStatusLastWeek':
      return '最近一周内曾上线';
    case 'userStatusLastMonth':
      return '最近一月内曾上线';
    case 'userStatusOffline':
      final raw = status['was_online'];
      final epoch = raw is num ? raw.toInt() : 0;
      if (epoch <= 0) return '';
      final dt = DateTime.fromMillisecondsSinceEpoch(epoch * 1000);
      final current = now ?? DateTime.now();
      String two(int value) => value.toString().padLeft(2, '0');
      if (dt.year == current.year &&
          dt.month == current.month &&
          dt.day == current.day) {
        return '最近上线于 ${two(dt.hour)}:${two(dt.minute)}';
      }
      final year = dt.year.toString().padLeft(4, '0').substring(2);
      return '最近上线于 ${dt.month}/${dt.day}/$year';
    default:
      return '';
  }
}

/// 会话免打扰「永久」时长，与 Telegram 客户端口径一致。
const int chatMuteForeverSeconds = 315360000;

/// 会话免打扰可选时长，顺序与底部选择器一致。
const List<(String, int)> chatMuteDurations = <(String, int)>[
  ('1 小时', 3600),
  ('8 小时', 8 * 3600),
  ('1 天', 86400),
  ('1 周', 7 * 86400),
  ('1 个月', 30 * 86400),
  ('永久', chatMuteForeverSeconds),
];

class TgChat {
  TgChat({
    required this.id,
    required this.title,
    required this.type,
    this.lastText = '',
    this.lastDate = 0,
    this.unreadCount = 0,
    this.pinned = false,
    this.isMuted = false,
    this.isMarkedAsUnread = false,
    this.isArchived = false,
    this.order = 0,
    this.inMainList = true,
    this.lastMessageId = 0,
    this.photoFileId = 0,
    this.photoPath = '',
    this.isMember = true,
    this.canPost = true,
    Map<String, dynamic>? notificationSettings,
  }) : notificationSettings = notificationSettings ?? <String, dynamic>{};

  final int id;
  String title;

  /// private / group / channel / secret / unknown
  String type;
  String lastText;
  int lastDate;
  int unreadCount;
  bool pinned;
  bool isMuted;
  bool isMarkedAsUnread;
  bool isArchived;
  int order;
  bool inMainList;
  int lastMessageId;

  /// 当前账号是否已加入频道或群组；公开频道未加入时可展示加入入口。
  bool isMember;

  /// 当前账号是否有发言权限；广播频道普通成员只能阅读。
  bool canPost;
  Map<String, dynamic> notificationSettings;

  /// 会话头像（chatPhotoInfo 的 small/big 文件）与下载后的本地路径。
  int photoFileId;
  String photoPath;
  bool photoLoading = false;
  bool photoRequested = false;

  bool get isPrivate => type == 'private' || type == 'secret';
  bool get isGroup => type == 'group';
  bool get isChannel => type == 'channel';
  bool get hasUnread => unreadCount > 0 || isMarkedAsUnread;

  /// 会话通知是否显示消息预览；服务端未下发该字段时默认显示。
  bool get showsNotificationPreview {
    final value = notificationSettings['show_preview'];
    return value is bool ? value : true;
  }

  /// 会话免打扰状态的简短说明。
  String get muteStatusLabel {
    if (!isMuted) return '未开启';
    final muteFor = notificationSettings['mute_for'];
    if (muteFor is! num || muteFor <= 0) return '已开启';
    final seconds = muteFor.toInt();
    if (seconds >= chatMuteForeverSeconds - 86400) return '已开启 · 永久';
    if (seconds >= 86400) return '已开启 · 剩余 ${seconds ~/ 86400} 天';
    if (seconds >= 3600) return '已开启 · 剩余 ${seconds ~/ 3600} 小时';
    final minutes = (seconds / 60).ceil();
    return '已开启 · 剩余 ${minutes < 1 ? 1 : minutes} 分钟';
  }

  String get typeLabel {
    switch (type) {
      case 'private':
      case 'secret':
        return '私聊';
      case 'group':
        return '群组';
      case 'channel':
        return '频道';
      default:
        return '会话';
    }
  }

  factory TgChat.fromRaw(Map<String, dynamic> raw) {
    final typeRaw = (raw['type'] is Map)
        ? Map<String, dynamic>.from(raw['type'] as Map)
        : <String, dynamic>{};
    final t = typeRaw['@type'] as String? ?? '';
    String kind = 'unknown';
    if (t == 'chatTypePrivate' || t == 'chatTypeSecret') {
      kind = 'private';
    } else if (t == 'chatTypeBasicGroup') {
      kind = 'group';
    } else if (t == 'chatTypeSupergroup') {
      kind = typeRaw['is_channel'] == true ? 'channel' : 'group';
    }
    final last = raw['last_message'];
    String lastText = '';
    int lastDate = 0;
    int lastId = 0;
    if (last is Map) {
      lastText = messageTextFromContent(
        last['content'] is Map
            ? Map<String, dynamic>.from(last['content'] as Map)
            : null,
      );
      lastDate = (last['date'] is num) ? (last['date'] as num).toInt() : 0;
      lastId = (last['id'] is num) ? (last['id'] as num).toInt() : 0;
    }
    final positions = raw['positions'] is List
        ? (raw['positions'] as List)
        : const [];
    var inMain = positions.isEmpty; // 位置尚未下发时先按主列表处理
    var archived = false;
    var order = 0;
    var pinned = false;
    for (final p in positions) {
      if (p is! Map || p['list'] is! Map) continue;
      final listType = (p['list'] as Map)['@type'];
      final posOrder = (p['order'] is num) ? (p['order'] as num).toInt() : 0;
      if (listType == 'chatListMain') {
        if (posOrder != 0) {
          inMain = true;
          archived = false;
          order = posOrder;
          pinned = p['is_pinned'] == true;
        } else {
          inMain = false;
        }
      } else if (listType == 'chatListArchive') {
        if (posOrder != 0) {
          archived = true;
          inMain = false;
          order = posOrder;
          pinned = p['is_pinned'] == true;
        }
      }
    }
    final chatLists = raw['chat_lists'];
    if (chatLists is List) {
      final hasArchive = chatLists.any(
        (l) => l is Map && l['@type'] == 'chatListArchive',
      );
      final hasMain = chatLists.any(
        (l) => l is Map && l['@type'] == 'chatListMain',
      );
      if (hasArchive) {
        archived = true;
        inMain = false;
      } else if (hasMain) {
        archived = false;
        if (positions.isEmpty) inMain = true;
      }
    }
    final notificationSettings = raw['notification_settings'] is Map
        ? Map<String, dynamic>.from(raw['notification_settings'] as Map)
        : <String, dynamic>{};
    final muteFor = notificationSettings['mute_for'];
    final isMuted = muteFor is num && muteFor > 0;
    return TgChat(
      id: (raw['id'] is num) ? (raw['id'] as num).toInt() : 0,
      title: (raw['title'] as String?)?.trim().isNotEmpty == true
          ? raw['title'] as String
          : '未命名会话',
      type: kind,
      lastText: lastText,
      lastDate: lastDate,
      unreadCount: (raw['unread_count'] is num)
          ? (raw['unread_count'] as num).toInt()
          : 0,
      pinned: pinned,
      isMuted: isMuted,
      isMarkedAsUnread: raw['is_marked_as_unread'] == true,
      isArchived: archived,
      order: order,
      inMainList: inMain,
      lastMessageId: lastId,
      photoFileId: photoFileIdFrom(raw['photo']),
      isMember: raw['is_member'] is bool ? raw['is_member'] as bool : true,
      canPost: raw['can_post'] is bool ? raw['can_post'] as bool : true,
      notificationSettings: notificationSettings,
    );
  }
}

/// 会话列表筛选与排序：主列表与已归档列表共用，保证界面与测试口径一致。
bool chatMatchesFilter(TgChat chat, String filter) {
  switch (filter) {
    case 'unread':
      return chat.hasUnread;
    case 'private':
      return chat.isPrivate;
    case 'group':
      return chat.isGroup;
    case 'channel':
      return chat.isChannel;
    default:
      return true;
  }
}

List<TgChat> sortChatList(
  Iterable<TgChat> source, {
  String query = '',
  String filter = 'all',
  bool archived = false,
}) {
  final q = query.trim().toLowerCase();
  final list = source.where((c) {
    if (archived ? !c.isArchived : (!c.inMainList || c.isArchived)) {
      return false;
    }
    if (!chatMatchesFilter(c, filter)) return false;
    if (q.isNotEmpty && !c.title.toLowerCase().contains(q)) return false;
    return true;
  }).toList();
  list.sort((a, b) {
    if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
    if (a.order != b.order) return b.order.compareTo(a.order);
    return b.lastDate.compareTo(a.lastDate);
  });
  return list;
}

/// Telegram 联系人名片（messageContact 的 contact 字段）。
class TgContact {
  const TgContact({
    this.userId = 0,
    this.phoneNumber = '',
    this.firstName = '',
    this.lastName = '',
    this.vcard = '',
  });

  final int userId;
  final String phoneNumber;
  final String firstName;
  final String lastName;
  final String vcard;

  factory TgContact.fromRaw(dynamic raw) {
    if (raw is! Map) return const TgContact();
    final uidRaw = raw['user_id'];
    final uid = uidRaw is num
        ? uidRaw.toInt()
        : int.tryParse('${uidRaw ?? ''}') ?? 0;
    return TgContact(
      userId: uid > 0 ? uid : 0,
      phoneNumber: ((raw['phone_number'] as String?) ?? '').trim(),
      firstName: ((raw['first_name'] as String?) ?? '').trim(),
      lastName: ((raw['last_name'] as String?) ?? '').trim(),
      vcard: ((raw['vcard'] as String?) ?? '').trim(),
    );
  }

  String get displayName => '$firstName $lastName'.trim();

  /// 名片主标题：优先姓名，没有姓名时退回手机号，仍为空返回空串。
  String get displayLabel {
    final name = displayName;
    if (name.isNotEmpty) return name;
    return phoneNumber.trim();
  }

  /// 复制或回复预览使用的完整文字。
  String get copyText {
    final name = displayName;
    final phone = phoneNumber.trim();
    if (name.isNotEmpty && phone.isNotEmpty) return '$name\n$phone';
    if (name.isNotEmpty) return name;
    if (phone.isNotEmpty) return phone;
    return '[联系人]';
  }
}

/// 消息内联键盘按钮的点击类型。
enum TgInlineButtonKind {
  url,
  callback,
  callbackWithPassword,
  callbackGame,
  user,
  copyText,
  switchInline,
  disabled,
  unsupported,
}

/// 一条消息下方内联键盘里的按钮。
class TgInlineButton {
  const TgInlineButton({
    required this.text,
    required this.kind,
    this.url = '',
    this.data = '',
    this.userId = 0,
    this.gameShortName = '',
    this.query = '',
    this.copyText = '',
  });

  final String text;
  final TgInlineButtonKind kind;
  final String url;

  /// TDLib JSON 中 bytes 字段的 base64 原样值，调用 callback 时直接回传。
  final String data;
  final int userId;
  final String gameShortName;
  final String query;
  final String copyText;

  bool get opensUrl => kind == TgInlineButtonKind.url && url.trim().isNotEmpty;

  bool get isCallback =>
      kind == TgInlineButtonKind.callback ||
      kind == TgInlineButtonKind.callbackWithPassword ||
      kind == TgInlineButtonKind.callbackGame;

  bool get isInteractive => kind != TgInlineButtonKind.disabled;
}

/// 机器人通过 `message.reply_markup` 下发的内联键盘，按行保存。
List<List<TgInlineButton>> parseInlineKeyboardReplyMarkup(dynamic raw) {
  if (raw is! Map) return const [];
  if (raw['@type'] != 'replyMarkupInlineKeyboard') return const [];
  final rowsRaw = raw['rows'];
  if (rowsRaw is! List) return const [];
  final rows = <List<TgInlineButton>>[];
  for (final rowRaw in rowsRaw) {
    if (rowRaw is! List) continue;
    final row = <TgInlineButton>[];
    for (final item in rowRaw) {
      if (item is! Map) continue;
      final text = ((item['text'] as String?) ?? '').trim();
      if (text.isEmpty) continue;
      final typeRaw = item['type'];
      final type = typeRaw is Map ? typeRaw : const <dynamic, dynamic>{};
      final typeName = (type['@type'] as String?) ?? '';
      var kind = TgInlineButtonKind.unsupported;
      var url = '';
      var data = '';
      var userId = 0;
      var gameShortName = '';
      var query = '';
      var copyText = '';
      switch (typeName) {
        case 'inlineKeyboardButtonTypeUrl':
        case 'inlineKeyboardButtonTypeLoginUrl':
        case 'inlineKeyboardButtonTypeWebApp':
          kind = TgInlineButtonKind.url;
          url = ((type['url'] as String?) ?? '').trim();
          if (url.isEmpty) kind = TgInlineButtonKind.unsupported;
          break;
        case 'inlineKeyboardButtonTypeCallback':
          kind = TgInlineButtonKind.callback;
          data = (type['data'] as String?) ?? '';
          break;
        case 'inlineKeyboardButtonTypeCallbackWithPassword':
          kind = TgInlineButtonKind.callbackWithPassword;
          data = (type['data'] as String?) ?? '';
          break;
        case 'inlineKeyboardButtonTypeCallbackGame':
          kind = TgInlineButtonKind.callbackGame;
          gameShortName = ((type['game_short_name'] as String?) ?? '').trim();
          break;
        case 'inlineKeyboardButtonTypeUser':
          final rawUid = type['user_id'];
          userId = rawUid is num
              ? rawUid.toInt()
              : int.tryParse('${rawUid ?? ''}') ?? 0;
          kind = userId > 0
              ? TgInlineButtonKind.user
              : TgInlineButtonKind.unsupported;
          break;
        case 'inlineKeyboardButtonTypeCopyText':
          kind = TgInlineButtonKind.copyText;
          copyText = ((type['text'] as String?) ?? '').trim();
          if (copyText.isEmpty) copyText = text;
          break;
        case 'inlineKeyboardButtonTypeSwitchInline':
          kind = TgInlineButtonKind.switchInline;
          query = ((type['query'] as String?) ?? '').trim();
          break;
        case 'inlineKeyboardButtonTypeDisabled':
          kind = TgInlineButtonKind.disabled;
          break;
      }
      row.add(
        TgInlineButton(
          text: text,
          kind: kind,
          url: url,
          data: data,
          userId: userId,
          gameShortName: gameShortName,
          query: query,
          copyText: copyText,
        ),
      );
    }
    if (row.isNotEmpty) rows.add(row);
  }
  return rows;
}

/// `getCallbackQueryAnswer` 的轻量响应。
class TgCallbackAnswer {
  const TgCallbackAnswer({
    this.text = '',
    this.showAlert = false,
    this.url = '',
  });

  final String text;
  final bool showAlert;
  final String url;

  factory TgCallbackAnswer.fromRaw(Map<String, dynamic> raw) {
    return TgCallbackAnswer(
      text: ((raw['text'] as String?) ?? '').trim(),
      showAlert: raw['show_alert'] == true,
      url: ((raw['url'] as String?) ?? '').trim(),
    );
  }
}

/// 生成 `getCallbackQueryAnswer` 所需的 `CallbackQueryPayload`。
Map<String, dynamic> callbackQueryPayloadFor(
  TgInlineButton button, {
  String password = '',
}) {
  if (button.kind == TgInlineButtonKind.callbackGame) {
    return {
      '@type': 'callbackQueryPayloadGame',
      'game_short_name': button.gameShortName,
    };
  }
  if (button.kind == TgInlineButtonKind.callbackWithPassword) {
    return {
      '@type': 'callbackQueryPayloadDataWithPassword',
      'password': password,
      'data': button.data,
    };
  }
  return {'@type': 'callbackQueryPayloadData', 'data': button.data};
}

/// 单条消息上的表情回应汇总。
class TgReaction {
  const TgReaction({
    required this.emoji,
    required this.count,
    this.chosen = false,
  });

  final String emoji;
  final int count;

  /// 是否是当前账号选择的回应。
  final bool chosen;

  static TgReaction? fromRaw(dynamic raw) {
    if (raw is! Map) return null;
    final rawEmoji = raw['emoji'];
    final emoji = (rawEmoji is String ? rawEmoji : '${rawEmoji ?? ''}').trim();
    if (emoji.isEmpty) return null;
    final count = raw['count'] is num
        ? (raw['count'] as num).toInt()
        : int.tryParse('${raw['count'] ?? ''}') ?? 0;
    return TgReaction(
      emoji: emoji,
      count: count > 0 ? count : 1,
      chosen: raw['chosen'] == true,
    );
  }

  static List<TgReaction> listFromRaw(dynamic raw) {
    if (raw is! List) return const [];
    final out = <TgReaction>[];
    for (final item in raw) {
      final r = TgReaction.fromRaw(item);
      if (r != null) out.add(r);
    }
    return out;
  }
}

/// 投票中的一个选项。
class TgPollOption {
  const TgPollOption({
    required this.text,
    this.optionValue = '',
    this.voterCount = 0,
    this.votePercentage = 0,
    this.isChosen = false,
    this.isCorrect = false,
  });

  final String text;

  /// Telegram 的选项标识（base64），发送投票时原样回传。
  final String optionValue;
  final int voterCount;
  final int votePercentage;
  final bool isChosen;
  final bool isCorrect;
}

/// 投票与测验消息。
class TgPoll {
  const TgPoll({
    required this.question,
    required this.options,
    this.totalVoterCount = 0,
    this.isClosed = false,
    this.isAnonymous = true,
    this.isQuiz = false,
    this.allowsMultipleAnswers = false,
    this.correctOptionId = -1,
    this.explanation = '',
    this.openPeriod = 0,
    this.closeDate = 0,
  });

  final String question;
  final List<TgPollOption> options;
  final int totalVoterCount;
  final bool isClosed;
  final bool isAnonymous;
  final bool isQuiz;
  final bool allowsMultipleAnswers;
  final int correctOptionId;
  final String explanation;
  final int openPeriod;
  final int closeDate;

  bool get alreadyVoted => options.any((o) => o.isChosen);
  List<String> get chosenOptionValues => options
      .where((o) => o.isChosen && o.optionValue.isNotEmpty)
      .map((o) => o.optionValue)
      .toList();

  /// 是否还能投票：未关闭，且是匿名可改票或从未投过。
  bool get canVote => !isClosed && options.isNotEmpty;
}

TgPoll? parseTgPoll(Map<String, dynamic>? content) {
  if (content == null || content['@type'] != 'messagePoll') return null;
  final question = parseFormattedText(content['question']).text.trim();
  final rawOptions = content['options'];
  final options = <TgPollOption>[];
  if (rawOptions is List) {
    for (final raw in rawOptions) {
      if (raw is! Map) continue;
      final text = parseFormattedText(raw['text']).text.trim();
      final value = (raw['option'] as String?) ?? '';
      if (text.isEmpty && value.isEmpty) continue;
      options.add(
        TgPollOption(
          text: text,
          optionValue: value,
          voterCount: (raw['voter_count'] is num)
              ? (raw['voter_count'] as num).toInt()
              : 0,
          votePercentage: (raw['vote_percentage'] is num)
              ? (raw['vote_percentage'] as num).toInt()
              : 0,
          isChosen: raw['is_chosen'] == true,
          isCorrect: raw['is_correct'] == true,
        ),
      );
    }
  }
  final type = content['type'];
  var isQuiz = false;
  var allowsMultiple = false;
  var correctOptionId = -1;
  var explanation = '';
  if (type is Map) {
    isQuiz = type['@type'] == 'pollTypeQuiz';
    allowsMultiple = type['allow_multiple_answers'] == true;
    if (type['correct_option_id'] is num) {
      correctOptionId = (type['correct_option_id'] as num).toInt();
    }
    explanation = parseFormattedText(type['explanation']).text.trim();
  }
  return TgPoll(
    question: question,
    options: options,
    totalVoterCount: (content['total_voter_count'] is num)
        ? (content['total_voter_count'] as num).toInt()
        : 0,
    isClosed: content['is_closed'] == true,
    isAnonymous: content['is_anonymous'] != false,
    isQuiz: isQuiz,
    allowsMultipleAnswers: allowsMultiple,
    correctOptionId: correctOptionId,
    explanation: explanation,
    openPeriod: (content['open_period'] is num)
        ? (content['open_period'] as num).toInt()
        : 0,
    closeDate: (content['close_date'] is num)
        ? (content['close_date'] as num).toInt()
        : 0,
  );
}

class TgMessage {
  TgMessage({
    required this.id,
    required this.chatId,
    required this.isOutgoing,
    required this.date,
    required this.text,
    this.contact,
    this.poll,
    this.isLocation = false,
    this.latitude = 0,
    this.longitude = 0,
    this.isVenue = false,
    this.venueTitle = '',
    this.venueAddress = '',
    this.inlineKeyboard = const [],
    this.caption = '',
    this.textLinks = const [],
    this.captionLinks = const [],
    this.webPageUrl = '',
    this.webPageDisplayUrl = '',
    this.webPageTitle = '',
    this.webPageDescription = '',
    this.webPageSiteName = '',
    this.isPhoto = false,
    this.photoFileId = 0,
    this.photoPath = '',
    this.isDocument = false,
    this.docFileId = 0,
    this.docName = '',
    this.docSize = 0,
    this.docPath = '',
    this.isVoice = false,
    this.voiceFileId = 0,
    this.voiceDuration = 0,
    this.voiceSize = 0,
    this.voicePath = '',
    this.speechRecognitionPending = false,
    this.speechRecognitionText = '',
    this.speechRecognitionError = '',
    this.isAudio = false,
    this.audioFileId = 0,
    this.audioTitle = '',
    this.audioPerformer = '',
    this.audioFileName = '',
    this.audioDuration = 0,
    this.audioSize = 0,
    this.audioPath = '',
    this.isVideo = false,
    this.videoFileId = 0,
    this.videoName = '',
    this.videoSize = 0,
    this.videoDuration = 0,
    this.videoPath = '',
    this.videoThumbFileId = 0,
    this.videoThumbPath = '',
    this.senderUserId = 0,
    this.senderChatId = 0,
    this.authorSignature = '',
    this.isSticker = false,
    this.stickerFileId = 0,
    this.stickerEmoji = '',
    this.stickerPath = '',
    this.pending = false,
    this.failed = false,
    this.replyToMessageId = 0,
    this.replyQuoteText = '',
    this.replyPreviewText = '',
    this.replyOriginUserId = 0,
    this.replyOriginChatId = 0,
    this.replyOriginHiddenName = '',
    this.replyOriginSignature = '',
    this.editDate = 0,
    this.isPinned = false,
    this.mediaAlbumId = 0,
    this.isCall = false,
    this.callUniqueId = 0,
    this.callDuration = 0,
    this.callIsVideo = false,
    this.callDiscardReason = '',
    this.reactions = const [],
  });

  int id;
  int chatId;
  bool isOutgoing;
  int date;
  String text;
  bool pending;
  bool failed;

  /// TDLib 原始消息 JSON，用于本地缓存落盘后原样恢复。
  Map<String, dynamic>? rawSource;

  /// 消息表情回应汇总；按次数从高到低展示。
  List<TgReaction> reactions;
  bool get hasReactions => reactions.isNotEmpty;

  /// 用服务端下发的 updateMessageReactions 刷新回应列表。
  void applyReactions(dynamic raw) {
    reactions = TgReaction.listFromRaw(raw);
  }

  /// 当前账号是否已经选中了该表情。
  bool hasChosenReaction(String emoji) =>
      reactions.any((r) => r.chosen && r.emoji == emoji);

  /// 联系人名片消息字段；非名片消息为 null。
  TgContact? contact;
  bool get isContact => contact != null;

  /// 投票 / 测验消息字段；非投票消息为 null。
  TgPoll? poll;
  bool get isPoll => poll != null;

  /// 位置与地点消息字段。
  bool isLocation;
  bool isVenue;
  double latitude;
  double longitude;
  String venueTitle;
  String venueAddress;
  bool get isAnyLocation => isLocation || isVenue;

  /// 消息下方机器人内联键盘，按行保存；没有键盘时为空。
  List<List<TgInlineButton>> inlineKeyboard;
  bool get hasInlineKeyboard => inlineKeyboard.isNotEmpty;

  /// 从 TDLib `reply_markup` 更新内联键盘；为空表示键盘已移除。
  void applyReplyMarkup(dynamic raw) {
    inlineKeyboard = parseInlineKeyboardReplyMarkup(raw);
  }

  /// 回复的目标消息 id；0 表示不是回复消息。
  int replyToMessageId;

  /// TDLib `reply_to.quote` 中用户主动引用的原消息片段。
  String replyQuoteText;

  /// TDLib `reply_to.content` 随消息下发的原消息内容预览；老版本未提供时为空。
  String replyPreviewText;

  /// 回复目标发送者的用户 id，来自 `reply_to.origin`；不在当前已加载消息里时也能显示作者。
  int replyOriginUserId;

  /// 回复目标发送者的会话 id，来自 `reply_to.origin` 的会话或频道来源。
  int replyOriginChatId;

  /// `messageOriginHiddenUser` 携带的隐藏发送者名称。
  String replyOriginHiddenName;

  /// 会话或频道来源的署名。
  String replyOriginSignature;

  /// 回复引用优先使用的 TDLib 内嵌原消息预览。
  String get embeddedReplyPreview {
    final quote = replyQuoteText.trim();
    if (quote.isNotEmpty) return quote;
    return replyPreviewText.trim();
  }

  /// 回复引用的最终展示文字：优先 TDLib 内嵌原消息，其次当前已加载的消息。
  String replyPreviewFor(TgMessage? loadedReply) {
    final embedded = embeddedReplyPreview;
    if (embedded.isNotEmpty) return embedded;
    if (loadedReply != null) return loadedReply.actionPreview;
    return '原消息';
  }

  /// 最后编辑时间（Unix 秒）；0 表示未编辑。
  int editDate;

  /// 是否已置顶。
  bool isPinned;

  /// 相册分组 id：Telegram 把同一组多图 / 多视频拆成多条 message，
  /// 共享同一个非 0 的 media_album_id；0 表示普通单条消息。
  int mediaAlbumId;

  /// messageCall：通话记录，来自 TDLib `messageCall` 与 `callDiscardReason`。
  bool isCall;
  int callUniqueId;
  int callDuration;
  bool callIsVideo;
  String callDiscardReason;

  /// 未接来电：对方来电但未接通，或本次呼叫被丢弃为 missed。
  bool get callMissed =>
      isCall && callDiscardReason == 'callDiscardReasonMissed';

  bool get callDeclined =>
      isCall && callDiscardReason == 'callDiscardReasonDeclined';

  String get callKindLabel => callIsVideo ? '视频通话' : '语音通话';

  /// 最近通话列表里的状态文案。
  String get callStatusLabel {
    if (!isCall) return '';
    if (callMissed) return '未接来电';
    if (callDeclined) return isOutgoing ? '对方已拒接' : '已拒接';
    if (callDuration > 0) return isOutgoing ? '已拨出' : '已接听';
    if (callDiscardReason == 'callDiscardReasonDisconnected') return '通话中断';
    if (callDiscardReason == 'callDiscardReasonHungUp') {
      return isOutgoing ? '已取消' : '未接来电';
    }
    return isOutgoing ? '未接通' : '未接来电';
  }

  String get callSummary => isCall ? '$callStatusLabel · $callKindLabel' : '';

  bool get isEdited => editDate > 0;

  /// 图片/文件消息的说明文字；文本消息等于正文
  String caption;

  /// 正文与说明文字里的可点击链接（来自 TDLib 文本实体）
  List<TextLink> textLinks;
  List<TextLink> captionLinks;

  /// 消息附带的链接预览（TDLib `link_preview` / 旧版 `web_page`）：频道帖子、网页分享等链接常藏在这里，
  /// 正文里不一定出现 URL，需要单独展示可点击入口。
  String webPageUrl;
  String webPageDisplayUrl;
  String webPageTitle;
  String webPageDescription;
  String webPageSiteName;

  bool get hasWebPage => webPageUrl.trim().isNotEmpty;

  String get webPageLabel {
    final display = webPageDisplayUrl.trim();
    if (display.isNotEmpty) return display;
    final title = webPageTitle.trim();
    if (title.isNotEmpty) return title;
    return webPageUrl.trim();
  }

  /// messagePhoto：是否带图片、最佳尺寸对应的 TDLib file_id、本地已下载路径
  bool isPhoto;
  int photoFileId;
  String photoPath;

  /// 图片下载状态（运行期，不来自 TDLib）
  bool photoLoading = false;
  String? photoError;

  /// messageDocument：是否带文件、TDLib file_id、文件名、大小（字节）、本地已下载路径
  bool isDocument;
  int docFileId;
  String docName;
  int docSize;
  String docPath;

  /// 文件下载状态（运行期，不来自 TDLib）
  bool docLoading = false;
  String? docError;

  /// messageVoiceNote：语音消息，TDLib file_id、时长（秒）、大小（字节）、本地路径
  bool isVoice;
  int voiceFileId;
  int voiceDuration;
  int voiceSize;
  String voicePath;

  /// 语音下载状态（运行期）
  bool voiceLoading = false;
  String? voiceError;

  /// 语音转文字状态，来自 TDLib `speech_recognition_result` 与本地请求状态。
  bool speechRecognitionPending;
  String speechRecognitionText;
  String speechRecognitionError;

  /// messageAudio：音乐/音频消息，TDLib file_id、标题、歌手、文件名、时长（秒）、大小、本地路径
  bool isAudio;
  int audioFileId;
  String audioTitle;
  String audioPerformer;
  String audioFileName;
  int audioDuration;
  int audioSize;
  String audioPath;

  /// 音频下载状态（运行期）
  bool audioLoading = false;
  String? audioError;

  /// 界面展示用的音频标题与副标题。
  String get audioLabel {
    final title = audioTitle.trim();
    if (title.isNotEmpty) return title;
    final name = audioFileName.trim();
    if (name.isNotEmpty) return name;
    return '未命名音频';
  }

  String get audioSubtitle {
    final performer = audioPerformer.trim();
    if (performer.isNotEmpty) return performer;
    final title = audioTitle.trim();
    final name = audioFileName.trim();
    return title.isNotEmpty && name.isNotEmpty && name != title ? name : '';
  }

  /// messageVideo：视频消息，TDLib file_id、文件名、大小、时长（秒）、本地路径
  bool isVideo;
  int videoFileId;
  String videoName;
  int videoSize;
  int videoDuration;
  String videoPath;

  /// messageVideo 的缩略图（TDLib video.thumbnail.file）与本地路径
  int videoThumbFileId;
  String videoThumbPath;

  /// 视频下载状态（运行期）
  bool videoLoading = false;
  String? videoError;

  /// 边下边播运行期字段：TDLib 本地路径（下载中也可能已可读）、
  /// 已落盘前缀大小、文件总大小。
  String videoLocalPath = '';
  int videoDownloadedBytes = 0;
  int videoTotalBytes = 0;

  /// 视频缩略图下载状态（运行期）
  bool videoThumbLoading = false;
  bool videoThumbRequested = false;

  /// 消息发送者：群组里用于显示发言人昵称与头像。
  /// sender_id 为 messageSenderUser 时写 senderUserId，
  /// 为 messageSenderChat（匿名管理员/频道身份）时写 senderChatId。
  int senderUserId;
  int senderChatId;
  String authorSignature;

  /// 是否有可用于群聊发言人展示的身份信息
  bool get hasSenderIdentity =>
      senderUserId > 0 || senderChatId > 0 || authorSignature.isNotEmpty;

  /// messageSticker：贴纸，缩略图（或贴纸本体）的 TDLib file_id、emoji、本地图片路径
  bool isSticker;
  int stickerFileId;
  String stickerEmoji;
  String stickerPath;

  /// 贴纸缩略图下载状态（运行期）
  bool stickerLoading = false;
  String? stickerError;

  /// 可以送去翻译的文本（图片/文件/语音/视频消息用说明文字，避免把“[图片]”“[语音]”等占位也翻一遍；贴纸与联系人名片不翻译）
  String get translatableText =>
      (isPhoto ||
          isDocument ||
          isVoice ||
          isAudio ||
          isVideo ||
          isContact ||
          isPoll ||
          isAnyLocation ||
          isCall)
      ? caption
      : text;

  /// 是否支持直接编辑正文：仅自己发送的普通文本消息。
  bool get canEditText =>
      isOutgoing &&
      !isPhoto &&
      !isDocument &&
      !isVoice &&
      !isAudio &&
      !isVideo &&
      !isSticker &&
      !isContact &&
      !isPoll &&
      !isAnyLocation &&
      !isCall &&
      text.trim().isNotEmpty;

  /// 消息菜单与回复引用里使用的简短预览。
  String get actionPreview {
    final body = translatableText.trim();
    if (body.isNotEmpty) return body;
    if (isCall) return '[通话] $callStatusLabel';
    if (isContact) return contact!.copyText;
    if (isPoll) {
      final q = poll?.question.trim() ?? '';
      return q.isEmpty ? '[投票]' : '[投票] $q';
    }
    if (isVenue) {
      final title = venueTitle.trim();
      return title.isEmpty ? '[地点]' : '[地点] $title';
    }
    if (isLocation) return '[位置]';
    if (isPhoto) return '[图片]';
    if (isVideo) return '[视频]';
    if (isVoice) return '[语音]';
    if (isAudio) return '[音频] ${audioLabel}';
    if (isDocument) return '[文件]';
    if (isSticker) return '[贴纸]';
    return '[消息]';
  }

  /// 从消息内容读取 TDLib `link_preview`（兼容旧 `web_page`）链接预览字段；没有预览时清空旧值。
  void applyWebPageFromContent(Map<String, dynamic>? content) {
    final raw = linkPreviewFromContent(content);
    if (raw == null) {
      webPageUrl = '';
      webPageDisplayUrl = '';
      webPageTitle = '';
      webPageDescription = '';
      webPageSiteName = '';
      return;
    }
    webPageUrl = ((raw['url'] as String?) ?? '').trim();
    webPageDisplayUrl = ((raw['display_url'] as String?) ?? '').trim();
    webPageTitle = linkPreviewText(raw['title']);
    webPageDescription = linkPreviewText(raw['description']);
    webPageSiteName = ((raw['site_name'] as String?) ?? '').trim();
  }

  /// 消息内容被编辑时同步正文、说明文字、链接实体与链接预览。
  void updateFromContent(Map<String, dynamic> content) {
    text = messageTextFromContent(content);
    applyWebPageFromContent(content);
    final pollUpdate = parseTgPoll(content);
    if (pollUpdate != null) poll = pollUpdate;
    final contentType = content['@type'] as String? ?? '';
    if (contentType == 'messageLocation' || contentType == 'messageVenue') {
      isLocation = contentType == 'messageLocation';
      isVenue = contentType == 'messageVenue';
      Map<dynamic, dynamic>? loc;
      if (isVenue) {
        final venue = content['venue'];
        if (venue is Map) {
          venueTitle = ((venue['title'] as String?) ?? '').trim();
          venueAddress = ((venue['address'] as String?) ?? '').trim();
          final l = venue['location'];
          if (l is Map) loc = l;
        }
      } else {
        final l = content['location'];
        if (l is Map) loc = l;
      }
      final lat = loc?['latitude'];
      final lon = loc?['longitude'];
      if (lat is num) latitude = lat.toDouble();
      if (lon is num) longitude = lon.toDouble();
    }
    if (content['@type'] == 'messageText') {
      final formatted = parseFormattedText(content['text']);
      caption = formatted.text;
      textLinks = formatted.links;
      captionLinks = formatted.links;
    } else {
      final formatted = parseFormattedText(content['caption']);
      caption = formatted.text;
      captionLinks = formatted.links;
    }
    if (content['@type'] == 'messageVideo') {
      final vd = content['video'];
      if (vd is Map) {
        final duration = vd['duration'];
        if (duration is num && duration > 0) videoDuration = duration.toInt();
        final name = (vd['file_name'] as String?)?.trim() ?? '';
        if (name.isNotEmpty) videoName = name;
        final videoFile = vd['video'];
        if (videoFile is Map) {
          final size = _fileSize(videoFile);
          if (size > 0) videoSize = size;
          final local = videoFile['local'];
          final localPath = local is Map
              ? ((local['path'] as String?) ?? '').trim()
              : '';
          if (videoPath.isEmpty &&
              local is Map &&
              local['is_downloading_completed'] == true &&
              localPath.isNotEmpty) {
            videoPath = localPath;
          }
        }
      }
    } else if (content['@type'] == 'messageVoiceNote') {
      final vn = content['voice_note'];
      if (vn is Map) {
        final duration = vn['duration'];
        if (duration is num && duration > 0) {
          voiceDuration = duration.toInt();
        }
        _applySpeechRecognition(vn);
        final voiceFile = vn['voice'];
        if (voiceFile is Map) {
          final size = _fileSize(voiceFile);
          if (size > 0) voiceSize = size;
          final local = voiceFile['local'];
          final localPath = local is Map
              ? ((local['path'] as String?) ?? '').trim()
              : '';
          if (voicePath.isEmpty &&
              local is Map &&
              local['is_downloading_completed'] == true &&
              localPath.isNotEmpty) {
            voicePath = localPath;
          }
        }
      }
    } else if (content['@type'] == 'messageAudio') {
      final audio = content['audio'];
      if (audio is Map) {
        final duration = audio['duration'];
        if (duration is num && duration > 0) audioDuration = duration.toInt();
        final title = (audio['title'] as String?)?.trim() ?? '';
        if (title.isNotEmpty) audioTitle = title;
        final name = (audio['file_name'] as String?)?.trim() ?? '';
        if (name.isNotEmpty) audioFileName = name;
        final audioFile = audio['audio'];
        if (audioFile is Map) {
          final size = _fileSize(audioFile);
          if (size > 0) audioSize = size;
          final local = audioFile['local'];
          final localPath = local is Map
              ? ((local['path'] as String?) ?? '').trim()
              : '';
          if (audioPath.isEmpty &&
              local is Map &&
              local['is_downloading_completed'] == true &&
              localPath.isNotEmpty) {
            audioPath = localPath;
          }
        }
      }
    } else if (content['@type'] == 'messageCall') {
      final call = content['call'];
      if (call is Map) {
        isCall = true;
        callDuration = (call['duration'] is num)
            ? (call['duration'] as num).toInt()
            : 0;
        callIsVideo = call['is_video'] == true;
        final reason = call['discard_reason'];
        if (reason is Map) {
          callDiscardReason = (reason['@type'] as String?) ?? '';
        }
      }
    }
  }

  void _applySpeechRecognition(Map<dynamic, dynamic> voiceNote) {
    if (!voiceNote.containsKey('speech_recognition_result')) return;
    final speech = parseVoiceSpeechRecognition(voiceNote);
    speechRecognitionPending = speech.pending;
    speechRecognitionText = speech.text;
    speechRecognitionError = speech.error;
  }

  /// 界面侧翻译缓存（切换会话后随消息列表保留）
  String? translation;

  /// 译文坐标系里的可点击链接（含原软链锚文本还原后的范围）。
  List<TextLink> translationLinks = const [];
  String? translationError;
  bool translationLoading = false;
  bool revealed = false;

  factory TgMessage.fromRaw(Map<String, dynamic> raw) {
    final content = raw['content'] is Map
        ? Map<String, dynamic>.from(raw['content'] as Map)
        : null;
    final type = content?['@type'] as String? ?? '';
    final contact = type == 'messageContact'
        ? TgContact.fromRaw(content?['contact'])
        : null;
    final reactions = TgReaction.listFromRaw(raw['reactions']);
    var senderUserId = 0;
    var senderChatId = 0;
    final senderId = raw['sender_id'];
    if (senderId is Map) {
      if (senderId['@type'] == 'messageSenderUser') {
        senderUserId = (senderId['user_id'] is num)
            ? (senderId['user_id'] as num).toInt()
            : 0;
      } else if (senderId['@type'] == 'messageSenderChat') {
        senderChatId = (senderId['chat_id'] is num)
            ? (senderId['chat_id'] as num).toInt()
            : 0;
      }
    }
    final authorSignature = ((raw['author_signature'] as String?) ?? '').trim();
    var isPhoto = type == 'messagePhoto';
    var photoFileId = 0;
    var photoPath = '';
    var caption = '';
    var textLinks = const <TextLink>[];
    var captionLinks = const <TextLink>[];
    var webPageUrl = '';
    var webPageDisplayUrl = '';
    var webPageTitle = '';
    var webPageDescription = '';
    var webPageSiteName = '';
    if (content != null) {
      final wp = linkPreviewFromContent(content);
      if (wp != null) {
        webPageUrl = ((wp['url'] as String?) ?? '').trim();
        webPageDisplayUrl = ((wp['display_url'] as String?) ?? '').trim();
        webPageTitle = linkPreviewText(wp['title']);
        webPageDescription = linkPreviewText(wp['description']);
        webPageSiteName = ((wp['site_name'] as String?) ?? '').trim();
      }
    }
    if (type == 'messageText') {
      final formatted = parseFormattedText(content?['text']);
      caption = formatted.text;
      textLinks = formatted.links;
      captionLinks = formatted.links;
    } else if (content != null) {
      final formatted = parseFormattedText(content['caption']);
      caption = formatted.text;
      captionLinks = formatted.links;
    }
    if (isPhoto && content != null) {
      final photo = content['photo'];
      if (photo is Map && photo['sizes'] is List) {
        Map<String, dynamic>? best;
        var bestArea = -1;
        for (final s in photo['sizes'] as List) {
          if (s is! Map) continue;
          final f = s['photo'];
          if (f is! Map) continue;
          final w = (s['width'] is num) ? (s['width'] as num).toInt() : 0;
          final h = (s['height'] is num) ? (s['height'] as num).toInt() : 0;
          final area = w * h;
          if (area >= bestArea) {
            bestArea = area;
            best = Map<String, dynamic>.from(f);
          }
        }
        if (best != null) {
          photoFileId = (best['id'] is num) ? (best['id'] as num).toInt() : 0;
          final local = best['local'];
          if (local is Map && local['is_downloading_completed'] == true) {
            photoPath = (local['path'] as String?) ?? '';
          }
        }
      }
      if (photoFileId <= 0) isPhoto = false; // 没有可下载的文件信息就退化成文本占位
    }
    var isDocument = type == 'messageDocument';
    var docFileId = 0;
    var docName = '';
    var docSize = 0;
    var docPath = '';
    if (isDocument && content != null) {
      final doc = content['document'];
      if (doc is Map) {
        docName = (doc['file_name'] as String?) ?? '';
        final f = doc['document'];
        if (f is Map) {
          docFileId = (f['id'] is num) ? (f['id'] as num).toInt() : 0;
          if (f['size'] is num) {
            docSize = (f['size'] as num).toInt();
          } else if (f['expected_size'] is num) {
            docSize = (f['expected_size'] as num).toInt();
          }
          final local = f['local'];
          if (local is Map && local['is_downloading_completed'] == true) {
            docPath = (local['path'] as String?) ?? '';
          }
        }
      }
      if (docFileId <= 0) isDocument = false;
    }

    // ── 语音 messageVoiceNote ──
    var isVoice = type == 'messageVoiceNote';
    var voiceFileId = 0;
    var voiceDuration = 0;
    var voiceSize = 0;
    var voicePath = '';
    var speechRecognitionPending = false;
    var speechRecognitionText = '';
    var speechRecognitionError = '';
    if (isVoice && content != null) {
      final vn = content['voice_note'];
      if (vn is Map) {
        voiceDuration = (vn['duration'] is num)
            ? (vn['duration'] as num).toInt()
            : 0;
        final speech = parseVoiceSpeechRecognition(vn);
        speechRecognitionPending = speech.pending;
        speechRecognitionText = speech.text;
        speechRecognitionError = speech.error;
        final f = vn['voice'];
        if (f is Map) {
          voiceFileId = (f['id'] is num) ? (f['id'] as num).toInt() : 0;
          voiceSize = _fileSize(f);
          final local = f['local'];
          if (local is Map && local['is_downloading_completed'] == true) {
            voicePath = (local['path'] as String?) ?? '';
          }
        }
      }
      if (voiceFileId <= 0) isVoice = false;
    }

    // ── 音频 messageAudio ──
    var isAudio = type == 'messageAudio';
    var audioFileId = 0;
    var audioTitle = '';
    var audioPerformer = '';
    var audioFileName = '';
    var audioDuration = 0;
    var audioSize = 0;
    var audioPath = '';
    if (isAudio && content != null) {
      final au = content['audio'];
      if (au is Map) {
        audioTitle = ((au['title'] as String?) ?? '').trim();
        audioPerformer = ((au['performer'] as String?) ?? '').trim();
        audioFileName = ((au['file_name'] as String?) ?? '').trim();
        audioDuration = (au['duration'] is num)
            ? (au['duration'] as num).toInt()
            : 0;
        final f = au['audio'];
        if (f is Map) {
          audioFileId = (f['id'] is num) ? (f['id'] as num).toInt() : 0;
          audioSize = _fileSize(f);
          final local = f['local'];
          if (local is Map && local['is_downloading_completed'] == true) {
            audioPath = (local['path'] as String?) ?? '';
          }
        }
      }
      if (audioFileId <= 0) isAudio = false;
    }

    // ── 通话记录 messageCall ──
    var isCall = type == 'messageCall';
    var callUniqueId = 0;
    var callDuration = 0;
    var callIsVideo = false;
    var callDiscardReason = '';
    if (isCall && content != null) {
      final call = content['call'];
      if (call is Map) {
        final rawUnique = call['unique_id'];
        if (rawUnique is num) {
          callUniqueId = rawUnique.toInt();
        } else if (rawUnique is String) {
          callUniqueId = int.tryParse(rawUnique) ?? 0;
        }
        callDuration = (call['duration'] is num)
            ? (call['duration'] as num).toInt()
            : 0;
        callIsVideo = call['is_video'] == true;
        final reason = call['discard_reason'];
        if (reason is Map) {
          callDiscardReason = (reason['@type'] as String?) ?? '';
        }
      }
    }

    // ── 视频 messageVideo / 动图 messageAnimation ──
    // 动图本质也是 mp4 视频，统一按视频字段保存；收藏和网盘里才能下载并用系统播放器打开。
    final isAnimation = type == 'messageAnimation';
    var isVideo = type == 'messageVideo' || isAnimation;
    var videoFileId = 0;
    var videoName = '';
    var videoSize = 0;
    var videoDuration = 0;
    var videoPath = '';
    var videoThumbFileId = 0;
    var videoThumbPath = '';
    if (isVideo && content != null) {
      final vd = content[isAnimation ? 'animation' : 'video'];
      if (vd is Map) {
        videoName = (vd['file_name'] as String?) ?? '';
        videoDuration = (vd['duration'] is num)
            ? (vd['duration'] as num).toInt()
            : 0;
        final thumb = vd['thumbnail'];
        if (thumb is Map && thumb['file'] is Map) {
          final tf = thumb['file'] as Map;
          videoThumbFileId = (tf['id'] is num) ? (tf['id'] as num).toInt() : 0;
          final local = tf['local'];
          if (local is Map && local['is_downloading_completed'] == true) {
            videoThumbPath = (local['path'] as String?) ?? '';
          }
        }
        final f = vd[isAnimation ? 'animation' : 'video'];
        if (f is Map) {
          videoFileId = (f['id'] is num) ? (f['id'] as num).toInt() : 0;
          videoSize = _fileSize(f);
          final local = f['local'];
          if (local is Map && local['is_downloading_completed'] == true) {
            videoPath = (local['path'] as String?) ?? '';
          }
        }
      }
      if (videoFileId <= 0) isVideo = false;
    }

    // ── 贴纸 messageSticker ──
    var isSticker = type == 'messageSticker';
    var stickerFileId = 0;
    var stickerEmoji = '';
    var stickerPath = '';
    if (isSticker && content != null) {
      final st = content['sticker'];
      if (st is Map) {
        stickerEmoji = (st['emoji'] as String?) ?? '';
        final thumb = st['thumbnail'];
        Map<String, dynamic>? tf;
        if (thumb is Map && thumb['file'] is Map) {
          tf = Map<String, dynamic>.from(thumb['file'] as Map);
        } else if (st['sticker'] is Map) {
          tf = Map<String, dynamic>.from(st['sticker'] as Map);
        }
        if (tf != null) {
          stickerFileId = (tf['id'] is num) ? (tf['id'] as num).toInt() : 0;
          final local = tf['local'];
          if (local is Map && local['is_downloading_completed'] == true) {
            stickerPath = (local['path'] as String?) ?? '';
          }
        }
      }
      if (stickerFileId <= 0) isSticker = false;
    }

    TgPoll? poll;
    var isLocation = type == 'messageLocation';
    var isVenue = type == 'messageVenue';
    var latitude = 0.0;
    var longitude = 0.0;
    var venueTitle = '';
    var venueAddress = '';
    if (type == 'messagePoll' && content != null) {
      poll = parseTgPoll(content);
    }
    if ((isLocation || isVenue) && content != null) {
      Map<dynamic, dynamic>? loc;
      if (isVenue) {
        final venue = content['venue'];
        if (venue is Map) {
          venueTitle = ((venue['title'] as String?) ?? '').trim();
          venueAddress = ((venue['address'] as String?) ?? '').trim();
          final l = venue['location'];
          if (l is Map) loc = l;
        }
      } else {
        final l = content['location'];
        if (l is Map) loc = l;
      }
      final lat = loc?['latitude'];
      final lon = loc?['longitude'];
      if (lat is num) latitude = lat.toDouble();
      if (lon is num) longitude = lon.toDouble();
    }

    var replyToMessageId = 0;
    var replyQuoteText = '';
    var replyPreviewText = '';
    var replyOriginUserId = 0;
    var replyOriginChatId = 0;
    var replyOriginHiddenName = '';
    var replyOriginSignature = '';
    final replyTo = raw['reply_to'];
    if (replyTo is Map && replyTo['@type'] == 'messageReplyToMessage') {
      replyToMessageId = (replyTo['message_id'] is num)
          ? (replyTo['message_id'] as num).toInt()
          : 0;
      final quote = replyTo['quote'];
      if (quote is Map) {
        replyQuoteText = parseFormattedText(quote['text']).text.trim();
      }
      final replyContent = replyTo['content'];
      if (replyContent is Map) {
        replyPreviewText = messageTextFromContent(
          Map<String, dynamic>.from(replyContent),
        ).trim();
      }
      final origin = replyTo['origin'];
      if (origin is Map) {
        final originType = origin['@type'] as String? ?? '';
        if (originType == 'messageOriginUser' ||
            originType == 'messageOriginChat' ||
            originType == 'messageOriginChannel') {
          if (originType == 'messageOriginUser') {
            replyOriginUserId = (origin['sender_user_id'] is num)
                ? (origin['sender_user_id'] as num).toInt()
                : 0;
          } else {
            final id = originType == 'messageOriginChat'
                ? origin['sender_chat_id']
                : origin['chat_id'];
            replyOriginChatId = (id is num) ? id.toInt() : 0;
          }
          replyOriginSignature = ((origin['author_signature'] as String?) ?? '')
              .trim();
        } else if (originType == 'messageOriginHiddenUser') {
          replyOriginHiddenName = ((origin['sender_name'] as String?) ?? '')
              .trim();
        }
      }
    }

    final inlineKeyboard = parseInlineKeyboardReplyMarkup(raw['reply_markup']);

    final message = TgMessage(
      id: (raw['id'] is num) ? (raw['id'] as num).toInt() : 0,
      chatId: (raw['chat_id'] is num) ? (raw['chat_id'] as num).toInt() : 0,
      isOutgoing: raw['is_outgoing'] == true,
      date: (raw['date'] is num) ? (raw['date'] as num).toInt() : 0,
      text: messageTextFromContent(content),
      contact: contact,
      poll: poll,
      isLocation: isLocation,
      latitude: latitude,
      longitude: longitude,
      isVenue: isVenue,
      venueTitle: venueTitle,
      venueAddress: venueAddress,
      inlineKeyboard: inlineKeyboard,
      reactions: reactions,
      caption: caption,
      textLinks: textLinks,
      captionLinks: captionLinks,
      webPageUrl: webPageUrl,
      webPageDisplayUrl: webPageDisplayUrl,
      webPageTitle: webPageTitle,
      webPageDescription: webPageDescription,
      webPageSiteName: webPageSiteName,
      isPhoto: isPhoto,
      photoFileId: photoFileId,
      photoPath: photoPath,
      isDocument: isDocument,
      docFileId: docFileId,
      docName: docName,
      docSize: docSize,
      docPath: docPath,
      isVoice: isVoice,
      voiceFileId: voiceFileId,
      voiceDuration: voiceDuration,
      voiceSize: voiceSize,
      voicePath: voicePath,
      speechRecognitionPending: speechRecognitionPending,
      speechRecognitionText: speechRecognitionText,
      speechRecognitionError: speechRecognitionError,
      isAudio: isAudio,
      audioFileId: audioFileId,
      audioTitle: audioTitle,
      audioPerformer: audioPerformer,
      audioFileName: audioFileName,
      audioDuration: audioDuration,
      audioSize: audioSize,
      audioPath: audioPath,
      isVideo: isVideo,
      videoFileId: videoFileId,
      videoName: videoName,
      videoSize: videoSize,
      videoDuration: videoDuration,
      videoPath: videoPath,
      videoThumbFileId: videoThumbFileId,
      videoThumbPath: videoThumbPath,
      senderUserId: senderUserId,
      senderChatId: senderChatId,
      authorSignature: authorSignature,
      isSticker: isSticker,
      stickerFileId: stickerFileId,
      stickerEmoji: stickerEmoji,
      stickerPath: stickerPath,
      pending: raw['sending_state'] != null,
      failed:
          raw['sending_state'] is Map &&
          (raw['sending_state'] as Map)['@type'] == 'messageSendingStateFailed',
      replyToMessageId: replyToMessageId,
      replyQuoteText: replyQuoteText,
      replyPreviewText: replyPreviewText,
      replyOriginUserId: replyOriginUserId,
      replyOriginChatId: replyOriginChatId,
      replyOriginHiddenName: replyOriginHiddenName,
      replyOriginSignature: replyOriginSignature,
      editDate: (raw['edit_date'] is num)
          ? (raw['edit_date'] as num).toInt()
          : 0,
      isPinned: raw['is_pinned'] == true,
      mediaAlbumId: raw['media_album_id'] is num
          ? (raw['media_album_id'] as num).toInt()
          : int.tryParse('${raw['media_album_id'] ?? ''}') ?? 0,
      isCall: isCall,
      callUniqueId: callUniqueId,
      callDuration: callDuration,
      callIsVideo: callIsVideo,
      callDiscardReason: callDiscardReason,
    );
    message.rawSource = raw;
    return message;
  }
}

/// 语音识别结果：TDLib `speechRecognitionResult*` 的轻量映射。
class VoiceSpeechRecognition {
  const VoiceSpeechRecognition({
    this.pending = false,
    this.text = '',
    this.error = '',
  });

  final bool pending;
  final String text;
  final String error;
}

/// 解析 `voice_note.speech_recognition_result`。
VoiceSpeechRecognition parseVoiceSpeechRecognition(
  Map<dynamic, dynamic>? voiceNote,
) {
  if (voiceNote == null) return const VoiceSpeechRecognition();
  final result = voiceNote['speech_recognition_result'];
  if (result is! Map) return const VoiceSpeechRecognition();
  final type = result['@type'] as String? ?? '';
  if (type == 'speechRecognitionResultPending') {
    return VoiceSpeechRecognition(
      pending: true,
      text: ((result['partial_text'] as String?) ?? '').trim(),
    );
  }
  if (type == 'speechRecognitionResultText') {
    return VoiceSpeechRecognition(
      text: ((result['text'] as String?) ?? '').trim(),
    );
  }
  if (type == 'speechRecognitionResultError') {
    final error = result['error'];
    final message = error is Map ? ((error['message'] as String?) ?? '') : '';
    return VoiceSpeechRecognition(error: speechRecognitionErrorLabel(message));
  }
  return const VoiceSpeechRecognition();
}

/// 语音转文字错误的中文提示。
String speechRecognitionErrorLabel(String raw) {
  final text = raw.trim();
  final upper = text.toUpperCase();
  if (upper.contains('MSG_VOICE_TOO_LONG') || text.contains('too long')) {
    return '语音过长，无法转文字';
  }
  if (upper.contains('TOO_SHORT') || text.contains('too short')) {
    return '语音过短，无法转文字';
  }
  if (upper.contains('LIMIT') ||
      upper.contains('TRIAL') ||
      upper.contains('FREE') ||
      text.contains('not enough')) {
    return '语音转文字次数已用完，请稍后重试';
  }
  if (upper.contains('NOT_FOUND') ||
      upper.contains('FORBIDDEN') ||
      upper.contains('UNSUPPORTED')) {
    return '当前语音无法转文字';
  }
  return text.isEmpty ? '转文字失败，请稍后重试' : '转文字失败：$text';
}

/// 一页媒体搜索结果：跨会话聚合的消息 + 下一页游标。
class MediaSlice {
  MediaSlice({
    required this.messages,
    required this.nextOffset,
    required this.hasMore,
    this.total = 0,
  });

  final List<TgMessage> messages;
  final String nextOffset;
  final bool hasMore;

  /// 服务端返回的总条数；0 表示未提供。
  final int total;
}

/// 一页频道 Timeline：本页帖子 + 各频道下次继续加载的游标（from_message_id）+ 已确认没有更多帖子的频道。
class TimelineSlice {
  TimelineSlice({
    required this.posts,
    required this.cursors,
    required this.exhausted,
  });

  final List<TimelinePost> posts;
  final Map<int, int> cursors;
  final Set<int> exhausted;
}

/// 频道 Timeline 的一条帖子：消息 + 它所属的频道。
class TimelinePost {
  TimelinePost({
    required this.chatId,
    required this.chatTitle,
    required this.message,
  });

  final int chatId;
  final String chatTitle;
  final TgMessage message;
}

/// Timeline 已读位置按账号存进 config，格式为「chatId:messageId,chatId:messageId」。
String timelineReadStorageKey(String accountKey) => 'timeline_read_$accountKey';

Map<int, int> decodeTimelineReadPositions(String? raw) {
  final out = <int, int>{};
  if (raw == null || raw.trim().isEmpty) return out;
  for (final part in raw.split(',')) {
    final pair = part.split(':');
    if (pair.length != 2) continue;
    final chatId = int.tryParse(pair[0].trim());
    final messageId = int.tryParse(pair[1].trim());
    if (chatId != null && messageId != null && chatId != 0 && messageId > 0) {
      out[chatId] = messageId;
    }
  }
  return out;
}

String encodeTimelineReadPositions(Map<int, int> positions) {
  final keys = positions.keys.where((k) => (positions[k] ?? 0) > 0).toList()
    ..sort();
  return keys.map((k) => '$k:${positions[k]}').join(',');
}

bool timelinePostIsUnread(TimelinePost post, Map<int, int> read) =>
    post.message.id > (read[post.chatId] ?? 0);

/// 新帖子之后第一条已读帖子的下标；用于插入「上次看到这里」分隔线。
int? timelineReadDividerIndex(List<TimelinePost> posts, Map<int, int> read) {
  var sawUnread = false;
  for (var i = 0; i < posts.length; i++) {
    if (timelinePostIsUnread(posts[i], read)) {
      sawUnread = true;
    } else if (sawUnread) {
      return i;
    }
  }
  return null;
}

String messageTextFromContent(Map<String, dynamic>? content) {
  if (content == null) return '';
  final type = content['@type'] as String? ?? '';
  String cap() {
    final c = content['caption'];
    if (c is Map) {
      final t = c['text'];
      if (t is String) return t.trim();
    }
    return '';
  }

  switch (type) {
    case 'messageText':
      final t = content['text'];
      final body = t is Map ? ((t['text'] as String?) ?? '').trim() : '';
      if (body.isNotEmpty) return body;
      // 只有链接预览（频道帖子 / 网页分享）而没有正文时，用预览标题兜底，避免显示空消息。
      final wp = linkPreviewFromContent(content);
      if (wp != null) {
        final title = linkPreviewText(wp['title']);
        if (title.isNotEmpty) return title;
        final desc = linkPreviewText(wp['description']);
        if (desc.isNotEmpty) return desc;
        final display = ((wp['display_url'] as String?) ?? '').trim();
        if (display.isNotEmpty) return display;
        final url = ((wp['url'] as String?) ?? '').trim();
        if (url.isNotEmpty) return url;
      }
      return '';
    case 'messagePhoto':
      final c = cap();
      return c.isEmpty ? '[图片]' : '[图片] $c';
    case 'messageVideo':
      final c = cap();
      return c.isEmpty ? '[视频]' : '[视频] $c';
    case 'messageAnimation':
      final c = cap();
      return c.isEmpty ? '[动图]' : '[动图] $c';
    case 'messageSticker':
      return '[贴纸]';
    case 'messageVoiceNote':
      return '[语音]';
    case 'messageVideoNote':
      return '[视频消息]';
    case 'messageAudio':
      final c = cap();
      return c.isEmpty ? '[音频]' : '[音频] $c';
    case 'messageDocument':
      final c = cap();
      if (c.isNotEmpty) return '[文件] $c';
      final doc = content['document'];
      final name = (doc is Map)
          ? ((doc['file_name'] as String?) ?? '').trim()
          : '';
      return name.isEmpty ? '[文件]' : '[文件] $name';
    case 'messagePoll':
      final q = content['question'];
      final qt = (q is Map) ? ((q['text'] as String?) ?? '') : '';
      return '[投票] $qt'.trim();
    case 'messageLocation':
      return '[位置]';
    case 'messageVenue':
      final venue = content['venue'];
      final title = venue is Map
          ? ((venue['title'] as String?) ?? '').trim()
          : '';
      return title.isEmpty ? '[地点]' : '[地点] $title';
    case 'messageContact':
      final label = TgContact.fromRaw(content['contact']).displayLabel;
      return label.isEmpty ? '[联系人]' : '[联系人] $label';
    case 'messageCall':
      return '[通话]';
    case 'messagePinMessage':
      return '[置顶消息]';
    case 'messageAnimatedEmoji':
      return (content['emoji'] as String?) ?? '[表情]';
    case 'messageDice':
      return '[骰子]';
    case 'messageChatJoinByLink':
      return '通过链接加入群组';
    case 'messageChatJoinByRequest':
      return '通过申请加入群组';
    case 'messageChatAddMembers':
      return '有成员加入群组';
    case 'messageChatDeleteMember':
      return '有成员离开群组';
    case 'messageBasicGroupChatCreate':
    case 'messageSupergroupChatCreate':
      final groupTitle = ((content['title'] as String?) ?? '').trim();
      return groupTitle.isEmpty ? '创建了群组' : '创建群组「$groupTitle」';
    case 'messageChatChangeTitle':
      final changedTitle = ((content['title'] as String?) ?? '').trim();
      return changedTitle.isEmpty ? '修改了群组名称' : '群组名称改为「$changedTitle」';
    case 'messageChatChangePhoto':
      return '修改了群组头像';
    case 'messageChatDeletePhoto':
      return '删除了群组头像';
    case 'messageChatOwnerLeft':
      return '群主退出了群组';
    case 'messageChatOwnerChanged':
      return '群主已变更';
    case 'messageChatHasProtectedContentToggled':
      return content['has_protected_content'] == true
          ? '开启了聊天内容保护'
          : '关闭了聊天内容保护';
    case 'messageChatHasProtectedContentDisableRequested':
      return '请求关闭聊天内容保护';
    case 'messageScreenshotTaken':
      return '截取了屏幕截图';
    case 'messageChatSetMessageAutoDeleteTime':
      final ttl = content['auto_delete_time'];
      return ttl is num && ttl > 0 ? '开启了自动删除消息' : '关闭了自动删除消息';
    case 'messageChatUpgradeTo':
      return '群组已升级为超级群组';
    case 'messageChatUpgradeFrom':
      return '群组由普通群升级而来';
    case 'messageChatSetTheme':
      return '修改了聊天主题';
    case 'messageChatSetBackground':
      return '修改了聊天背景';
    case 'messageChatBoost':
      return '提升了群组等级';
    case 'messageForumTopicCreated':
      final topicName = ((content['name'] as String?) ?? '').trim();
      return topicName.isEmpty ? '创建了话题' : '创建话题「$topicName」';
    case 'messageForumTopicEdited':
      final editedTopicName = ((content['name'] as String?) ?? '').trim();
      return editedTopicName.isEmpty ? '编辑了话题' : '话题改名为「$editedTopicName」';
    case 'messageForumTopicIsClosedToggled':
      return content['is_closed'] == true ? '关闭了话题' : '重新打开了话题';
    case 'messageForumTopicIsHiddenToggled':
      return content['is_hidden'] == true ? '隐藏了话题' : '显示了话题';
    case 'messageVideoChatScheduled':
      return '预约了视频聊天';
    case 'messageVideoChatStarted':
      return '开始了视频聊天';
    case 'messageVideoChatEnded':
      return '结束了视频聊天';
    case 'messageInviteVideoChatParticipants':
      return '邀请了成员加入视频聊天';
    case 'messageGroupCall':
      return '发起了群组通话';
    case 'messageExpiredPhoto':
      return '[图片已过期]';
    case 'messageExpiredVideo':
      return '[视频已过期]';
    case 'messageExpiredVideoNote':
      return '[视频消息已过期]';
    case 'messageExpiredVoiceNote':
      return '[语音已过期]';
    case 'messagePaidMedia':
      return '[付费媒体]';
    case 'messageStory':
      return '[动态]';
    case 'messageChecklist':
      return '[清单]';
    case 'messageCustomServiceAction':
      final customText = ((content['text'] as String?) ?? '').trim();
      return customText.isEmpty ? '[系统消息]' : customText;
    case 'messageGame':
      return '[游戏]';
    case 'messageInvoice':
      final invoiceTitle = ((content['title'] as String?) ?? '').trim();
      return invoiceTitle.isEmpty ? '[账单]' : '[账单] $invoiceTitle';
    case 'messageWidget':
      return '[小组件]';
    case 'messageStakeDice':
      return '[骰子]';
    default:
      if (type.startsWith('message') && type.length > 7) {
        return '[系统消息]';
      }
      return '[消息]';
  }
}

int _fileSize(Map<dynamic, dynamic> f) {
  if (f['size'] is num) return (f['size'] as num).toInt();
  if (f['expected_size'] is num) return (f['expected_size'] as num).toInt();
  return 0;
}

/// 语音/视频时长：秒 → `m:ss`
String formatDuration(int seconds) {
  if (seconds <= 0) return '0:00';
  final m = seconds ~/ 60;
  final s = (seconds % 60).toString().padLeft(2, '0');
  return '$m:$s';
}

String formatTimeHm(int unixSeconds) {
  if (unixSeconds <= 0) return '';
  final d = DateTime.fromMillisecondsSinceEpoch(unixSeconds * 1000);
  final hh = d.hour.toString().padLeft(2, '0');
  final mm = d.minute.toString().padLeft(2, '0');
  return '$hh:$mm';
}

String formatChatListTime(int unixSeconds) {
  if (unixSeconds <= 0) return '';
  final d = DateTime.fromMillisecondsSinceEpoch(unixSeconds * 1000);
  final now = DateTime.now();
  final sameDay =
      d.year == now.year && d.month == now.month && d.day == now.day;
  if (sameDay) return formatTimeHm(unixSeconds);
  final hh = d.hour.toString().padLeft(2, '0');
  final mm = d.minute.toString().padLeft(2, '0');
  return '${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} $hh:$mm';
}

/// 贴纸搜索结果：缩略图用于选择器展示，发送时回传文档编号与引用。
class TgStickerResult {
  const TgStickerResult({
    required this.id,
    required this.accessHash,
    required this.fileReference,
    required this.thumbFileId,
    this.emoji = '',
    this.mimeType = '',
    this.width = 0,
    this.height = 0,
  });

  final int id;
  final int accessHash;
  final String fileReference;
  final int thumbFileId;
  final String emoji;
  final String mimeType;
  final int width;
  final int height;

  factory TgStickerResult.fromJson(Map<String, dynamic> json) {
    int readInt(String key) =>
        json[key] is num ? (json[key] as num).toInt() : 0;
    return TgStickerResult(
      id: readInt('id'),
      accessHash: readInt('access_hash'),
      fileReference: (json['file_reference'] as String?) ?? '',
      thumbFileId: readInt('thumb_file_id'),
      emoji: (json['emoji'] as String?) ?? '',
      mimeType: (json['mime_type'] as String?) ?? '',
      width: readInt('width'),
      height: readInt('height'),
    );
  }
}
