import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/models.dart';

void main() {
  test('会话免打扰时长选项包含小时到永久并保持顺序', () {
    expect(chatMuteDurations.map((e) => e.$1).toList(), [
      '1 小时',
      '8 小时',
      '1 天',
      '1 周',
      '1 个月',
      '永久',
    ]);
    expect(chatMuteDurations.last.$2, chatMuteForeverSeconds);
  });

  test('免打扰状态文案区分未开启 · 剩余时间与永久', () {
    final chat = TgChat(id: 1, title: '测试会话', type: 'private');
    expect(chat.isMuted, isFalse);
    expect(chat.muteStatusLabel, '未开启');

    chat.notificationSettings = {'mute_for': 3600};
    chat.isMuted = true;
    expect(chat.muteStatusLabel, '已开启 · 剩余 1 小时');

    chat.notificationSettings = {'mute_for': 2 * 86400};
    expect(chat.muteStatusLabel, '已开启 · 剩余 2 天');

    chat.notificationSettings = {'mute_for': chatMuteForeverSeconds};
    expect(chat.muteStatusLabel, '已开启 · 永久');
  });

  test('消息预览默认开启并读取会话通知设置', () {
    final chat = TgChat(id: 2, title: '频道', type: 'channel');
    expect(chat.showsNotificationPreview, isTrue);

    chat.notificationSettings = {'show_preview': false};
    expect(chat.showsNotificationPreview, isFalse);

    chat.notificationSettings = {'show_preview': true};
    expect(chat.showsNotificationPreview, isTrue);
  });
}
