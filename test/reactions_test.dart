import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/models.dart';

void main() {
  group('消息表情回应解析', () {
    test('解析服务端 reactions 列表并保留选中状态', () {
      final list = TgReaction.listFromRaw([
        {'emoji': '👍', 'count': 3, 'chosen': false},
        {'emoji': '❤️', 'count': 1, 'chosen': true},
        {'emoji': '', 'count': 2},
        {'emoji': 123, 'count': 1},
        'bad',
      ]);
      expect(list.length, 3);
      expect(list[0].emoji, '👍');
      expect(list[0].count, 3);
      expect(list[0].chosen, isFalse);
      expect(list[1].emoji, '❤️');
      expect(list[1].chosen, isTrue);
      expect(list[2].emoji, '123');
    });

    test('TgMessage.fromRaw 读取 reactions 字段', () {
      final raw = <String, dynamic>{
        'id': 42,
        'chat_id': -100123,
        'is_outgoing': false,
        'date': 1700000000,
        'content': {
          '@type': 'messageText',
          'text': {'text': '你好'},
        },
        'reactions': [
          {'emoji': '🔥', 'count': 2, 'chosen': true},
        ],
      };
      final m = TgMessage.fromRaw(raw);
      expect(m.hasReactions, isTrue);
      expect(m.reactions.single.emoji, '🔥');
      expect(m.hasChosenReaction('🔥'), isTrue);
      expect(m.hasChosenReaction('👍'), isFalse);
    });

    test('applyReactions 用推送更新替换旧列表', () {
      final m = TgMessage(
        id: 1,
        chatId: 2,
        isOutgoing: false,
        date: 0,
        text: '',
        reactions: const [TgReaction(emoji: '👍', count: 1, chosen: true)],
      );
      m.applyReactions([
        {'emoji': '🎉', 'count': 4, 'chosen': false},
      ]);
      expect(m.reactions.single.emoji, '🎉');
      expect(m.hasChosenReaction('👍'), isFalse);

      m.applyReactions(const []);
      expect(m.hasReactions, isFalse);
    });
  });
}