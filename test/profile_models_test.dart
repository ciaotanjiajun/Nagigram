import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/profile_models.dart';

void main() {
  group('用户资料解析', () {
    test('昵称拼接并裁剪空白', () {
      expect(
        tdUserDisplayName({'first_name': ' Rinagi ', 'last_name': ' Ciao '}),
        'Rinagi Ciao',
      );
      expect(tdUserDisplayName({'first_name': 'Alice'}), 'Alice');
      expect(tdUserDisplayName(const {}), '');
    });

    test('用户名优先 active 列表，其次 editable，再回退 legacy', () {
      expect(
        tdUserUsername({
          'usernames': {
            'active_usernames': ['rinagi', 'backup'],
            'editable_username': 'fallback',
          },
        }),
        '@rinagi',
      );
      expect(
        tdUserUsername({
          'usernames': {
            'active_usernames': <String>[],
            'editable_username': 'editable',
          },
        }),
        '@editable',
      );
      expect(tdUserUsername({'username': 'legacy'}), '@legacy');
      expect(tdUserUsername(const {}), '');
    });

    test('富文本简介与空值', () {
      expect(tdFormattedText({'text': ' 简介内容 '}), '简介内容');
      expect(tdFormattedText('纯文本'), '纯文本');
      expect(tdFormattedText(null), '');
    });
  });

  group('会话类型与成员状态', () {
    test('会话类型文案', () {
      expect(tdChatTypeLabel({'@type': 'chatTypePrivate'}), '私聊');
      expect(tdChatTypeLabel({'@type': 'chatTypeSecret'}), '私密聊天');
      expect(tdChatTypeLabel({'@type': 'chatTypeBasicGroup'}), '群组');
      expect(
        tdChatTypeLabel({'@type': 'chatTypeSupergroup', 'is_channel': false}),
        '群组',
      );
      expect(
        tdChatTypeLabel({'@type': 'chatTypeSupergroup', 'is_channel': true}),
        '频道',
      );
      expect(tdChatTypeLabel(null), '会话');
    });

    test('成员状态文案与权限判断', () {
      expect(tdMemberStatusLabel({'@type': 'chatMemberStatusCreator'}), '群主');
      expect(
        tdMemberStatusLabel({'@type': 'chatMemberStatusAdministrator'}),
        '管理员',
      );
      expect(tdMemberStatusLabel({'@type': 'chatMemberStatusMember'}), '成员');
      expect(
        tdMemberStatusLabel({'@type': 'chatMemberStatusRestricted'}),
        '受限成员',
      );
      expect(tdMemberStatusLabel({'@type': 'chatMemberStatusLeft'}), '已退出');
      expect(tdMemberStatusLabel({'@type': 'chatMemberStatusBanned'}), '已封禁');

      expect(
        tdMemberStatusCanManage({'@type': 'chatMemberStatusCreator'}),
        isTrue,
      );
      expect(
        tdMemberStatusCanManage({'@type': 'chatMemberStatusAdministrator'}),
        isTrue,
      );
      expect(
        tdMemberStatusCanManage({'@type': 'chatMemberStatusMember'}),
        isFalse,
      );
      expect(tdMemberStatusCanManage(null), isFalse);

      expect(
        tdMemberStatusIsMember({'@type': 'chatMemberStatusMember'}),
        isTrue,
      );
      expect(
        tdMemberStatusIsMember({'@type': 'chatMemberStatusBanned'}),
        isFalse,
      );
      expect(
        tdMemberStatusIsMember({'@type': 'chatMemberStatusLeft'}),
        isFalse,
      );
      expect(
        tdMemberStatusIsMember({
          '@type': 'chatMemberStatusRestricted',
          'is_member': true,
        }),
        isTrue,
      );
      expect(tdMemberStatusIsMember(null), isTrue);
    });
  });

  group('成员列表解析', () {
    test('解析用户成员并附带资料，跳过非用户发送者', () {
      final members = parseTdChatMembers(
        [
          {
            'member_id': {'@type': 'messageSenderUser', 'user_id': 7},
            'status': {'@type': 'chatMemberStatusCreator'},
          },
          {
            'member_id': {'@type': 'messageSenderUser', 'user_id': 8},
            'status': {'@type': 'chatMemberStatusAdministrator'},
          },
          {
            'member_id': {'@type': 'messageSenderChat', 'chat_id': 99},
            'status': {'@type': 'chatMemberStatusMember'},
          },
          {
            'member_id': {'@type': 'messageSenderUser', 'user_id': 9},
            'status': {'@type': 'chatMemberStatusMember'},
          },
        ],
        userLookup: {
          7: {
            'first_name': 'Alice',
            'last_name': 'Chen',
            'usernames': {
              'active_usernames': ['alice'],
            },
          },
          8: {'first_name': 'Bob', 'username': 'bob'},
        },
      );
      expect(members.length, 3);
      expect(members[0].name, 'Alice Chen');
      expect(members[0].username, '@alice');
      expect(members[0].statusLabel, '群主');
      expect(members[1].name, 'Bob');
      expect(members[1].username, '@bob');
      expect(members[1].statusLabel, '管理员');
      expect(members[2].name, '成员');
      expect(members[2].username, '');
      expect(members[2].statusLabel, '成员');
    });
  });

  test('个人资料显示名裁剪空白', () {
    const profile = TgMyProfile(firstName: 'Rinagi', lastName: '');
    expect(profile.displayName, 'Rinagi');
    const profile2 = TgMyProfile(firstName: 'Rinagi', lastName: 'Ciao');
    expect(profile2.displayName, 'Rinagi Ciao');
  });
}
