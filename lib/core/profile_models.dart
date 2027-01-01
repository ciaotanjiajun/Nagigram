/// 会话资料页使用的轻量模型，不依赖 TDLib 原始结构。
class TgChatMember {
  const TgChatMember({
    required this.userId,
    required this.name,
    this.username = '',
    this.statusLabel = '成员',
    this.photoFileId = 0,
    this.photoPath = '',
  });

  final int userId;
  final String name;
  final String username;
  final String statusLabel;
  final int photoFileId;
  final String photoPath;
}

class TgChatMembersPage {
  const TgChatMembersPage({
    required this.members,
    required this.totalCount,
    required this.nextOffset,
    this.hasMore = false,
  });

  final List<TgChatMember> members;
  final int totalCount;
  final int nextOffset;
  final bool hasMore;
}

class TgChatInfo {
  TgChatInfo({
    required this.chatId,
    required this.title,
    required this.typeLabel,
    required this.isChannel,
    this.username = '',
    this.phone = '',
    this.bio = '',
    this.description = '',
    this.memberCount = 0,
    this.inviteLink = '',
    this.isMember = true,
    this.canManage = false,
    this.isSelf = false,
    this.isBlocked = false,
    this.supergroupId = 0,
    this.hasMoreMembers = false,
    this.membersNextOffset = 0,
    List<TgChatMember>? members,
  }) : members = members ?? <TgChatMember>[];

  final int chatId;
  String title;
  String typeLabel;
  bool isChannel;
  String username;
  String phone;
  String bio;
  String description;
  int memberCount;
  String inviteLink;
  bool isMember;
  bool canManage;
  bool isSelf;
  bool isBlocked;
  int supergroupId;
  bool hasMoreMembers;
  int membersNextOffset;
  List<TgChatMember> members;
}

class TgMyProfile {
  const TgMyProfile({
    required this.firstName,
    required this.lastName,
    this.username = '',
    this.editableUsername = '',
    this.phone = '',
    this.bio = '',
    this.photoPath = '',
    this.birthdayDay = 0,
    this.birthdayMonth = 0,
    this.birthdayYear = 0,
    this.colorId = -1,
  });

  final String firstName;
  final String lastName;
  final String username;
  final String editableUsername;
  final String phone;
  final String bio;
  final String photoPath;
  final int birthdayDay;
  final int birthdayMonth;
  final int birthdayYear;
  final int colorId;

  String get displayName => '$firstName $lastName'.trim();

  bool get hasBirthday => birthdayDay > 0 && birthdayMonth > 0;

  String get birthdayLabel {
    if (!hasBirthday) return '';
    final year = birthdayYear > 0 ? '$birthdayYear年' : '';
    return '$year$birthdayMonth月$birthdayDay日';
  }
}

class TgPasskey {
  const TgPasskey({
    required this.id,
    required this.name,
    this.date = 0,
    this.lastUsageDate = 0,
  });

  final String id;
  final String name;
  final int date;
  final int lastUsageDate;

  String get displayName => name.trim().isEmpty ? '未命名通行密钥' : name.trim();
}

String tdUserDisplayName(Map<dynamic, dynamic> raw) {
  final first = ((raw['first_name'] as String?) ?? '').trim();
  final last = ((raw['last_name'] as String?) ?? '').trim();
  return '$first $last'.trim();
}

String tdUserUsername(dynamic raw) {
  if (raw is! Map) return '';
  final usernames = raw['usernames'];
  if (usernames is Map) {
    final active = usernames['active_usernames'];
    if (active is List) {
      for (final item in active) {
        final name = item.toString().trim();
        if (name.isNotEmpty) return '@$name';
      }
    }
    final editable = ((usernames['editable_username'] as String?) ?? '').trim();
    if (editable.isNotEmpty) return '@$editable';
  }
  final legacy = ((raw['username'] as String?) ?? '').trim();
  return legacy.isEmpty ? '' : '@$legacy';
}

String tdFormattedText(dynamic raw) {
  if (raw is String) return raw.trim();
  if (raw is Map) {
    final text = raw['text'];
    if (text is String) return text.trim();
  }
  return '';
}

String tdChatTypeLabel(dynamic type) {
  if (type is! Map) return '会话';
  switch (type['@type']) {
    case 'chatTypePrivate':
      return '私聊';
    case 'chatTypeSecret':
      return '私密聊天';
    case 'chatTypeBasicGroup':
      return '群组';
    case 'chatTypeSupergroup':
      return type['is_channel'] == true ? '频道' : '群组';
    default:
      return '会话';
  }
}

String tdMemberStatusLabel(dynamic status) {
  if (status is! Map) return '成员';
  switch (status['@type']) {
    case 'chatMemberStatusCreator':
      return '群主';
    case 'chatMemberStatusAdministrator':
      return '管理员';
    case 'chatMemberStatusMember':
      return '成员';
    case 'chatMemberStatusRestricted':
      return '受限成员';
    case 'chatMemberStatusLeft':
      return '已退出';
    case 'chatMemberStatusBanned':
      return '已封禁';
    default:
      return '成员';
  }
}

bool tdMemberStatusIsMember(dynamic status) {
  if (status is! Map) return true;
  switch (status['@type']) {
    case 'chatMemberStatusCreator':
      return status['is_member'] != false;
    case 'chatMemberStatusAdministrator':
    case 'chatMemberStatusMember':
      return true;
    case 'chatMemberStatusRestricted':
      return status['is_member'] == true;
    default:
      return false;
  }
}

bool tdMemberStatusCanManage(dynamic status) {
  if (status is! Map) return false;
  return status['@type'] == 'chatMemberStatusCreator' ||
      status['@type'] == 'chatMemberStatusAdministrator';
}

/// 解析 getSupergroupMembers / basicGroupFullInfo.members 返回的成员列表。
/// 用户资料通过 [userLookup] 按 user_id 取原始 user 对象，缺失时回退为「成员」。
List<TgChatMember> parseTdChatMembers(
  List<dynamic> rawMembers, {
  Map<int, Map<String, dynamic>> userLookup = const {},
}) {
  final out = <TgChatMember>[];
  for (final item in rawMembers) {
    if (item is! Map) continue;
    final sender = item['member_id'];
    if (sender is! Map || sender['@type'] != 'messageSenderUser') continue;
    final rawId = sender['user_id'];
    final userId = rawId is num ? rawId.toInt() : 0;
    if (userId <= 0) continue;
    final user = userLookup[userId];
    final name = user == null ? '成员' : tdUserDisplayName(user);
    out.add(
      TgChatMember(
        userId: userId,
        name: name.isEmpty ? '成员' : name,
        username: user == null ? '' : tdUserUsername(user),
        statusLabel: tdMemberStatusLabel(item['status']),
      ),
    );
  }
  return out;
}

class TgBlockedUser {
  const TgBlockedUser({
    required this.userId,
    required this.name,
    this.username = '',
    this.blockedAt = 0,
  });

  final int userId;
  final String name;
  final String username;
  final int blockedAt;
}

class TgPasswordState {
  const TgPasswordState({
    this.hasPassword = false,
    this.hasRecovery = false,
    this.hasSecureValues = false,
    this.hint = '',
    this.emailPattern = '',
    this.loginEmailPattern = '',
    this.pendingResetDate = 0,
  });

  final bool hasPassword;
  final bool hasRecovery;
  final bool hasSecureValues;
  final String hint;
  final String emailPattern;
  final String loginEmailPattern;
  final int pendingResetDate;
}

class TgInviteLink {
  const TgInviteLink({
    required this.link,
    this.name = '',
    this.date = 0,
    this.expireDate = 0,
    this.usageLimit = 0,
    this.usage = 0,
    this.requestNeeded = false,
    this.revoked = false,
    this.permanent = false,
  });

  final String link;
  final String name;
  final int date;
  final int expireDate;
  final int usageLimit;
  final int usage;
  final bool requestNeeded;
  final bool revoked;
  final bool permanent;
}

class TgChatManagement {
  const TgChatManagement({
    required this.chatId,
    required this.isChannel,
    this.slowModeSeconds = 0,
    this.signaturesEnabled = false,
    this.historyTtl = 0,
    this.members = const [],
    this.inviteLinks = const [],
  });

  final int chatId;
  final bool isChannel;
  final int slowModeSeconds;
  final bool signaturesEnabled;
  final int historyTtl;
  final List<TgChatMember> members;
  final List<TgInviteLink> inviteLinks;
}

class TgGifResult {
  const TgGifResult({
    required this.id,
    required this.title,
    this.description = '',
    required this.documentId,
    required this.accessHash,
    required this.fileReference,
    required this.thumbFileId,
    required this.mimeType,
    this.width = 0,
    this.height = 0,
  });

  final String id;
  final String title;
  final String description;
  final int documentId;
  final int accessHash;
  final String fileReference;
  final int thumbFileId;
  final String mimeType;
  final int width;
  final int height;
}

class TgGifSearchPage {
  const TgGifSearchPage({
    required this.queryId,
    this.nextOffset = '',
    this.results = const [],
  });

  final int queryId;
  final String nextOffset;
  final List<TgGifResult> results;
}
