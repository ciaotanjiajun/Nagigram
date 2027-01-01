/// 动态 Stories 的轻量前端模型，不依赖 Rust 协议层的原始结构。
int _storyInt(dynamic v) {
  if (v is num) return v.toInt();
  return int.tryParse('${v ?? ''}') ?? 0;
}

String _storyStr(dynamic v) => v is String ? v : '';

class TgStory {
  TgStory({
    required this.id,
    required this.date,
    this.expireDate = 0,
    this.pinned = false,
    this.out = false,
    this.canReply = false,
    this.caption = '',
    this.kind = 'photo',
    this.fileId = 0,
    this.thumbnailFileId = 0,
    this.width = 0,
    this.height = 0,
    this.duration = 0,
    this.privacy = 'public',
    this.viewsCount = 0,
    this.reactionsCount = 0,
    this.sentReaction = '',
    this.localPath = '',
    this.thumbLocalPath = '',
    this.mediaLoading = false,
    this.mediaError = '',
  });

  factory TgStory.fromJson(Map<String, dynamic> raw) {
    return TgStory(
      id: _storyInt(raw['id']),
      date: _storyInt(raw['date']),
      expireDate: _storyInt(raw['expire_date']),
      pinned: raw['pinned'] == true,
      out: raw['out'] == true,
      canReply: raw['can_reply'] == true,
      caption: _storyStr(raw['caption']),
      kind: _storyStr(raw['kind']) == 'video' ? 'video' : 'photo',
      fileId: _storyInt(raw['file_id']),
      thumbnailFileId: _storyInt(raw['thumbnail_file_id']),
      width: _storyInt(raw['width']),
      height: _storyInt(raw['height']),
      duration: _storyInt(raw['duration']),
      privacy: _storyStr(raw['privacy']).isEmpty ? 'public' : _storyStr(raw['privacy']),
      viewsCount: _storyInt(raw['views_count']),
      reactionsCount: _storyInt(raw['reactions_count']),
      sentReaction: _storyStr(raw['sent_reaction']),
    );
  }

  final int id;
  final int date;
  final int expireDate;
  bool pinned;
  final bool out;
  final bool canReply;
  final String caption;
  final String kind; // photo / video
  final int fileId;
  final int thumbnailFileId;
  final int width;
  final int height;
  final int duration;
  final String privacy;
  int viewsCount;
  int reactionsCount;
  String sentReaction;
  String localPath;
  String thumbLocalPath;
  bool mediaLoading;
  String mediaError;

  bool get isVideo => kind == 'video';
  bool get hasLocalPhoto => localPath.isNotEmpty;

  String get privacyLabel {
    switch (privacy) {
      case 'contacts':
        return '我的联系人';
      case 'close_friends':
        return '密友';
      case 'selected':
        return '部分联系人';
      default:
        return '所有人';
    }
  }
}

class TgStoryPeer {
  TgStoryPeer({
    required this.chatId,
    required this.title,
    this.username = '',
    this.photoFileId = 0,
    this.photoPath = '',
    this.isSelf = false,
    this.maxReadId = 0,
    List<TgStory>? stories,
  }) : stories = stories ?? <TgStory>[];

  factory TgStoryPeer.fromJson(Map<String, dynamic> raw) {
    final list = raw['stories'];
    final stories = <TgStory>[];
    if (list is List) {
      for (final s in list) {
        if (s is Map) {
          stories.add(TgStory.fromJson(Map<String, dynamic>.from(s)));
        }
      }
    }
    return TgStoryPeer(
      chatId: _storyInt(raw['chat_id']),
      title: _storyStr(raw['title']),
      username: _storyStr(raw['username']),
      photoFileId: _storyInt(raw['photo_file_id']),
      isSelf: raw['is_self'] == true,
      maxReadId: _storyInt(raw['max_read_id']),
      stories: stories,
    );
  }

  final int chatId;
  final String title;
  final String username;
  final int photoFileId;
  String photoPath;
  final bool isSelf;
  int maxReadId;
  final List<TgStory> stories;
  bool photoLoading = false;

  bool get hasStories => stories.isNotEmpty;
  bool get hasUnread {
    if (isSelf || stories.isEmpty) return false;
    final newest = stories.map((s) => s.id).fold<int>(0, (a, b) => a > b ? a : b);
    return newest > maxReadId;
  }

  int get newestId => stories.map((s) => s.id).fold<int>(0, (a, b) => a > b ? a : b);
  bool ownsStory(TgStory s) => s.out;
}

class TgStoryViewer {
  const TgStoryViewer({
    required this.userId,
    required this.name,
    required this.date,
    this.isMy = false,
    this.reaction = '',
  });

  final int userId;
  final String name;
  final int date;
  final bool isMy;
  final String reaction;

  factory TgStoryViewer.fromJson(Map<String, dynamic> raw) {
    return TgStoryViewer(
      userId: _storyInt(raw['user_id']),
      name: _storyStr(raw['name']),
      date: _storyInt(raw['date']),
      isMy: raw['is_my'] == true,
      reaction: _storyStr(raw['reaction']),
    );
  }
}

class TgStoryViewsPage {
  const TgStoryViewsPage({
    this.count = 0,
    this.viewsCount = 0,
    this.forwardsCount = 0,
    this.reactionsCount = 0,
    this.views = const [],
    this.nextOffset = '',
  });

  final int count;
  final int viewsCount;
  final int forwardsCount;
  final int reactionsCount;
  final List<TgStoryViewer> views;
  final String nextOffset;

  factory TgStoryViewsPage.fromJson(Map<String, dynamic> raw) {
    final list = raw['views'];
    final views = <TgStoryViewer>[];
    if (list is List) {
      for (final v in list) {
        if (v is Map) views.add(TgStoryViewer.fromJson(Map<String, dynamic>.from(v)));
      }
    }
    return TgStoryViewsPage(
      count: _storyInt(raw['count']),
      viewsCount: _storyInt(raw['views_count']),
      forwardsCount: _storyInt(raw['forwards_count']),
      reactionsCount: _storyInt(raw['reactions_count']),
      views: views,
      nextOffset: _storyStr(raw['next_offset']),
    );
  }
}
