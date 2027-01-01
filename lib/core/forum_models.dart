import 'models.dart';

int _forumInt(dynamic v) {
  if (v is num) return v.toInt();
  return int.tryParse('${v ?? ''}') ?? 0;
}

String _forumStr(dynamic v) => v is String ? v : '';

class TgForumTopic {
  TgForumTopic({
    required this.id,
    required this.title,
    this.iconColor = 0,
    this.iconEmojiId = 0,
    this.topMessageId = 0,
    this.unreadCount = 0,
    this.closed = false,
    this.pinned = false,
    this.hidden = false,
    this.isMy = false,
    this.isGeneral = false,
    this.date = 0,
    this.lastMessage,
  });

  final int id;
  final String title;
  final int iconColor;
  final int iconEmojiId;
  final int topMessageId;
  final int unreadCount;
  bool closed;
  bool pinned;
  final bool hidden;
  final bool isMy;
  final bool isGeneral;
  final int date;
  final TgMessage? lastMessage;

  factory TgForumTopic.fromJson(Map<String, dynamic> raw) {
    TgMessage? last;
    final lm = raw['last_message'];
    if (lm is Map && (lm['@type'] == 'message' || lm['@type'] == 'messageService')) {
      try {
        last = TgMessage.fromRaw(Map<String, dynamic>.from(lm));
      } catch (_) {}
    }
    return TgForumTopic(
      id: _forumInt(raw['id']),
      title: _forumStr(raw['title']),
      iconColor: _forumInt(raw['icon_color']),
      iconEmojiId: _forumInt(raw['icon_emoji_id']),
      topMessageId: _forumInt(raw['top_message_id']),
      unreadCount: _forumInt(raw['unread_count']),
      closed: raw['closed'] == true,
      pinned: raw['pinned'] == true,
      hidden: raw['hidden'] == true,
      isMy: raw['is_my'] == true,
      isGeneral: raw['is_general'] == true,
      date: _forumInt(raw['date']),
      lastMessage: last,
    );
  }
}

class TgForumTopicsPage {
  const TgForumTopicsPage({
    this.count = 0,
    this.topics = const [],
    this.orderByCreateDate = false,
  });

  final int count;
  final List<TgForumTopic> topics;
  final bool orderByCreateDate;

  factory TgForumTopicsPage.fromJson(Map<String, dynamic> raw) {
    final list = raw['topics'];
    final topics = <TgForumTopic>[];
    if (list is List) {
      for (final t in list) {
        if (t is Map) topics.add(TgForumTopic.fromJson(Map<String, dynamic>.from(t)));
      }
    }
    return TgForumTopicsPage(
      count: _forumInt(raw['count']),
      topics: topics,
      orderByCreateDate: raw['order_by_create_date'] == true,
    );
  }
}
