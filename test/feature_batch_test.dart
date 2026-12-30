import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/rust_core.dart';
import 'package:telegram_client/core/td_account.dart';

void main() {
  test('黑名单演示流程：拉黑 · 列表读取 · 解除拉黑', () async {
    final acc = TdAccount(RustCore.inert())..demo = true;
    acc.initDemo();
    expect(await acc.fetchBlockedUsers(), isEmpty);
    expect(await acc.setUserBlocked(4, true), isTrue);
    final blocked = await acc.fetchBlockedUsers();
    expect(blocked, isNotEmpty);
    expect(blocked.first.name, '妈妈');
    final info = await acc.fetchChatInfo(4);
    expect(info?.isBlocked, isTrue);
    expect(await acc.setUserBlocked(4, false), isTrue);
    expect(await acc.fetchBlockedUsers(), isEmpty);
  });

  test('两步验证演示流程：开启 · 修改 · 校验旧密码 · 关闭', () async {
    final acc = TdAccount(RustCore.inert())..demo = true;
    acc.initDemo();
    expect((await acc.fetchPasswordState())?.hasPassword, isFalse);
    expect(await acc.updatePassword(currentPassword: '', newPassword: '2468', hint: '生日'), isTrue);
    final enabled = await acc.fetchPasswordState();
    expect(enabled?.hasPassword, isTrue);
    expect(enabled?.hint, '生日');
    expect(await acc.updatePassword(currentPassword: '0000', newPassword: '13579'), isFalse);
    expect(acc.lastError, '当前两步验证密码不正确');
    expect(await acc.updatePassword(currentPassword: '2468', newPassword: '13579', hint: '新提示'), isTrue);
    expect(await acc.updatePassword(currentPassword: '13579', newPassword: ''), isTrue);
    expect((await acc.fetchPasswordState())?.hasPassword, isFalse);
  });

  test('群组管理演示流程：角色 · 慢速模式 · 签名 · 自动删除 · 邀请链接', () async {
    final acc = TdAccount(RustCore.inert())..demo = true;
    acc.initDemo();
    final groupId = acc.chats.values.firstWhere((c) => c.isGroup).id;
    var data = await acc.fetchChatManagement(groupId);
    expect(data, isNotNull);
    expect(data!.members, isNotEmpty);
    expect(await acc.setChatMemberRole(groupId, 9002, 'admin'), isTrue);
    data = await acc.fetchChatManagement(groupId);
    expect(
      data!.members.firstWhere((m) => m.userId == 9002).statusLabel,
      '管理员',
    );
    expect(await acc.setChatSlowMode(groupId, 30), isTrue);
    expect(await acc.toggleChatSignatures(groupId, false), isTrue);
    expect(await acc.setChatHistoryTtl(groupId, 86400), isTrue);
    final link = await acc.createChatInviteLinkNamed(groupId, name: '测试链接', memberLimit: 10);
    expect(link, isNotNull);
    data = await acc.fetchChatManagement(groupId);
    expect(data!.slowModeSeconds, 30);
    expect(data.signaturesEnabled, isFalse);
    expect(data.historyTtl, 86400);
    expect(data.inviteLinks.any((e) => e.link == link!.link && e.name == '测试链接'), isTrue);
    expect(await acc.revokeChatInviteLink(groupId, link!.link), isTrue);
    data = await acc.fetchChatManagement(groupId);
    expect(data!.inviteLinks.firstWhere((e) => e.link == link.link).revoked, isTrue);
  });

  test('GIF 搜索与发送演示流程', () async {
    final acc = TdAccount(RustCore.inert())..demo = true;
    acc.initDemo();
    final groupId = acc.chats.values.firstWhere((c) => c.isGroup).id;
    final before = acc.messages[groupId]?.length ?? 0;
    final page = await acc.searchGifs(groupId, 'cat');
    expect(page, isNotNull);
    expect(page!.queryId, greaterThan(0));
    expect(page.results, isNotEmpty);
    expect(await acc.sendGif(groupId, page.queryId, page.results.first.id), isTrue);
    expect(acc.messages[groupId]!.length, before + 1);
    expect(acc.messages[groupId]!.last.isSticker, isTrue);
  });

  test('截止投票演示流程', () async {
    final acc = TdAccount(RustCore.inert())..demo = true;
    acc.initDemo();
    final groupId = acc.chats.values.firstWhere((c) => c.isGroup).id;
    await acc.sendPoll(groupId, question: '测试投票', options: const ['A', 'B']);
    final pollMessage = acc.messages[groupId]!.last;
    expect(pollMessage.poll?.isClosed, isFalse);
    expect(await acc.stopPoll(groupId, pollMessage.id), isTrue);
    expect(acc.messages[groupId]!.last.poll?.isClosed, isTrue);
  });
}
