import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/ui/chat_view.dart';

void main() {
  group('chat scroll follow', () {
    test('incoming message does not yank users reading history', () {
      expect(
        chatShouldAutoScrollOnGrowth(
          wasNearBottom: false,
          lastIsOutgoing: false,
        ),
        isFalse,
      );
      expect(
        chatShouldAutoScrollOnGrowth(
          wasNearBottom: true,
          lastIsOutgoing: false,
        ),
        isTrue,
      );
      expect(
        chatShouldAutoScrollOnGrowth(
          wasNearBottom: false,
          lastIsOutgoing: true,
        ),
        isTrue,
      );
    });

    test('jump button appears once the list leaves bottom area', () {
      expect(chatIsNearBottom(0), isTrue);
      expect(chatIsNearBottom(120), isTrue);
      expect(chatIsNearBottom(121), isFalse);
      expect(chatIsNearBottom(1000), isFalse);
    });

    test('reverse list keeps newest messages at the bottom', () {
      expect(chatReverseItemIndex(3, 0), 2);
      expect(chatReverseItemIndex(3, 1), 1);
      expect(chatReverseItemIndex(3, 2), 0);
    });
  });
}
