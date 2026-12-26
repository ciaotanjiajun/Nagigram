import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/models.dart';
import '../core/td_account.dart';
import 'chat_view.dart';
import 'widgets.dart';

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

  String _connLabel(String s) {
    switch (s) {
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

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final acc = widget.account;
    final chats = acc.sortedChats(query: _query, filter: _filter);
    final filterIndex = _filters.indexWhere((f) => f[0] == _filter);
    widget.swipeHandle?.update(index: filterIndex, length: _filters.length, active: true);

    return LayoutBuilder(builder: (context, constraints) {
      // 桌面（Windows/Linux）两栏；手机（Android）窄屏单栏：列表 ⇄ 聊天页
      final narrow = constraints.maxWidth < 760;
      final hasChat = widget.selectedChatId != null && acc.chats.containsKey(widget.selectedChatId);

      if (!narrow && !_autoSelected && widget.selectedChatId == null && chats.isNotEmpty) {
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
            key: ValueKey('chat-page-${widget.selectedChatId}-${widget.focusMessageId ?? 0}'),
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
                Icon(Icons.chat_bubble_outline_rounded, size: 56, color: scheme.outline),
                const SizedBox(height: 14),
                Text(
                  '选择一个会话开始聊天',
                  style: TextStyle(fontSize: 15, color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        );
      } else {
        rightPane = ChatView(
          key: ValueKey('chat-page-${widget.selectedChatId}-${widget.focusMessageId ?? 0}'),
          state: widget.state,
          account: acc,
          chatId: widget.selectedChatId!,
          focusMessageId: widget.focusMessageId,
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
    });
  }

  Widget _buildChatList(BuildContext context, ColorScheme scheme, TdAccount acc, List<TgChat> chats) {
    final connected = acc.connectionState == 'connectionStateReady';
    final filterIndex = _filters.indexWhere((f) => f[0] == _filter);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 14, 10),
          child: Row(
            children: [
              const Text('聊天', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
              const Spacer(),
              Tooltip(
                message: '连接状态：${_connLabel(acc.connectionState)}',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: connected ? const Color(0xFF3BA55D) : const Color(0xFFE0A030),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      _connLabel(acc.connectionState),
                      style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ],
          ),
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
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            reverseDuration: const Duration(milliseconds: 170),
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
                begin: const Offset(0.04, 0),
                end: Offset.zero,
              ).animate(animation);
              return FadeTransition(
                opacity: animation,
                child: SlideTransition(position: slide, child: child),
              );
            },
            child: KeyedSubtree(
              key: ValueKey('chat-filter-$_filter'),
              child: chats.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.forum_outlined, size: 44, color: scheme.outline),
                            const SizedBox(height: 12),
                            Text(
                              acc.chats.isEmpty ? '还没有会话\n登录并同步后，Telegram 会话会显示在这里' : '没有符合条件的会话',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 13.5, height: 1.5, color: scheme.onSurfaceVariant),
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
          ),
        ),
      ],
    );
  }
}

class _ChatTile extends StatelessWidget {
  const _ChatTile({required this.chat, required this.account, required this.selected, required this.onTap});

  final TgChat chat;
  final TdAccount account;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (chat.photoFileId > 0 && chat.photoPath.isEmpty && !chat.photoRequested) {
      unawaited(account.downloadAvatar(chat));
    }
    final preview = chat.lastText.isEmpty
        ? (chat.isChannel ? '频道 · 暂无帖子' : chat.isGroup ? '群组 · 暂无消息' : '暂无消息')
        : chat.lastText;
    return Material(
      color: selected ? scheme.secondaryContainer.withValues(alpha: 0.55) : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              CircleAvatarName(name: chat.title, size: 48, imagePath: chat.photoPath),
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
                            style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          formatChatListTime(chat.lastDate),
                          style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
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
                            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
                          ),
                        ),
                        if (chat.unreadCount > 0)
                          Container(
                            margin: const EdgeInsets.only(left: 8),
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            constraints: const BoxConstraints(minWidth: 20),
                            decoration: BoxDecoration(
                              color: scheme.primary,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              chat.unreadCount > 99 ? '99+' : '${chat.unreadCount}',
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