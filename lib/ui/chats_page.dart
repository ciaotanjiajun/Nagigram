import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/models.dart';
import '../core/qr_scanner.dart';
import '../core/td_account.dart';
import '../core/telegram_link_service.dart';
import 'adaptive_layout.dart';
import 'chat_view.dart';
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
  });

  final String connectionState;
  final ValueChanged<BuildContext> onQuickMenu;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final connected =
        connectionState == 'connectionStateReady' ||
        connectionState == 'connectionStateUpdating';
    return SizedBox(
      height: 70,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 14, 10),
        child: Row(
          children: [
            const Text(
              '聊天',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
            ),
            const Spacer(),
            if (!connected)
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 140),
                child: Container(
                  key: const ValueKey('connection-status-pill'),
                  margin: const EdgeInsets.only(right: 4),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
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
            Builder(
              builder: (buttonContext) => IconButton(
                tooltip: '新建与快捷操作',
                onPressed: () => onQuickMenu(buttonContext),
                icon: const Icon(Icons.add_circle_outline_rounded),
              ),
            ),
          ],
        ),
      ),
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
  String _filter = 'all';
  String _query = '';
  bool _autoSelected = false;

  static const _filters = <List<String>>[
    ['all', '全部'],
    ['unread', '未读'],
    ['private', '私聊'],
    ['group', '群组'],
    ['channel', '频道'],
  ];

  @override
  void dispose() {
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
    widget.account.openChat(id);
    widget.onSelect(id);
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

  Future<void> _scanQr() async {
    if (!QrScanner.cameraSupported) {
      _snack('当前平台不支持相机扫码');
      return;
    }
    final text = await QrScanner.scan();
    if (text == null || text.isEmpty) return;
    final handled = await TelegramLinks.instance.open(text);
    if (!handled && mounted) _snack('未识别到 Telegram 链接');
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
        await _scanQr();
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
            child = PopScope(
              key: ValueKey(
                'chat-page-${widget.selectedChatId}-${widget.focusMessageId ?? 0}',
              ),
              canPop: false,
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop) widget.onSelect(null);
              },
              child: ChatView(
                state: widget.state,
                account: acc,
                chatId: widget.selectedChatId!,
                focusMessageId: widget.focusMessageId,
                onBack: () => widget.onSelect(null),
                onOpenChat: widget.onSelect,
              ),
            );
          }
          return AnimatedSwitcher(
            duration: const Duration(milliseconds: 260),
            reverseDuration: const Duration(milliseconds: 220),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            layoutBuilder: (currentChild, previousChildren) => Stack(
              fit: StackFit.expand,
              children: [
                ...previousChildren,
                if (currentChild != null) currentChild,
              ],
            ),
            transitionBuilder: (child, animation) {
              final slide = Tween<Offset>(
                begin: const Offset(0.08, 0),
                end: Offset.zero,
              ).animate(animation);
              return FadeTransition(
                opacity: animation,
                child: SlideTransition(position: slide, child: child),
              );
            },
            child: child,
          );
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
          rightPane = ChatView(
            key: ValueKey(
              'chat-page-${widget.selectedChatId}-${widget.focusMessageId ?? 0}',
            ),
            state: widget.state,
            account: acc,
            chatId: widget.selectedChatId!,
            focusMessageId: widget.focusMessageId,
            onOpenChat: widget.onSelect,
          );
        }

        return HorizontalSwipeListener(
          onSwipe: (delta) => _switchFilter(filterIndex + delta),
          child: Row(
            children: [
              SizedBox(width: 348, child: list),
              const VerticalDivider(width: 1),
              Expanded(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  layoutBuilder: (currentChild, previousChildren) => Stack(
                    fit: StackFit.expand,
                    children: [
                      ...previousChildren,
                      if (currentChild != null) currentChild,
                    ],
                  ),
                  transitionBuilder: (child, animation) {
                    final slide = Tween<Offset>(
                      begin: const Offset(0.03, 0),
                      end: Offset.zero,
                    ).animate(animation);
                    return FadeTransition(
                      opacity: animation,
                      child: SlideTransition(position: slide, child: child),
                    );
                  },
                  child: rightPane,
                ),
              ),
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
    return Column(
      children: [
        ChatsListHeader(
          connectionState: acc.connectionState,
          onQuickMenu: (ctx) => _showQuickMenu(ctx, acc),
        ),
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
        const Divider(),
        Expanded(
          child: chats.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.forum_outlined,
                          size: 44,
                          color: scheme.outline,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          acc.chats.isEmpty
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
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  itemCount: chats.length,
                  itemBuilder: (context, i) {
                    final chat = chats[i];
                    return _ChatTile(
                      chat: chat,
                      account: acc,
                      selected: widget.selectedChatId == chat.id,
                      onTap: () {
                        widget.onSelect(chat.id);
                        acc.openChat(chat.id);
                      },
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
  });

  final TgChat chat;
  final TdAccount account;
  final bool selected;
  final VoidCallback onTap;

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
    return Material(
      color: selected
          ? scheme.secondaryContainer.withValues(alpha: 0.55)
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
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
                        if (chat.unreadCount > 0)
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
                                  : '${chat.unreadCount}',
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
    );
  }
}
