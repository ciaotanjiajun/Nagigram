import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/chat_history_logic.dart';

void main() {
  test('返回数量少于 limit 但确实带回旧消息时仍可继续翻页', () {
    expect(chatHistoryPageHasMore(returnedCount: 17, grew: true), isTrue);
    expect(chatHistoryPageHasMore(returnedCount: 50, grew: true), isTrue);
  });

  test('没有新增更早消息或返回为空时停止翻页', () {
    expect(chatHistoryPageHasMore(returnedCount: 1, grew: false), isFalse);
    expect(chatHistoryPageHasMore(returnedCount: 0, grew: false), isFalse);
    expect(chatHistoryPageHasMore(returnedCount: 0, grew: true), isFalse);
  });
}
