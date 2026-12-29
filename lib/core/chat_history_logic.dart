/// 会话历史分页的继续条件。
///
/// TDLib 的 getChatHistory 允许返回少于 limit 条消息；只要本页确实带回了
/// 尚未持有的更早消息，就仍应继续允许向上翻页，避免误判为历史已经到头。
bool chatHistoryPageHasMore({required int returnedCount, required bool grew}) =>
    returnedCount > 0 && grew;

/// 仅当已加载内容不足一屏时自动补页。
///
/// 不能复用 [chatHistoryNeedsLoadOlder] 判断自动补页：它会在用户已滚到
/// 已加载最上端时返回 true，若每页加载后都调用，就会无限连续翻页把整段
/// 历史一次拉完，长历史群组会明显卡顿甚至卡死。滚到最上端应只由滚动事件
/// 单页触发，自动补页只在滚动范围仍为 0、用户无法滚动时进行。
bool chatHistoryViewportUnderfilled(double maxScrollExtent) =>
    maxScrollExtent <= 0;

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
