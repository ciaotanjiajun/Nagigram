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

  test('倒序列表内容不足一屏或滚到已加载最上端时继续补更早消息', () {
    expect(
      chatHistoryNeedsLoadOlder(
        pixels: 0,
        maxScrollExtent: 0,
        reverse: true,
        hasFocusMessage: false,
      ),
      isTrue,
    );
    expect(
      chatHistoryNeedsLoadOlder(
        pixels: 120,
        maxScrollExtent: 3000,
        reverse: true,
        hasFocusMessage: false,
      ),
      isFalse,
    );
    expect(
      chatHistoryNeedsLoadOlder(
        pixels: 2600,
        maxScrollExtent: 3000,
        reverse: true,
        hasFocusMessage: false,
      ),
      isTrue,
    );
  });

  test('正序定位消息仍按顶部阈值补载，短内容始终补载', () {
    expect(
      chatHistoryNeedsLoadOlder(
        pixels: 0,
        maxScrollExtent: 1200,
        reverse: false,
        hasFocusMessage: true,
      ),
      isFalse,
    );
    expect(
      chatHistoryNeedsLoadOlder(
        pixels: 100,
        maxScrollExtent: 1200,
        reverse: false,
        hasFocusMessage: false,
      ),
      isTrue,
    );
    expect(
      chatHistoryNeedsLoadOlder(
        pixels: 0,
        maxScrollExtent: 0,
        reverse: false,
        hasFocusMessage: true,
      ),
      isTrue,
    );
  });

  test('自动补页只在内容不足一屏时触发，滚到最上端不连锁拉完整段历史', () {
    expect(chatHistoryViewportUnderfilled(0), isTrue);
    expect(chatHistoryViewportUnderfilled(-1), isTrue);
    expect(chatHistoryViewportUnderfilled(1), isFalse);
    expect(chatHistoryViewportUnderfilled(3000), isFalse);
  });
}
