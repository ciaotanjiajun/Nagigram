import 'models.dart';

/// 会话内搜索的命中判断：同时匹配正文、说明文字与译文，忽略大小写。
bool messageMatchesQuery(TgMessage message, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return false;
  final body =
      '${message.translatableText} ${message.caption} ${message.text} ${message.translation ?? ''}'
          .toLowerCase();
  return body.contains(q);
}

/// 本地消息列表内的搜索结果，按时间倒序并支持按偏移翻页。
MediaSlice searchMessagesInList(
  List<TgMessage> messages,
  String query, {
  String offset = '',
  int limit = 40,
}) {
  final all = messages.where((m) => messageMatchesQuery(m, query)).toList()
    ..sort((a, b) => b.date.compareTo(a.date));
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

/// 取消息前 [maxLength] 个字符作为搜索摘要，保留完整文本由调用方展示。
String messageSearchSnippet(TgMessage message, {int maxLength = 96}) {
  final translated = message.translation?.trim() ?? '';
  final body = translated.isNotEmpty
      ? translated
      : message.translatableText.trim().isNotEmpty
      ? message.translatableText.trim()
      : message.caption.trim().isNotEmpty
      ? message.caption.trim()
      : message.text.trim();
  if (maxLength <= 0 || body.length <= maxLength) return body;
  return '${body.substring(0, maxLength)}…';
}
