/// 会话历史分页的继续条件。
///
/// TDLib 的 getChatHistory 允许返回少于 limit 条消息；只要本页确实带回了
/// 尚未持有的更早消息，就仍应继续允许向上翻页，避免误判为历史已经到头。
bool chatHistoryPageHasMore({required int returnedCount, required bool grew}) =>
    returnedCount > 0 && grew;
