import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/models.dart';
import '../core/qr_scanner.dart';
import '../core/td_account.dart';
import '../core/telegram_link.dart';
import '../core/telegram_link_service.dart';
import 'adaptive_layout.dart';
import 'chat_view.dart';
import 'forum_pages.dart';
import 'message_menu.dart';
import 'touch_feedback.dart';
import 'widgets.dart';

String connectionStateLabel(String state) {
  switch (state) {
    case 'connectionStateReady':
      return '已连接';
    case 'connectionStateConnecting':
      return '连接中';
    case 'connectionStateUpdating':
      return '同步中';
    case 'connectionStateWaitingForNetwork':
      return '等待网络';
    case 'connectionStateConnectingToProxy':
      return '连接代理中';
    default:
      return '离线';
  }
}

/// 聊天页标题行：连接状态胶囊内联放在标题与新建按钮之间，不额外占用一行，
/// 连接中 / 等待网络 / 连接代理时不会把搜索框与会话列表往下推。
class ChatsListHeader extends StatelessWidget {
  const ChatsListHeader({
    super.key,
    required this.connectionState,
    required this.onQuickMenu,
    this.onMarkAllRead,
    this.hasUnread = false,
  });

  final String connectionState;
  final ValueChanged<BuildContext> onQuickMenu;
  final VoidCallback? onMarkAllRead;
  final bool hasUnread;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final connected =
        connectionState == 'connectionStateReady' ||
        connectionState == 'connectionStateUpdating';
    return AppPageHeader(
      title: '聊天',
      trailing: [
        if (!connected)
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 140),
            child: Container(
              key: const ValueKey('connection-status-pill'),
              margin: const EdgeInsets.only(right: 4),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: const BoxDecoration(
                      color: Color(0xFFE0A030),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      connectionStateLabel(connectionState),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (onMarkAllRead != null)
          IconButton(
            key: const ValueKey('mark-all-read'),
            tooltip: '一键已读',
            onPressed: hasUnread ? onMarkAllRead : null,
            icon: const Icon(Icons.done_all_rounded),
          ),
        Builder(
          builder: (buttonContext) => IconButton(
            tooltip: '新建与快捷操作',
            onPressed: () => onQuickMenu(buttonContext),
            icon: const Icon(Icons.add_circle_outline_rounded),
          ),
        ),
      ],
    );
  }
}

class ChatsPage extends StatefulWidget {
  const ChatsPage({
    super.key,
    required this.state,
    required this.account,
    required this.selectedChatId,
    this.focusMessageId,
    required this.onSelect,
    this.swipeHandle,
  });

  final AppState state;
  final TdAccount account;
  final int? selectedChatId;

  /// 从 t.me/频道/帖子 等链接进入时要定位的消息 id。
  final int? focusMessageId;

  /// 选中会话；传 null 表示回到会话列表（窄屏返回时用）。
  final ValueChanged<int?> onSelect;

  /// 由首页注入的页签边界快照，横滑未到首尾时由本页筛选页签消费。
  final SwipeEdgeHandle? swipeHandle;

  @override
  State<ChatsPage> createState() => _ChatsPageState();
}

class _ChatsPageState extends State<ChatsPage> {
  final TextEditingController _searchCtrl = TextEditingController();
  final ScrollController _listCtrl = ScrollController();
  double _savedListOffset = 0;
  bool _restoreListOffset = false;
  String _filter = 'all';
  String _query = '';
  bool _autoSelected = false;
  bool _archiveOpen = false;

  static const _filters = <List<String>>[
    ['all', '全部'],
    ['unread', '未读'],
    ['private', '私聊'],
    ['group', '群组'],
    ['channel', '频道'],
  ];

  @override
  void initState() {
    super.initState();
    _listCtrl.addListener(_rememberListOffset);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(widget.state.account?.loadStories());
    });
  }

  @override
  void didUpdateWidget(covariant ChatsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final wasOpen = oldWidget.selectedChatId != null;
    final isOpen = widget.selectedChatId != null;
    if (!wasOpen && isOpen) {
      if (_listCtrl.hasClients) _savedListOffset = _listCtrl.offset;
      _restoreListOffset = true;
    }
  }

  void _rememberListOffset() {
    if (_listCtrl.hasClients) _savedListOffset = _listCtrl.offset;
  }

  @override
  void dispose() {
    _listCtrl.removeListener(_rememberListOffset);
    _listCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _switchFilter(int index) {
    if (index < 0 || index >= _filters.length) return;
    final next = _filters[index][0];
    if (next == _filter) return;
    setState(() => _filter = next);
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<String?> _promptText({
    required String title,
    required String hint,
  }) async {
    final ctrl = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textInputAction: TextInputAction.done,
          decoration: InputDecoration(hintText: hint),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return (result == null || result.isEmpty) ? null : result;
  }

  void _openCreatedChat(int id) {
    if (_archiveOpen) setState(() => _archiveOpen = false);
    // 会话历史由 ChatView.initState 统一加载，这里只切换选中会话，避免同一会话重复请求。
    widget.onSelect(id);
  }

  Future<void> _showChatActions(
    TdAccount acc,
    TgChat chat, {
    Offset? globalPosition,
  }) async {
    final read = chat.hasUnread;
    final actions = <(String, String, IconData)>[
      (
        'pin',
        chat.pinned ? '取消置顶' : '置顶会话',
        chat.pinned ? Icons.push_pin_outlined : Icons.push_pin_rounded,
      ),
      (
        'mute',
        chat.isMuted ? '关闭免打扰' : '开启免打扰',
        chat.isMuted
            ? Icons.notifications_active_outlined
            : Icons.notifications_off_outlined,
      ),
      (
        'read',
        read ? '标记为已读' : '标记为未读',
        read ? Icons.mark_chat_read_outlined : Icons.mark_chat_unread_outlined,
      ),
      (
        'archive',
        chat.isArchived ? '取消归档' : '归档',
        chat.isArchived ? Icons.unarchive_outlined : Icons.archive_outlined,
      ),
      ('delete', '删除会话', Icons.delete_outline_rounded),
    ];
    String? action;
    if (globalPosition != null) {
      // 桌面端鼠标右键：贴着指针弹出操作菜单，越界自动翻到左侧或上方。
      FocusScope.of(context).unfocus();
      final overlayBox =
          Overlay.of(context).context.findRenderObject() as RenderBox?;
      final overlaySize = overlayBox?.size ?? MediaQuery.sizeOf(context);
      final point = overlayBox?.globalToLocal(globalPosition) ?? globalPosition;
      action = await showMessageActionMenu(
        context: context,
        overlaySize: overlaySize,
        position: placeMessageMenu(
          overlaySize: overlaySize,
          anchor: point,
          itemCount: actions.length,
          alignToPointer: true,
        ),
        items: [
          for (final item in actions)
            MessageActionItem(
              value: item.$1,
              label: item.$2,
              icon: item.$3,
              destructive: item.$1 == 'delete',
            ),
        ],
      );
    } else {
      action = await showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        builder: (ctx) {
          final scheme = Theme.of(ctx).colorScheme;
          return SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: CircleAvatarName(
                    name: chat.title,
                    size: 40,
                    imagePath: chat.photoPath,
                  ),
                  title: Text(
                    chat.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                const Divider(height: 1),
                for (final item in actions)
                  ListTile(
                    leading: Icon(
                      item.$3,
                      color: item.$1 == 'delete'
                          ? scheme.error
                          : scheme.onSurfaceVariant,
                    ),
                    title: Text(
                      item.$2,
                      style: TextStyle(
                        color: item.$1 == 'delete' ? scheme.error : null,
                      ),
                    ),
                    onTap: TouchFeedback.onTap(
                      () => Navigator.pop(ctx, item.$1),
                      haptic: item.$1 == 'delete'
                          ? TouchHaptic.heavy
                          : TouchHaptic.selection,
                    ),
                  ),
              ],
            ),
          );
        },
      );
    }
    if (!mounted || action == null) return;
    try {
      switch (action) {
        case 'pin':
          await acc.toggleChatPinned(chat.id, !chat.pinned);
          break;
        case 'mute':
          await acc.toggleChatMuted(chat.id, !chat.isMuted);
          break;
        case 'read':
          await acc.setChatMarkedUnread(chat.id, !read);
          break;
        case 'archive':
          final archive = !chat.isArchived;
          await acc.toggleChatArchived(chat.id, archive);
          if (mounted && _archiveOpen && acc.archivedChatCount == 0) {
            setState(() => _archiveOpen = false);
          }
          break;
        case 'delete':
          final ok = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('删除会话'),
              content: Text('将删除与「${chat.title}」的本机聊天记录，不会撤回对方消息。'),
              actions: [
                TextButton(
                  onPressed: TouchFeedback.onTap(
                    () => Navigator.pop(ctx, false),
                  ),
                  child: const Text('取消'),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: Theme.of(ctx).colorScheme.error,
                    foregroundColor: Theme.of(ctx).colorScheme.onError,
                  ),
                  onPressed: TouchFeedback.onTap(
                    () => Navigator.pop(ctx, true),
                    haptic: TouchHaptic.heavy,
                  ),
                  child: const Text('删除'),
                ),
              ],
            ),
          );
          if (ok != true) return;
          await acc.deleteChat(chat.id);
          if (!mounted) return;
          if (widget.selectedChatId == chat.id) widget.onSelect(null);
          if (_archiveOpen && acc.archivedChatCount == 0) {
            setState(() => _archiveOpen = false);
          }
          _snack('已删除会话');
          break;
      }
    } catch (e) {
      _snack('操作失败：${e.toString().replaceFirst('Exception: ', '')}');
    }
  }

  Future<void> _addFriend(TdAccount acc) async {
    final username = await _promptText(title: '加好友', hint: '@用户名或 t.me 链接');
    if (username == null) return;
    final id = await acc.searchPublicChatByUsername(username);
    if (!mounted) return;
    if (id == null) {
      _snack(acc.lastError ?? '未找到该用户');
    } else {
      _openCreatedChat(id);
    }
  }

  Future<void> _createChat(TdAccount acc, {required bool channel}) async {
    final title = await _promptText(
      title: channel ? '新建频道' : '新建群组',
      hint: channel ? '频道名称' : '群组名称',
    );
    if (title == null) return;
    final id = await acc.createGroupOrChannel(title, isChannel: channel);
    if (!mounted) return;
    if (id == null) {
      _snack(acc.lastError ?? '创建失败');
    } else {
      _openCreatedChat(id);
    }
  }

  Future<void> _createSecretChat(TdAccount acc) async {
    final username = await _promptText(
      title: '新建私密聊天',
      hint: '对方用户名 @username',
    );
    if (username == null) return;
    final id = await acc.createSecretChatWithUsername(username);
    if (!mounted) return;
    if (id == null) {
      _snack(acc.lastError ?? '创建私密聊天失败');
    } else {
      _openCreatedChat(id);
    }
  }

  Future<void> _editChatList(TdAccount acc) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        child: SizedBox(
          width: 420,
          height: 520,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 12, 8),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '编辑会话列表',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(ctx),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: AnimatedBuilder(
                  animation: acc,
                  builder: (context, _) {
                    final all = acc.sortedChats(query: '', filter: 'all');
                    if (all.isEmpty) {
                      return const Center(
                        child: Text('暂无会话', style: TextStyle(fontSize: 15)),
                      );
                    }
                    return ListView.builder(
                      itemCount: all.length,
                      itemBuilder: (context, i) {
                        final chat = all[i];
                        return CheckboxListTile(
                          value: chat.pinned,
                          title: Text(
                            chat.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          secondary: CircleAvatarName(
                            name: chat.title,
                            size: 36,
                            imagePath: chat.photoPath,
                          ),
                          onChanged: (v) async {
                            try {
                              await acc.toggleChatPinned(chat.id, v ?? false);
                            } catch (e) {
                              if (mounted)
                                _snack(
                                  '置顶状态修改失败：${e.toString().replaceFirst('Exception: ', '')}',
                                );
                            }
                          },
                        );
                      },
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '勾选会话即可置顶，取消勾选恢复普通排序',
                    style: TextStyle(
                      fontSize: 14,
                      color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _scanQr(TdAccount acc) async {
    if (!QrScanner.cameraSupported) {
      _snack('当前平台不支持相机扫码');
      return;
    }
    final text = await QrScanner.scan();
    if (text == null || text.isEmpty || !mounted) return;
    final loginLink = parseTelegramLoginLink(text);
    if (loginLink != null) {
      await _confirmDesktopLogin(acc, loginLink);
      return;
    }
    final handled = await TelegramLinks.instance.open(text);
    if (!handled && mounted) _snack('未识别到 Telegram 链接');
  }

  Future<void> _confirmDesktopLogin(TdAccount acc, String link) async {
    if (acc.demo) {
      _snack('演示模式不支持关联桌面设备');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认登录电脑端'),
        content: const Text('扫描到电脑端登录二维码，确认后这台电脑将登录你的 Telegram 账号。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认登录'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await acc.invokeChecked('confirmQrCodeAuthentication', {
        'link': link,
      }, const Duration(seconds: 25));
      if (mounted) _snack('已确认登录电脑端');
    } catch (e) {
      if (mounted) {
        _snack('确认登录失败：${e.toString().replaceFirst('Exception: ', '')}');
      }
    }
  }

  Future<void> _showQuickMenu(BuildContext anchorContext, TdAccount acc) async {
    final overlay =
        Overlay.of(anchorContext).context.findRenderObject() as RenderBox;
    final box = anchorContext.findRenderObject() as RenderBox;
    final bottomRight = box.localToGlobal(
      box.size.bottomRight(Offset.zero),
      ancestor: overlay,
    );
    const menuWidth = 240.0;
    final left = (bottomRight.dx - menuWidth).clamp(
      8.0,
      overlay.size.width - menuWidth - 8,
    );
    final position = RelativeRect.fromLTRB(
      left,
      bottomRight.dy + 4,
      overlay.size.width - bottomRight.dx,
      0,
    );
    final scheme = Theme.of(anchorContext).colorScheme;
    const items = [
      ('friend', '加好友', Icons.person_add_alt_1_rounded),
      ('group', '新建群组', Icons.group_add_outlined),
      ('channel', '新建频道', Icons.campaign_outlined),
      ('secret', '新建私密聊天', Icons.lock_outline_rounded),
      ('edit', '编辑会话列表', Icons.edit_outlined),
      ('scan', '扫一扫', Icons.qr_code_scanner_rounded),
    ];
    final picked = await showMenu<String>(
      context: anchorContext,
      position: position,
      color: scheme.surfaceContainerHigh,
      surfaceTintColor: Colors.transparent,
      elevation: 8,
      popUpAnimationStyle: AnimationStyle.noAnimation,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      constraints: const BoxConstraints(
        minWidth: menuWidth,
        maxWidth: menuWidth,
      ),
      items: [
        for (final item in items)
          PopupMenuItem<String>(
            value: item.$1,
            height: 50,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Icon(item.$3, size: 22, color: scheme.primary),
                const SizedBox(width: 14),
                Text(
                  item.$2,
                  style: const TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
    if (!mounted || picked == null) return;
    switch (picked) {
      case 'friend':
        await _addFriend(acc);
        break;
      case 'group':
        await _createChat(acc, channel: false);
        break;
      case 'channel':
        await _createChat(acc, channel: true);
        break;
      case 'secret':
        await _createSecretChat(acc);
        break;
      case 'edit':
        await _editChatList(acc);
        break;
      case 'scan':
        await _scanQr(acc);
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final acc = widget.account;
    final chats = acc.sortedChats(query: _query, filter: _filter);
    final filterIndex = _filters.indexWhere((f) => f[0] == _filter);
    widget.swipeHandle?.update(
      index: filterIndex,
      length: _filters.length,
      active: true,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        // 桌面（Windows/Linux）两栏；手机（Android）窄屏与矮横屏单栏：列表 ⇄ 聊天页
        final narrow = useCompactSinglePane(context, constraints);
        final hasChat =
            widget.selectedChatId != null &&
            acc.chats.containsKey(widget.selectedChatId);

        if (!narrow &&
            !_archiveOpen &&
            !_autoSelected &&
            widget.selectedChatId == null &&
            chats.isNotEmpty) {
          _autoSelected = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) widget.onSelect(chats.first.id);
          });
        }

        final list = _buildChatList(context, scheme, acc, chats);

        if (narrow) {
          if (!hasChat && _restoreListOffset) {
            _restoreListOffset = false;
            final target = _savedListOffset;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || !_listCtrl.hasClients) return;
              final max = _listCtrl.position.maxScrollExtent;
              final offset = target.clamp(0.0, max);
              if ((_listCtrl.offset - offset).abs() > 0.5) {
                _listCtrl.jumpTo(offset);
              }
            });
          }
          final Widget child;
          if (!hasChat) {
            child = KeyedSubtree(
              key: const ValueKey('chat-list'),
              child: HorizontalSwipeListener(
                onSwipe: (delta) => _switchFilter(filterIndex + delta),
                child: list,
              ),
            );
          } else {
            final selectedChat = acc.chats[widget.selectedChatId];
            final selectedTitle = (selectedChat?.title ?? '').trim();
            child = PopScope(
              key: ValueKey(
                'chat-page-${widget.selectedChatId}-${widget.focusMessageId ?? 0}',
              ),
              canPop: false,
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop) widget.onSelect(null);
              },
              child: selectedChat?.isForum == true
                  ? ForumTopicsPage(
                      account: acc,
                      chatId: widget.selectedChatId!,
                      title: selectedTitle.isEmpty ? '群组' : selectedTitle,
                      onBack: () => widget.onSelect(null),
                    )
                  : ChatView(
                      state: widget.state,
                      account: acc,
                      chatId: widget.selectedChatId!,
                      focusMessageId: widget.focusMessageId,
                      onBack: () => widget.onSelect(null),
                      onOpenChat: widget.onSelect,
                    ),
            );
          }
          return child;
        }

        final Widget rightPane;
        if (!hasChat) {
          rightPane = KeyedSubtree(
            key: const ValueKey('chat-empty'),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.chat_bubble_outline_rounded,
                    size: 56,
                    color: scheme.outline,
                  ),
                  const SizedBox(height: 14),
                  Text(
                    '选择一个会话开始聊天',
                    style: TextStyle(
                      fontSize: 15,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          );
        } else {
          final selectedChat = acc.chats[widget.selectedChatId];
          final selectedTitle = (selectedChat?.title ?? '').trim();
          rightPane = selectedChat?.isForum == true
              ? ForumTopicsPage(
                  key: ValueKey(
                    'forum-page-${widget.selectedChatId}-${widget.focusMessageId ?? 0}',
                  ),
                  account: acc,
                  chatId: widget.selectedChatId!,
                  title: selectedTitle.isEmpty ? '群组' : selectedTitle,
                )
              : ChatView(
                  key: ValueKey(
                    'chat-page-${widget.selectedChatId}-${widget.focusMessageId ?? 0}',
                  ),
                  state: widget.state,
                  account: acc,
                  chatId: widget.selectedChatId!,
                  focusMessageId: widget.focusMessageId,
                  onLeftChat: () => widget.onSelect(null),
                  onOpenChat: widget.onSelect,
                );
        }

        return HorizontalSwipeListener(
          onSwipe: (delta) => _switchFilter(filterIndex + delta),
          child: Row(
            children: [
              SizedBox(width: 348, child: list),
              const VerticalDivider(width: 1),
              Expanded(child: rightPane),
            ],
          ),
        );
      },
    );
  }

  Widget _buildChatList(
    BuildContext context,
    ColorScheme scheme,
    TdAccount acc,
    List<TgChat> chats,
  ) {
    final filterIndex = _filters.indexWhere((f) => f[0] == _filter);
    final archivedChats = acc.sortedArchivedChats(
      query: _query,
      filter: _filter,
    );
    final visibleChats = _archiveOpen ? archivedChats : chats;
    return Column(
      children: [
        if (_archiveOpen)
          SizedBox(
            height: 70,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 18, 20, 10),
              child: Row(
                children: [
                  IconButton(
                    tooltip: '返回会话列表',
                    onPressed: () => setState(() => _archiveOpen = false),
                    icon: const Icon(Icons.arrow_back_rounded),
                  ),
                  const SizedBox(width: 4),
                  const Text(
                    '已归档',
                    style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
                  ),
                  const Spacer(),
                  Text(
                    '${archivedChats.length} 个会话',
                    style: TextStyle(
                      fontSize: 13,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          ChatsListHeader(
            connectionState: acc.connectionState,
            onQuickMenu: (ctx) => _showQuickMenu(ctx, acc),
            hasUnread: acc.chats.values.any((chat) => chat.hasUnread),
            onMarkAllRead: () => unawaited(acc.markAllChatsRead()),
          ),
        if (!_archiveOpen) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (v) => setState(() => _query = v),
              decoration: const InputDecoration(
                hintText: '搜索会话',
                prefixIcon: Icon(Icons.search_rounded, size: 20),
                isDense: true,
              ),
            ),
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: SlidingTabBar(
              tabs: [for (final f in _filters) f[1]],
              index: filterIndex,
              onChanged: _switchFilter,
            ),
          ),
          const SizedBox(height: 8),
        ],
        const Divider(),
        if (!_archiveOpen && acc.archivedChatCount > 0) ...[
          Material(
            color: Colors.transparent,
            child: InkWell(
              key: const ValueKey('archived-chats-entry'),
              onTap: TouchFeedback.onTap(() {
                setState(() => _archiveOpen = true);
              }),
              enableFeedback: false,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 11,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.archive_outlined,
                      size: 22,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Text(
                        '已归档',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Text(
                      '${acc.archivedChatCount}',
                      style: TextStyle(
                        fontSize: 13,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      Icons.chevron_right_rounded,
                      color: scheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
          const Divider(height: 1),
        ],
        Expanded(
          child: visibleChats.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _archiveOpen
                              ? Icons.archive_outlined
                              : Icons.forum_outlined,
                          size: 44,
                          color: scheme.outline,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          _archiveOpen
                              ? '暂无已归档会话'
                              : acc.chats.isEmpty
                              ? '还没有会话\n登录并同步后，Telegram 会话会显示在这里'
                              : '没有符合条件的会话',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 14,
                            height: 1.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView.builder(
                  controller: _listCtrl,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  itemCount: visibleChats.length,
                  itemBuilder: (context, i) {
                    final chat = visibleChats[i];
                    return _ChatTile(
                      chat: chat,
                      account: acc,
                      selected: widget.selectedChatId == chat.id,
                      onTap: () {
                        if (_listCtrl.hasClients) {
                          _savedListOffset = _listCtrl.offset;
                        }
                        // 仅切换选中的会话；历史消息由 ChatView 打开时加载一次。
                        widget.onSelect(chat.id);
                      },
                      onLongPress: () => _showChatActions(acc, chat),
                      onSecondaryTapDown: (position) =>
                          _showChatActions(acc, chat, globalPosition: position),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _ChatTile extends StatelessWidget {
  const _ChatTile({
    required this.chat,
    required this.account,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
    required this.onSecondaryTapDown,
  });

  final TgChat chat;
  final TdAccount account;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final ValueChanged<Offset> onSecondaryTapDown;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (chat.photoFileId > 0 &&
        chat.photoPath.isEmpty &&
        !chat.photoRequested) {
      unawaited(account.downloadAvatar(chat));
    }
    final preview = chat.lastText.isEmpty
        ? (chat.isChannel
              ? '频道 · 暂无帖子'
              : chat.isGroup
              ? '群组 · 暂无消息'
              : '暂无消息')
        : chat.lastText;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onSecondaryTapDown: (details) =>
          onSecondaryTapDown(details.globalPosition),
      child: Material(
        color: selected
            ? scheme.secondaryContainer.withValues(alpha: 0.55)
            : Colors.transparent,
        child: InkWell(
          enableFeedback: false,
          onTap: TouchFeedback.onTap(onTap),
          onLongPress: () {
            unawaited(TouchFeedback.heavy());
            onLongPress();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                CircleAvatarName(
                  name: chat.title,
                  size: 48,
                  imagePath: chat.photoPath,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              chat.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (chat.isMuted)
                            Padding(
                              padding: const EdgeInsets.only(left: 4),
                              child: Icon(
                                Icons.notifications_off_outlined,
                                size: 15,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          const SizedBox(width: 6),
                          Text(
                            formatChatListTime(chat.lastDate),
                            style: TextStyle(
                              fontSize: 11.5,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              preview,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          if (chat.hasUnread)
                            Container(
                              margin: const EdgeInsets.only(left: 8),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              constraints: const BoxConstraints(minWidth: 20),
                              decoration: BoxDecoration(
                                color: scheme.primary,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                chat.unreadCount > 99
                                    ? '99+'
                                    : chat.unreadCount > 0
                                    ? '${chat.unreadCount}'
                                    : '•',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: scheme.onPrimary,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  height: 1.3,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
