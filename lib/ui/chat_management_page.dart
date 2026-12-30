import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/local_file_picker.dart';
import '../core/profile_models.dart';
import '../core/td_account.dart';

class ChatManagementPage extends StatefulWidget {
  const ChatManagementPage({super.key, required this.account, required this.chatId});

  final TdAccount account;
  final int chatId;

  @override
  State<ChatManagementPage> createState() => _ChatManagementPageState();
}

class _ChatManagementPageState extends State<ChatManagementPage> {
  bool _loading = true;
  bool _busy = false;
  TgChatManagement? _data;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final data = await widget.account.fetchChatManagement(widget.chatId);
    if (!mounted) return;
    setState(() {
      _data = data;
      _loading = false;
    });
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _run(Future<bool> Function() action, String success) async {
    if (_busy) return;
    setState(() => _busy = true);
    final ok = await action();
    if (!mounted) return;
    setState(() => _busy = false);
    _toast(ok ? success : (widget.account.lastError ?? '操作失败'));
    if (ok) await _load();
  }

  Future<void> _editBasicInfo() async {
    final chat = widget.account.chats[widget.chatId];
    final info = await widget.account.fetchChatInfo(widget.chatId);
    if (!mounted) return;
    final titleCtrl = TextEditingController(text: chat?.title ?? info?.title ?? '');
    final descCtrl = TextEditingController(text: info?.description ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('修改名称与简介'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: titleCtrl,
                decoration: const InputDecoration(
                  labelText: '名称',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: descCtrl,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: '简介',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    final title = titleCtrl.text;
    final desc = descCtrl.text;
    titleCtrl.dispose();
    descCtrl.dispose();
    if (ok != true) return;
    await _run(
      () => widget.account.updateChatProfile(
        widget.chatId,
        title: title,
        description: desc,
      ),
      '资料已更新',
    );
  }

  Future<void> _changePhoto() async {
    final file = await pickLocalFile(kind: 'image');
    if (file == null) return;
    await _run(
      () => widget.account.setChatPhoto(widget.chatId, file),
      '头像已更新',
    );
  }

  Future<void> _createInvite() async {
    final nameCtrl = TextEditingController();
    final limitCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('新建邀请链接'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              decoration: const InputDecoration(
                labelText: '链接名称 · 选填',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: limitCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: '人数上限 · 0 表示不限',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    final name = nameCtrl.text;
    final limit = int.tryParse(limitCtrl.text.trim()) ?? 0;
    nameCtrl.dispose();
    limitCtrl.dispose();
    if (ok != true) return;
    if (_busy) return;
    setState(() => _busy = true);
    final link = await widget.account.createChatInviteLinkNamed(
      widget.chatId,
      name: name,
      memberLimit: limit,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (link != null) {
      await Clipboard.setData(ClipboardData(text: link.link));
      _toast('邀请链接已创建并复制');
      await _load();
    } else {
      _toast(widget.account.lastError ?? '创建邀请链接失败');
    }
  }

  Future<void> _revokeInvite(TgInviteLink link) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('撤销邀请链接'),
        content: Text('撤销后，通过 ${link.name.isEmpty ? '该链接' : '「${link.name}」'} 加入的入口将失效。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('撤销'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _run(
      () => widget.account.revokeChatInviteLink(widget.chatId, link.link),
      '邀请链接已撤销',
    );
  }

  Future<void> _showMemberMenu(TgChatMember member) async {
    if (member.statusLabel == '群主' || member.userId == widget.account.meId) return;
    final isAdmin = member.statusLabel == '管理员';
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(member.name, style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text(member.username),
            ),
            ListTile(
              leading: Icon(isAdmin ? Icons.remove_moderator_outlined : Icons.admin_panel_settings_outlined),
              title: Text(isAdmin ? '取消管理员' : '设为管理员'),
              onTap: () => Navigator.of(sheetContext).pop(isAdmin ? 'member' : 'admin'),
            ),
            ListTile(
              leading: Icon(Icons.person_remove_outlined, color: Theme.of(context).colorScheme.error),
              title: Text('移出群组', style: TextStyle(color: Theme.of(context).colorScheme.error)),
              onTap: () => Navigator.of(sheetContext).pop('kick'),
            ),
          ],
        ),
      ),
    );
    if (action == null) return;
    await _run(
      () => widget.account.setChatMemberRole(widget.chatId, member.userId, action),
      action == 'admin'
          ? '已设为管理员'
          : action == 'member'
              ? '已取消管理员'
              : '已移出成员',
    );
  }

  Future<void> _chooseSlowMode() async {
    const options = <int, String>{
      0: '关闭',
      10: '10 秒',
      30: '30 秒',
      60: '1 分钟',
      300: '5 分钟',
      900: '15 分钟',
      3600: '1 小时',
    };
    final chosen = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('慢速模式', style: TextStyle(fontWeight: FontWeight.w700))),
            for (final entry in options.entries)
              ListTile(
                title: Text(entry.value),
                trailing: (_data?.slowModeSeconds ?? 0) == entry.key
                    ? const Icon(Icons.check_rounded)
                    : null,
                onTap: () => Navigator.of(sheetContext).pop(entry.key),
              ),
          ],
        ),
      ),
    );
    if (chosen == null) return;
    await _run(
      () => widget.account.setChatSlowMode(widget.chatId, chosen),
      '慢速模式已更新',
    );
  }

  Future<void> _chooseHistoryTtl() async {
    const options = <int, String>{
      0: '关闭',
      86400: '1 天',
      604800: '7 天',
      2592000: '30 天',
    };
    final chosen = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('自动删除消息', style: TextStyle(fontWeight: FontWeight.w700))),
            for (final entry in options.entries)
              ListTile(
                title: Text(entry.value),
                trailing: (_data?.historyTtl ?? 0) == entry.key
                    ? const Icon(Icons.check_rounded)
                    : null,
                onTap: () => Navigator.of(sheetContext).pop(entry.key),
              ),
          ],
        ),
      ),
    );
    if (chosen == null) return;
    await _run(
      () => widget.account.setChatHistoryTtl(widget.chatId, chosen),
      '自动删除时间已更新',
    );
  }

  String _ttlLabel(int seconds) {
    switch (seconds) {
      case 86400:
        return '1 天';
      case 604800:
        return '7 天';
      case 2592000:
        return '30 天';
      default:
        return seconds <= 0 ? '关闭' : '$seconds 秒';
    }
  }

  String _slowLabel(int seconds) {
    switch (seconds) {
      case 10:
        return '10 秒';
      case 30:
        return '30 秒';
      case 60:
        return '1 分钟';
      case 300:
        return '5 分钟';
      case 900:
        return '15 分钟';
      case 3600:
        return '1 小时';
      default:
        return seconds <= 0 ? '关闭' : '$seconds 秒';
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final data = _data;
    final title = data?.isChannel == true ? '频道管理' : '群组管理';
    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        actions: [
          IconButton(
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
            tooltip: '刷新',
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : data == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      widget.account.lastError ?? '读取管理信息失败',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: scheme.error),
                    ),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.all(16),
                    children: [
                      Card(
                        elevation: 0,
                        color: scheme.surfaceContainerLow,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
                        child: Column(
                          children: [
                            ListTile(
                              leading: const Icon(Icons.edit_outlined),
                              title: const Text('修改名称与简介'),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: _editBasicInfo,
                            ),
                            ListTile(
                              leading: const Icon(Icons.photo_camera_back_outlined),
                              title: const Text('更换头像'),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: _changePhoto,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '邀请链接',
                              style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ),
                          TextButton.icon(
                            onPressed: _busy ? null : _createInvite,
                            icon: const Icon(Icons.add_link_rounded),
                            label: const Text('新建'),
                          ),
                        ],
                      ),
                      if (data.inviteLinks.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Text(
                            '还没有邀请链接，点「新建」生成一个。',
                            style: TextStyle(color: scheme.onSurfaceVariant),
                          ),
                        )
                      else
                        for (final link in data.inviteLinks)
                          Card(
                            elevation: 0,
                            color: scheme.surfaceContainerLow,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                            child: ListTile(
                              leading: Icon(
                                link.revoked ? Icons.link_off_rounded : Icons.link_rounded,
                                color: link.revoked ? scheme.outline : scheme.primary,
                              ),
                              title: Text(link.name.isEmpty ? link.link : link.name),
                              subtitle: Text(
                                [
                                  link.link,
                                  if (link.usageLimit > 0) '上限 ${link.usageLimit} 人',
                                  if (link.usage > 0) '已加入 ${link.usage} 人',
                                  if (link.revoked) '已撤销',
                                ].join(' · '),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    onPressed: () async {
                                      await Clipboard.setData(ClipboardData(text: link.link));
                                      _toast('邀请链接已复制');
                                    },
                                    icon: const Icon(Icons.copy_rounded),
                                    tooltip: '复制',
                                  ),
                                  if (!link.revoked)
                                    IconButton(
                                      onPressed: _busy ? null : () => _revokeInvite(link),
                                      icon: const Icon(Icons.delete_outline_rounded),
                                      tooltip: '撤销',
                                    ),
                                ],
                              ),
                            ),
                          ),
                      const SizedBox(height: 16),
                      Text(
                        '权限与显示',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 8),
                      Card(
                        elevation: 0,
                        color: scheme.surfaceContainerLow,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
                        child: Column(
                          children: [
                            ListTile(
                              leading: const Icon(Icons.timer_outlined),
                              title: const Text('慢速模式'),
                              subtitle: const Text('限制成员两次发言的间隔'),
                              trailing: Text(
                                _slowLabel(data.slowModeSeconds),
                                style: TextStyle(color: scheme.primary),
                              ),
                              onTap: _chooseSlowMode,
                            ),
                            SwitchListTile(
                              secondary: const Icon(Icons.draw_outlined),
                              title: const Text('显示发送者签名'),
                              subtitle: const Text('在频道或群组消息旁显示作者名称'),
                              value: data.signaturesEnabled,
                              onChanged: _busy
                                  ? null
                                  : (value) => _run(
                                        () => widget.account.toggleChatSignatures(widget.chatId, value),
                                        value ? '已开启签名' : '已关闭签名',
                                      ),
                            ),
                            ListTile(
                              leading: const Icon(Icons.auto_delete_outlined),
                              title: const Text('自动删除消息'),
                              subtitle: const Text('新消息到期后自动删除'),
                              trailing: Text(
                                _ttlLabel(data.historyTtl),
                                style: TextStyle(color: scheme.primary),
                              ),
                              onTap: _chooseHistoryTtl,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        '成员 · ${data.members.length}',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 8),
                      Card(
                        elevation: 0,
                        color: scheme.surfaceContainerLow,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
                        child: Column(
                          children: [
                            for (var i = 0; i < data.members.length; i++) ...[
                              if (i > 0) const Divider(height: 1, indent: 64),
                              _memberTile(data.members[i], scheme),
                            ],
                            if (data.members.isEmpty)
                              const Padding(
                                padding: EdgeInsets.all(20),
                                child: Text('没有读取到成员列表'),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 30),
                    ],
                  ),
                ),
    );
  }

  Widget _memberTile(TgChatMember member, ColorScheme scheme) {
    final initial = member.name.trim().isEmpty
        ? '?'
        : member.name.trim().substring(0, 1);
    final isOwner = member.statusLabel == '群主';
    final isAdmin = member.statusLabel == '管理员';
    final canManage = !isOwner && member.userId != widget.account.meId;
    return ListTile(
      leading: CircleAvatar(child: Text(initial)),
      title: Text(member.name),
      subtitle: Text(
        [member.username, member.statusLabel]
            .where((e) => e.isNotEmpty)
            .join(' · '),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isAdmin || isOwner)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: isOwner ? scheme.tertiaryContainer : scheme.secondaryContainer,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                member.statusLabel,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: isOwner ? scheme.onTertiaryContainer : scheme.onSecondaryContainer,
                ),
              ),
            ),
          if (canManage)
            IconButton(
              onPressed: _busy ? null : () => _showMemberMenu(member),
              icon: const Icon(Icons.more_horiz_rounded),
              tooltip: '成员操作',
            ),
        ],
      ),
    );
  }
}
