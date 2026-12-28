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
  List<TgChatMember> members;
}

class TgMyProfile {
  const TgMyProfile({
    required this.firstName,
    required this.lastName,
    this.username = '',
    this.phone = '',
    this.bio = '',
    this.photoPath = '',
  });

  final String firstName;
  final String lastName;
  final String username;
  final String phone;
  final String bio;
  final String photoPath;

  String get displayName => '$firstName $lastName'.trim();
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
