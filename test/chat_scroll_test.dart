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
      expect(chatIsNearBottom(950, 1000), isTrue);
      expect(chatIsNearBottom(880, 1000), isTrue);
      expect(chatIsNearBottom(879, 1000), isFalse);
      expect(chatIsNearBottom(0, 1000), isFalse);
    });
  });
}