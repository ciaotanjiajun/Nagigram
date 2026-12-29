/// 会话历史分页的继续条件。
///
/// TDLib 的 getChatHistory 允许返回少于 limit 条消息；只要本页确实带回了
/// 尚未持有的更早消息，就仍应继续允许向上翻页，避免误判为历史已经到头。
bool chatHistoryPageHasMore({required int returnedCount, required bool grew}) =>
    returnedCount > 0 && grew;

/// 当前滚动位置或视口是否还需要继续补更早的消息。
///
/// 倒序列表里 [reverse] 为 true，距底偏移 [pixels] 接近最大可滚动距离即到达
/// 已加载历史的最上端；列表内容不足一屏时最大可滚动距离为 0，也必须继续拉取，
/// 否则列表没有滚动事件，永远触发不了向上翻页。
bool chatHistoryNeedsLoadOlder({
  required double pixels,
  required double maxScrollExtent,
  required bool reverse,
  required bool hasFocusMessage,
}) {
  if (maxScrollExtent <= 0) return true;
  if (reverse) return pixels >= maxScrollExtent - 480;
  if (hasFocusMessage) return false;
  return pixels <= 480;
}
