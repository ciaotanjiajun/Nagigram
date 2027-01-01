/// Telegram 站内链接解析：t.me / telegram.me / tg:// 深链 → 频道、消息或邀请链接。
///
/// 只做纯字符串解析，不访问网络，便于单元测试与在 UI 层统一判定是否走应用内跳转。
class TelegramLinkTarget {
  const TelegramLinkTarget({
    this.username,
    this.chatId,
    this.messageId,
    this.inviteHash,
  });

  /// 公开用户名，例如 https://t.me/telegram 中的 telegram。
  final String? username;

  /// 私有频道或已知会话的数字 chat_id。
  final int? chatId;

  /// 帖子 / 消息 id；没有指定具体帖子时为空。
  final int? messageId;

  /// 邀请链接 hash，例如 https://t.me/+AbCdEf 中的 AbCdEf。
  final String? inviteHash;

  bool get isInviteLink => inviteHash != null && inviteHash!.isNotEmpty;
}

/// 应用内解析后的会话目标。
class TelegramLinkRoute {
  const TelegramLinkRoute({required this.chatId, this.messageId});

  final int chatId;
  final int? messageId;
}

/// 邀请链接预览信息：加入前用于确认，已加入时直接给出 chatId。
class TelegramInviteInfo {
  const TelegramInviteInfo({
    required this.chatId,
    required this.title,
    required this.memberCount,
    required this.isChannel,
    this.requiresApproval = false,
  });

  final int chatId;
  final String title;
  final int memberCount;
  final bool isChannel;

  /// 邀请链接开启管理员审批时，加入只会提交申请。
  final bool requiresApproval;
}

const Set<String> _telegramHosts = {
  't.me',
  'www.t.me',
  'telegram.me',
  'www.telegram.me',
  'telegram.dog',
  'www.telegram.dog',
};

final RegExp _usernamePattern = RegExp(r'^[A-Za-z][A-Za-z0-9_]{1,31}$');
final RegExp _invitePattern = RegExp(r'^[A-Za-z0-9_-]{4,128}$');

/// t.me 下不是频道 / 用户名的功能路径，交回系统浏览器处理。
const Set<String> _reservedPaths = {
  'share',
  'proxy',
  'socks',
  'login',
  'confirmphone',
  'addstickers',
  'addemoji',
  'addlist',
  'invoice',
  'bg',
  'boost',
};

int? _parsePositiveInt(String? raw) {
  final v = int.tryParse((raw ?? '').trim());
  if (v == null || v <= 0) return null;
  return v;
}

int? _parsePrivateChatId(String? raw) {
  final digits = (raw ?? '').trim();
  if (!RegExp(r'^\d{1,15}$').hasMatch(digits)) return null;
  return int.tryParse('-100$digits');
}

String? _validInvite(String? raw) {
  final hash = (raw ?? '').trim();
  if (!_invitePattern.hasMatch(hash)) return null;
  return hash;
}

String? _validUsername(String? raw) {
  final name = (raw ?? '').trim();
  if (name.startsWith('@')) {
    final stripped = name.substring(1);
    return _usernamePattern.hasMatch(stripped) ? stripped : null;
  }
  return _usernamePattern.hasMatch(name) ? name : null;
}

/// 解析电脑端登录二维码链接：`tg://login?token=...`、`tg:login?token=...`
/// 与 `https://t.me/login?token=...`。是登录链接时返回规范化的
/// `tg://login?token=...`，否则返回 null。
String? parseTelegramLoginLink(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  final uri = Uri.tryParse(text);
  if (uri == null) return null;
  final scheme = uri.scheme.toLowerCase();
  String action = '';
  if (scheme == 'tg') {
    action = uri.host.trim().toLowerCase();
    if (action.isEmpty) {
      for (final segment in uri.pathSegments) {
        if (segment.isNotEmpty) {
          action = segment.toLowerCase();
          break;
        }
      }
    }
  } else if (scheme == 'http' || scheme == 'https') {
    final host = uri.host.toLowerCase();
    if (!_telegramHosts.contains(host)) return null;
    for (final segment in uri.pathSegments) {
      if (segment.isNotEmpty) {
        action = segment.toLowerCase();
        break;
      }
    }
  } else {
    return null;
  }
  if (action != 'login') return null;
  String? token;
  for (final pair in uri.query.split('&')) {
    final index = pair.indexOf('=');
    if (index <= 0) continue;
    if (pair.substring(0, index) == 'token') {
      token = pair.substring(index + 1);
      break;
    }
  }
  if (token == null || token.isEmpty) return null;
  return 'tg://login?token=$token';
}

/// 解析 t.me、telegram.me 与 tg:// 链接；不是 Telegram 站内链接时返回 null。
TelegramLinkTarget? parseTelegramLinkTarget(String raw) {
  var text = raw.trim();
  if (text.isEmpty) return null;
  // 允许没有协议的 t.me/频道 这类写法，统一补上 https 后再解析。
  if (RegExp(
    r'^(?:www\.)?(?:t\.me|telegram\.me|telegram\.dog)/',
    caseSensitive: false,
  ).hasMatch(text)) {
    text = 'https://$text';
  }
  final uri = Uri.tryParse(text);
  if (uri == null) return null;
  final scheme = uri.scheme.toLowerCase();
  if (scheme == 'tg') return _parseTgScheme(uri);
  if (scheme != 'http' && scheme != 'https') return null;
  final host = uri.host.toLowerCase();
  if (!_telegramHosts.contains(host)) return null;
  return _parseTmePath(uri);
}

TelegramLinkTarget? _parseTmePath(Uri uri) {
  final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (segments.isEmpty) return null;
  var start = 0;
  // t.me/s/<username> 是频道网页预览路径，跳转时仍按频道处理。
  if (segments.length >= 2 && segments[0].toLowerCase() == 's') {
    start = 1;
  }
  final first = segments[start];

  if (first.startsWith('+')) {
    final hash = _validInvite(first.substring(1));
    return hash == null ? null : TelegramLinkTarget(inviteHash: hash);
  }
  if (first.toLowerCase() == 'joinchat' && segments.length > start + 1) {
    final hash = _validInvite(segments[start + 1]);
    return hash == null ? null : TelegramLinkTarget(inviteHash: hash);
  }
  if (first.toLowerCase() == 'c' && segments.length > start + 1) {
    final chatId = _parsePrivateChatId(segments[start + 1]);
    if (chatId == null) return null;
    final messageId = segments.length > start + 2
        ? _parsePositiveInt(segments[start + 2])
        : null;
    if (segments.length > start + 2 && messageId == null) return null;
    return TelegramLinkTarget(chatId: chatId, messageId: messageId);
  }
  if (_reservedPaths.contains(first.toLowerCase())) return null;

  final username = _validUsername(first);
  if (username == null) return null;
  int? messageId;
  if (segments.length > start + 1) {
    messageId = _parsePositiveInt(segments[start + 1]);
    if (messageId == null) return null;
  }
  return TelegramLinkTarget(username: username, messageId: messageId);
}

TelegramLinkTarget? _parseTgScheme(Uri uri) {
  // Telegram 官网「VIEW IN TELEGRAM」按钮给出的是省略双斜杠的 tg:resolve?domain=...，
  // 站内链接也可能写成 tg://resolve?...；两种形态都要按动作名解析。
  var action = uri.host.trim().toLowerCase();
  if (action.isEmpty) {
    for (final segment in uri.pathSegments) {
      if (segment.isNotEmpty) {
        action = segment.toLowerCase();
        break;
      }
    }
  }
  final query = uri.queryParameters;
  if (action == 'resolve') {
    final username = _validUsername(query['domain']);
    if (username == null) return null;
    final post = _parsePositiveInt(query['post'] ?? query['message_id']);
    return TelegramLinkTarget(username: username, messageId: post);
  }
  if (action == 'openmessage') {
    final rawChat = (query['chat_id'] ?? '').trim();
    final messageId = _parsePositiveInt(query['message_id']);
    if (rawChat.isEmpty) return null;
    if (rawChat.startsWith('@')) {
      final username = _validUsername(rawChat);
      return username == null
          ? null
          : TelegramLinkTarget(username: username, messageId: messageId);
    }
    final chatId = int.tryParse(rawChat);
    if (chatId == null || chatId == 0) return null;
    return TelegramLinkTarget(chatId: chatId, messageId: messageId);
  }
  if (action == 'privatepost') {
    final chatId = _parsePrivateChatId(query['channel']);
    if (chatId == null) return null;
    return TelegramLinkTarget(
      chatId: chatId,
      messageId: _parsePositiveInt(query['post'] ?? query['message_id']),
    );
  }
  if (action == 'join') {
    final hash = _validInvite(query['invite']);
    return hash == null ? null : TelegramLinkTarget(inviteHash: hash);
  }
  return null;
}
