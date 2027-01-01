import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/models.dart';
import '../core/profile_models.dart';
import '../core/td_account.dart';
import 'call_page.dart';
import 'chat_management_page.dart';
import 'touch_feedback.dart';
import 'forum_pages.dart';
import 'widgets.dart';

/// 会话资料页：展示私聊资料，或群组 · 频道的简介 · 邀请链接 · 成员列表与管理入口。
class ChatInfoPage extends StatefulWidget {
  const ChatInfoPage({super.key, required this.account, required this.chatId});

  final TdAccount account;
  final int chatId;

  @override
  State<ChatInfoPage> createState() => _ChatInfoPageState();
}

class _ChatInfoPageState extends State<ChatInfoPage> {
  bool _loading = true;
  String? _error;
  TgChatInfo? _info;
  bool _busy = false;
  bool _membersLoading = false;
  final TextEditingController _memberCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _memberCtrl.dispose();
    super.dispose();
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final info = await widget.account.fetchChatInfo(widget.chatId);
    if (!mounted) return;
    setState(() {
      _info = info;
      _loading = false;
      _error = info == null ? (widget.account.lastError ?? '加载会话资料失败') : null;
    });
  }

  Future<void> _joinChat() async {
    final info = _info;
    if (info == null || _busy) return;
    setState(() => _busy = true);
    final ok = await widget.account.joinChatById(widget.chatId);
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      await _load();
      if (!mounted) return;
      _snack(info.isChannel ? '已加入频道' : '已加入群组');
    } else {
      _snack(widget.account.lastError ?? '加入失败');
    }
  }

  Future<void> _loadMoreMembers() async {
    final info = _info;
    if (info == null || _membersLoading || info.supergroupId <= 0) return;
    setState(() => _membersLoading = true);
    try {
      final page = await widget.account.loadSupergroupMembersPage(
        info.supergroupId,
        offset: info.membersNextOffset,
        limit: 200,
      );
      if (!mounted) return;
      final seen = info.members.map((member) => member.userId).toSet();
      final added = page.members
          .where((member) => seen.add(member.userId))
          .toList();
      setState(() {
        info.members.addAll(added);
        if (page.totalCount > info.memberCount) {
          info.memberCount = page.totalCount;
        }
        info.membersNextOffset = page.nextOffset;
        info.hasMoreMembers = page.hasMore;
      });
    } catch (e) {
      _snack(widget.account.lastError ?? '加载成员失败');
    } finally {
      if (mounted) setState(() => _membersLoading = false);
    }
  }

  Future<void> _copy(String text, String label) async {
    if (text.trim().isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text.trim()));
    _snack('已复制$label');
  }

  Future<void> _toggleBlock() async {
    final info = _info;
    if (info == null || _busy) return;
    final blocking = !info.isBlocked;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(blocking ? '拉黑用户' : '解除拉黑'),
        content: Text(
          blocking
              ? '拉黑「${info.title}」后，对方将无法给你发消息或打电话。'
              : '解除拉黑后，对方可以重新给你发消息。',
        ),
        actions: [
          TextButton(
            onPressed: TouchFeedback.onTap(() => Navigator.pop(ctx, false)),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: TouchFeedback.onTap(() => Navigator.pop(ctx, true)),
            child: Text(blocking ? '拉黑' : '解除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    final done = await widget.account.setUserBlocked(widget.chatId, blocking);
    if (!mounted) return;
    setState(() => _busy = false);
    if (done) {
      await _load();
      if (!mounted) return;
      _snack(blocking ? '已拉黑该用户' : '已解除拉黑');
    } else {
      _snack(widget.account.lastError ?? '操作失败');
    }
  }

  Future<void> _openCall({bool video = false}) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CallPage(
          account: widget.account,
          userId: widget.chatId,
          video: video,
        ),
      ),
    );
  }

  Future<void> _openManagement() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            ChatManagementPage(account: widget.account, chatId: widget.chatId),
      ),
    );
    if (!mounted) return;
    await _load();
  }

  Future<void> _setMuted(TgChat chat, int muteForSeconds) async {
    var ok = false;
    try {
      await widget.account.setChatMutedFor(chat.id, muteForSeconds);
      ok = true;
    } catch (e) {
      if (mounted) {
        _snack(e.toString().replaceFirst('Exception: ', ''));
      }
    }
    if (!mounted || !ok) return;
    if (muteForSeconds <= 0) {
      _snack('已关闭免打扰');
    } else {
      _snack('已开启免打扰');
    }
  }

  Future<void> _pickMuteDuration(TgChat chat) async {
    final picked = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 420),
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
                  child: Row(
                    children: [
                      Icon(
                        Icons.notifications_off_outlined,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: Text(
                          '免打扰时长',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                for (final item in chatMuteDurations)
                  ListTile(
                    title: Text(item.$1),
                    trailing: item.$2 == chatMuteForeverSeconds
                        ? const Icon(Icons.all_inclusive_rounded)
                        : null,
                    onTap: TouchFeedback.onTap(
                      () => Navigator.pop(ctx, item.$2),
                    ),
                  ),
                if (chat.isMuted)
                  ListTile(
                    leading: Icon(
                      Icons.notifications_active_outlined,
                      color: scheme.primary,
                    ),
                    title: const Text('关闭免打扰'),
                    onTap: TouchFeedback.onTap(() => Navigator.pop(ctx, 0)),
                  ),
              ],
            ),
          ),
        );
      },
    );
    if (!mounted || picked == null) return;
    await _setMuted(chat, picked);
  }

  Future<void> _setShowPreview(TgChat chat, bool showPreview) async {
    try {
      await widget.account.setChatShowPreview(chat.id, showPreview);
      if (mounted) {
        _snack(showPreview ? '已开启消息预览' : '已关闭消息预览');
      }
    } catch (e) {
      if (mounted) {
        _snack(e.toString().replaceFirst('Exception: ', ''));
      }
    }
  }

  Future<void> _editProfile() async {
    final info = _info;
    if (info == null) return;
    final titleCtrl = TextEditingController(text: info.title);
    final descCtrl = TextEditingController(text: info.description);
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('编辑资料'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: titleCtrl,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '名称',
                prefixIcon: Icon(Icons.title_rounded),
              ),
            ),
            const SizedBox(height: 12),
            MultilineIconTextField(
              controller: descCtrl,
              labelText: '简介',
              icon: Icons.notes_rounded,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: TouchFeedback.onTap(() => Navigator.pop(ctx, false)),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: TouchFeedback.onTap(() => Navigator.pop(ctx, true)),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (result != true || !mounted) {
      titleCtrl.dispose();
      descCtrl.dispose();
      return;
    }
    if (titleCtrl.text.trim().isEmpty) {
      _snack('名称不能为空');
      titleCtrl.dispose();
      descCtrl.dispose();
      return;
    }
    setState(() => _busy = true);
    final ok = await widget.account.updateChatProfile(
      widget.chatId,
      title: titleCtrl.text,
      description: descCtrl.text,
    );
    final err = widget.account.lastError;
    titleCtrl.dispose();
    descCtrl.dispose();
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      _snack('会话资料已更新');
      await _load();
    } else {
      _snack(err ?? '保存失败');
    }
  }

  Future<void> _createInviteLink() async {
    if (_busy) return;
    setState(() => _busy = true);
    final link = await widget.account.createInviteLinkForChat(widget.chatId);
    final err = widget.account.lastError;
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (link != null && _info != null) {
        _info!.inviteLink = link;
      }
    });
    if (link != null) {
      _snack('已生成新的邀请链接');
    } else {
      _snack(err ?? '生成邀请链接失败');
    }
  }

  Future<void> _addMember() async {
    if (_busy) return;
    final username = _memberCtrl.text.trim();
    if (username.isEmpty) {
      _snack('请输入对方用户名');
      return;
    }
    setState(() => _busy = true);
    final ok = await widget.account.addMemberByUsername(
      widget.chatId,
      username,
    );
    final err = widget.account.lastError;
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      _memberCtrl.clear();
      _snack('已添加成员');
      await _load();
    } else {
      _snack(err ?? '添加成员失败');
    }
  }

  Future<void> _leaveChat() async {
    final info = _info;
    final chat = widget.account.chats[widget.chatId];
    if (info == null || chat == null) return;
    final label = chat.isChannel ? '退出频道' : '退出群组';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(label),
        content: Text('退出「${chat.title}」后将不再接收该会话的消息，确定继续吗？'),
        actions: [
          TextButton(
            onPressed: TouchFeedback.onTap(() => Navigator.pop(ctx, false)),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: TouchFeedback.onTap(() => Navigator.pop(ctx, true)),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            child: Text(label),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    final left = await widget.account.leaveChatById(widget.chatId);
    final err = widget.account.lastError;
    if (!mounted) return;
    setState(() => _busy = false);
    if (left) {
      _snack('已$label');
      Navigator.of(context).pop(true);
    } else {
      _snack(err ?? '$label失败');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('会话资料'),
        actions: [
          if (_info != null)
            IconButton(
              tooltip: '刷新',
              onPressed: TouchFeedback.onTap(_busy ? null : _load),
              icon: const Icon(Icons.refresh_rounded),
            ),
        ],
      ),
      body: AnimatedBuilder(
        animation: widget.account,
        builder: (context, _) {
          if (_loading) {
            return const Center(child: CircularProgressIndicator());
          }
          if (_error != null) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      size: 42,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 14),
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: TouchFeedback.onTap(_load),
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('重试'),
                    ),
                  ],
                ),
              ),
            );
          }
          final info = _info;
          if (info == null) return const SizedBox.shrink();
          final chat = widget.account.chats[widget.chatId];
          final scheme = Theme.of(context).colorScheme;
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: RefreshIndicator(
                onRefresh: _load,
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                  children: [
                    _buildHeader(info, chat),
                    if (chat != null && !info.isSelf) ...[
                      const SizedBox(height: 12),
                      _buildNotificationCard(chat),
                    ],
                    if (chat?.isForum == true) ...[
                      const SizedBox(height: 12),
                      SizedBox(
                        height: 46,
                        child: FilledButton.tonalIcon(
                          onPressed: TouchFeedback.onTap(() {
                            Navigator.of(context).push(MaterialPageRoute(
                              builder: (_) => ForumTopicsPage(
                                account: widget.account,
                                chatId: widget.chatId,
                                title: info.title.isNotEmpty ? info.title : (chat?.title ?? '群组'),
                              ),
                            ));
                          }),
                          icon: const Icon(Icons.forum_rounded),
                          label: const Text('浏览话题'),
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    if (!info.isChannel && chat?.isPrivate == true) ...[
                      _buildPrivateInfoCard(info),
                      if (!info.isSelf) ...[
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: SizedBox(
                                height: 46,
                                child: FilledButton.tonalIcon(
                                  onPressed: TouchFeedback.onTap(
                                    () => _openCall(),
                                  ),
                                  icon: const Icon(Icons.call_rounded),
                                  label: const Text('语音通话'),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: SizedBox(
                                height: 46,
                                child: FilledButton.tonalIcon(
                                  onPressed: TouchFeedback.onTap(
                                    () => _openCall(video: true),
                                  ),
                                  icon: const Icon(Icons.videocam_rounded),
                                  label: const Text('视频通话'),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          height: 46,
                          child: OutlinedButton.icon(
                            onPressed: TouchFeedback.onTap(
                              _busy ? null : _toggleBlock,
                            ),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: scheme.error,
                              side: BorderSide(
                                color: scheme.error.withValues(alpha: 0.55),
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            icon: Icon(
                              info.isBlocked
                                  ? Icons.lock_open_rounded
                                  : Icons.block_rounded,
                            ),
                            label: Text(info.isBlocked ? '解除拉黑' : '拉黑用户'),
                          ),
                        ),
                      ],
                      const SizedBox(height: 14),
                    ],
                    if (chat?.isGroup == true || chat?.isChannel == true) ...[
                      _buildDescriptionCard(info),
                      if (info.canManage) ...[
                        const SizedBox(height: 12),
                        SizedBox(
                          height: 46,
                          child: FilledButton.tonalIcon(
                            onPressed: TouchFeedback.onTap(
                              _busy ? null : _openManagement,
                            ),
                            icon: const Icon(
                              Icons.admin_panel_settings_outlined,
                            ),
                            label: Text(chat!.isChannel ? '频道管理' : '群组管理'),
                          ),
                        ),
                      ],
                      const SizedBox(height: 14),
                      _buildInviteCard(info),
                      const SizedBox(height: 14),
                      if (info.canManage) ...[
                        _buildAddMemberCard(),
                        const SizedBox(height: 14),
                      ],
                      _buildMembersCard(info),
                    ],
                    if (!info.isMember && chat != null) ...[
                      const SizedBox(height: 14),
                      SizedBox(
                        height: 46,
                        child: FilledButton.icon(
                          onPressed: TouchFeedback.onTap(
                            _busy ? null : _joinChat,
                          ),
                          icon: const Icon(Icons.group_add_rounded),
                          label: Text(info.isChannel ? '加入频道' : '加入群组'),
                        ),
                      ),
                    ],
                    if (info.isMember && !info.isSelf && chat != null) ...[
                      const SizedBox(height: 6),
                      SizedBox(
                        height: 48,
                        child: OutlinedButton.icon(
                          onPressed: TouchFeedback.onTap(
                            _busy ? null : _leaveChat,
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: scheme.error,
                            side: BorderSide(
                              color: scheme.error.withValues(alpha: 0.55),
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          icon: const Icon(Icons.logout_rounded),
                          label: Text(chat.isChannel ? '退出频道' : '退出群组'),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _card({required Widget child, EdgeInsets? padding}) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: padding ?? const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: child,
    );
  }

  Widget _buildHeader(TgChatInfo info, TgChat? chat) {
    final scheme = Theme.of(context).colorScheme;
    final avatarPath = chat?.photoPath ?? '';
    final subtitle = info.typeLabel;
    return _card(
      padding: const EdgeInsets.all(20),
      child: Column(
        children: [
          CircleAvatarName(name: info.title, size: 76, imagePath: avatarPath),
          const SizedBox(height: 12),
          Text(
            info.title,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 4),
          Text(
            info.memberCount > 0
                ? '$subtitle · ${info.memberCount} 位成员'
                : subtitle,
            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
          ),
          if (info.username.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              info.username,
              style: TextStyle(
                fontSize: 14,
                color: scheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          if (info.bio.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              info.bio,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 14, height: 1.5),
            ),
          ],
          if (info.canManage && !info.isSelf) ...[
            const SizedBox(height: 14),
            FilledButton.tonalIcon(
              onPressed: TouchFeedback.onTap(_busy ? null : _editProfile),
              icon: const Icon(Icons.edit_rounded, size: 18),
              label: const Text('编辑资料'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _row({
    required IconData icon,
    required String label,
    required String value,
    bool copy = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 19, color: scheme.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value.isEmpty ? '未设置' : value,
                  style: const TextStyle(fontSize: 14.5, height: 1.4),
                ),
              ],
            ),
          ),
          if (copy && value.isNotEmpty)
            IconButton(
              tooltip: '复制',
              onPressed: TouchFeedback.onTap(() => _copy(value, label)),
              icon: const Icon(Icons.copy_rounded, size: 18),
            ),
        ],
      ),
    );
  }

  Widget _buildNotificationCard(TgChat chat) {
    final scheme = Theme.of(context).colorScheme;
    return _card(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.notifications_outlined,
                size: 19,
                color: scheme.primary,
              ),
              const SizedBox(width: 8),
              const Text(
                '消息通知',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
            ],
          ),
          const SizedBox(height: 4),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            secondary: Icon(
              chat.isMuted
                  ? Icons.notifications_off_rounded
                  : Icons.notifications_active_outlined,
              color: scheme.onSurfaceVariant,
            ),
            title: const Text('免打扰'),
            subtitle: Text(chat.muteStatusLabel),
            value: chat.isMuted,
            onChanged: _busy
                ? null
                : (value) {
                    if (value) {
                      unawaited(_pickMuteDuration(chat));
                    } else {
                      unawaited(_setMuted(chat, 0));
                    }
                  },
          ),
          Divider(
            height: 1,
            color: scheme.outlineVariant.withValues(alpha: 0.45),
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            secondary: Icon(
              Icons.preview_rounded,
              color: scheme.onSurfaceVariant,
            ),
            title: const Text('显示消息预览'),
            subtitle: const Text('关闭后通知只显示会话名称与「收到一条新消息」'),
            value: chat.showsNotificationPreview,
            onChanged: _busy
                ? null
                : (value) => unawaited(_setShowPreview(chat, value)),
          ),
        ],
      ),
    );
  }

  Widget _buildPrivateInfoCard(TgChatInfo info) {
    return _card(
      child: Column(
        children: [
          _row(
            icon: Icons.alternate_email_rounded,
            label: '用户名',
            value: info.username,
            copy: true,
          ),
          _row(
            icon: Icons.phone_rounded,
            label: '手机号',
            value: info.phone,
            copy: true,
          ),
          _row(
            icon: Icons.info_outline_rounded,
            label: '个人简介',
            value: info.bio,
          ),
        ],
      ),
    );
  }

  Widget _buildDescriptionCard(TgChatInfo info) {
    final scheme = Theme.of(context).colorScheme;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.notes_rounded, size: 19, color: scheme.primary),
              const SizedBox(width: 8),
              const Text(
                '简介',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              if (info.canManage)
                TextButton.icon(
                  onPressed: TouchFeedback.onTap(_busy ? null : _editProfile),
                  icon: const Icon(Icons.edit_rounded, size: 16),
                  label: const Text('编辑'),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            info.description.isEmpty ? '还没有填写简介' : info.description,
            style: TextStyle(
              fontSize: 14,
              height: 1.55,
              color: info.description.isEmpty
                  ? scheme.onSurfaceVariant
                  : scheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInviteCard(TgChatInfo info) {
    final scheme = Theme.of(context).colorScheme;
    final link = info.inviteLink;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.link_rounded, size: 19, color: scheme.primary),
              const SizedBox(width: 8),
              const Text(
                '邀请链接',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (link.isEmpty)
            Text(
              '当前还没有邀请链接，管理员可以生成一个用于分享。',
              style: TextStyle(fontSize: 13.5, color: scheme.onSurfaceVariant),
            )
          else
            SelectableText(
              link,
              style: const TextStyle(fontSize: 14, height: 1.45),
            ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (link.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: TouchFeedback.onTap(() => _copy(link, '邀请链接')),
                  icon: const Icon(Icons.copy_rounded, size: 17),
                  label: const Text('复制链接'),
                ),
              if (info.canManage)
                FilledButton.tonalIcon(
                  onPressed: TouchFeedback.onTap(
                    _busy ? null : _createInviteLink,
                  ),
                  icon: const Icon(Icons.add_link_rounded, size: 18),
                  label: Text(link.isEmpty ? '生成邀请链接' : '重新生成'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAddMemberCard() {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '添加成员',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _memberCtrl,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _addMember(),
                  decoration: const InputDecoration(
                    hintText: '输入对方用户名',
                    prefixIcon: Icon(Icons.alternate_email_rounded),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: TouchFeedback.onTap(_busy ? null : _addMember),
                child: const Text('添加'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildMembersCard(TgChatInfo info) {
    final scheme = Theme.of(context).colorScheme;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.group_rounded, size: 19, color: scheme.primary),
              const SizedBox(width: 8),
              const Text(
                '成员',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
              const SizedBox(width: 6),
              if (info.memberCount > 0)
                Text(
                  info.members.isNotEmpty &&
                          info.members.length < info.memberCount
                      ? '${info.members.length} / ${info.memberCount}'
                      : '${info.memberCount}',
                  style: TextStyle(
                    fontSize: 13.5,
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (info.members.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                '暂无成员列表，或当前账号没有查看成员的权限。',
                style: TextStyle(
                  fontSize: 13.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            )
          else
            ...info.members.map((m) {
              final avatarPath =
                  widget.account.users[m.userId]?.photoPath ?? m.photoPath;
              final secondary = [
                if (m.username.isNotEmpty) m.username,
                if (m.statusLabel.isNotEmpty) m.statusLabel,
              ].join(' · ');
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    CircleAvatarName(
                      name: m.name,
                      size: 40,
                      imagePath: avatarPath,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            m.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (secondary.isNotEmpty)
                            Text(
                              secondary,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            }),
          if (info.hasMoreMembers) ...[
            const SizedBox(height: 8),
            Center(
              child: TextButton.icon(
                onPressed: TouchFeedback.onTap(
                  _membersLoading ? null : _loadMoreMembers,
                ),
                icon: _membersLoading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.expand_more_rounded),
                label: Text(_membersLoading ? '正在加载成员' : '加载更多成员'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
