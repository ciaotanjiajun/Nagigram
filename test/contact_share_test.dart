import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/contact_share.dart';

void main() {
  group('联系人主页链接回退', () {
    test('优先读取 usernames.active_usernames 并去掉 @', () {
      expect(
        activeUsernameFromUser({
          'usernames': {
            'active_usernames': ['@duojiaomu', 'backup_name'],
            'editable_username': 'fallback',
          },
        }),
        'duojiaomu',
      );
      expect(
        activeUsernameFromUser({
          'usernames': {
            'active_usernames': <String>[],
            'editable_username': '@editable',
          },
        }),
        'editable',
      );
      expect(activeUsernameFromUser({'username': '@legacy'}), 'legacy');
      expect(activeUsernameFromUser(const {}), '');
      expect(activeUsernameFromUser(null), '');
    });

    test('有用户名时生成 t.me 链接，没有用户名时回退用户链接', () {
      expect(
        contactProfileUrl(username: '@duojiaomu', userId: 123),
        'https://t.me/duojiaomu',
      );
      expect(contactProfileUrl(username: '', userId: 123), 'tg://user?id=123');
      expect(contactProfileUrl(username: '', userId: 0), '');
    });

    test('无手机号联系人发送姓名与主页链接文本', () {
      expect(
        contactShareText(
          displayName: '斗角木',
          username: 'duojiaomu',
          userId: 123,
        ),
        '斗角木\nhttps://t.me/duojiaomu',
      );
      expect(
        contactShareText(displayName: '斗角木', username: '', userId: 123),
        '斗角木\ntg://user?id=123',
      );
      expect(contactShareText(displayName: '斗角木', username: '', userId: 0), '');
    });
  });
}
