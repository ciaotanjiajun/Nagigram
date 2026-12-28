/// 从 TDLib user 对象解析当前生效的用户名。
///
/// 优先使用 usernames.active_usernames 的第一个值，其次回退 editable_username
/// 与旧版顶层 username；没有任何用户名时返回空字符串。
String activeUsernameFromUser(Map<String, dynamic>? raw) {
  if (raw == null) return '';
  final usernames = raw['usernames'];
  if (usernames is Map) {
    final active = usernames['active_usernames'];
    if (active is List) {
      for (final item in active) {
        final value = item is String ? item.trim() : '';
        if (value.isNotEmpty) return value.replaceFirst(RegExp(r'^@'), '');
      }
    }
    final editable = usernames['editable_username'];
    if (editable is String && editable.trim().isNotEmpty) {
      return editable.trim().replaceFirst(RegExp(r'^@'), '');
    }
  }
  final legacy = raw['username'];
  if (legacy is String && legacy.trim().isNotEmpty) {
    return legacy.trim().replaceFirst(RegExp(r'^@'), '');
  }
  return '';
}

/// 没有可分享手机号时，构造可达的 Telegram 主页或用户链接。
String contactProfileUrl({required String username, required int userId}) {
  final clean = username.trim().replaceFirst(RegExp(r'^@'), '');
  if (clean.isNotEmpty) return 'https://t.me/$clean';
  if (userId > 0) return 'tg://user?id=$userId';
  return '';
}

/// 无手机号联系人发送名片时的替代消息文本：姓名 + 主页链接。
String contactShareText({
  required String displayName,
  required String username,
  required int userId,
}) {
  final link = contactProfileUrl(username: username, userId: userId);
  if (link.isEmpty) return '';
  final name = displayName.trim();
  return name.isEmpty ? link : '$name\n$link';
}
