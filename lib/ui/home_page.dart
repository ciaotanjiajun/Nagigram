import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/call_models.dart';
import '../core/app_version.dart';
import '../core/desktop_host.dart';
import '../core/fcm_bridge.dart';
import '../core/phone_mask.dart';
import '../core/td_account.dart';
import '../core/telegram_link.dart';
import '../core/telegram_link_service.dart';
import 'account_switcher.dart';
import 'adaptive_layout.dart';
import 'call_page.dart';
import 'chats_page.dart';
import 'contacts_page.dart';
import 'discover_page.dart';
import 'media_player_page.dart';
import 'settings_page.dart';
import 'touch_feedback.dart';
import 'update_dialog.dart';
import 'widgets.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.state});

  final AppState state;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage>
    with SingleTickerProviderStateMixin {
  static const _navCount = 4;

  int _navIndex = 0;
  int _chatReturnNavIndex = 0;
  int? _selectedChatId;
  int? _focusMessageId;
  late final Future<bool> Function(String) _linkHandler = _openTelegramLink;

  /// 站内链接跳转到其它会话时保存来源会话，返回时逐级回到上一个消息页面。
  final List<_ChatLocation> _chatHistory = [];

  /// 一级页签用 PageView 承载，点选与横滑都直接跳页，选中态与内容同帧切换；
  /// 切换时只用整页 180ms 淡入，对齐 Music 的页面揭示节奏。
  final PageController _page = PageController();
  late final AnimationController _pageFade;
  late final CurvedAnimation _pageFadeCurve;
  bool _reduceMotion = false;

  /// 聊天筛选页签维护边界快照，供一级横滑判断是否让内部消费。
  final SwipeEdgeHandle _chatTabs = SwipeEdgeHandle();
  bool _nestedActive = false;
  int _nestedIndex = 0;
  int _nestedLength = 1;

  bool? _lastNarrow;
  String? _lastAccountKey;
  Timer? _updateTimer;
  TdAccount? _trayAccount;
  StreamSubscription<TgCall>? _callSub;
  bool _callPageOpen = false;

  @override
  void initState() {
    super.initState();
    _pageFade = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
      value: 1,
    );
    _pageFadeCurve = CurvedAnimation(
      parent: _pageFade,
      curve: Curves.decelerate,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) TelegramLinks.instance.attach(_linkHandler);
    });
    unawaited(
      FcmBridge.instance.init(
        onToken: (token) => widget.state.account?.registerPushToken(token),
        onOpenChat: (chatId) {
          if (mounted) _openChatFromFeed(chatId);
        },
      ),
    );
    unawaited(
      DesktopHost.instance.init(
        onOpenChat: (chatId) {
          if (mounted) _openChatFromFeed(chatId);
        },
      ),
    );
    widget.state.addListener(_syncTrayAccount);
    _syncTrayAccount();
    unawaited(() async {
      await FcmBridge.instance.setNotificationsEnabled(
        widget.state.notificationsEnabled,
      );
      if (!widget.state.notificationsEnabled) return;
      final token = await FcmBridge.instance.syncToken();
      if (token != null) {
        await widget.state.account?.registerPushToken(token);
      }
    }());
    _updateTimer = Timer(updateStartupCheckDelay, () {
      unawaited(_silentUpdateCheck());
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (_reduceMotion) _pageFade.value = 1;
  }

  void _syncTrayAccount() {
    final acc = widget.state.account;
    if (identical(acc, _trayAccount)) {
      _updateTrayUnread();
      return;
    }
    _trayAccount?.removeListener(_updateTrayUnread);
    _trayAccount = acc;
    acc?.addListener(_updateTrayUnread);
    _callSub?.cancel();
    _callSub = acc?.callUpdates.listen(_onCallUpdate);
    _updateTrayUnread();
  }

  void _onCallUpdate(TgCall call) {
    if (!mounted || _callPageOpen) return;
    if (!call.isIncoming || call.state != 'requested') return;
    _callPageOpen = true;
    Navigator.of(context)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => CallPage(account: _trayAccount!, callId: call.id),
          ),
        )
        .whenComplete(() => _callPageOpen = false);
  }

  void _updateTrayUnread() {
    final acc = _trayAccount;
    var total = 0;
    if (acc != null) {
      for (final chat in acc.chats.values) {
        if (chat.hasUnread) {
          total += chat.unreadCount > 0 ? chat.unreadCount : 1;
        }
      }
    }
    unawaited(DesktopHost.instance.setUnreadCount(total));
  }

  @override
  void dispose() {
    _updateTimer?.cancel();
    _callSub?.cancel();
    widget.state.removeListener(_syncTrayAccount);
    _trayAccount?.removeListener(_updateTrayUnread);
    TelegramLinks.instance.detach(_linkHandler);
    _pageFadeCurve.dispose();
    _pageFade.dispose();
    _page.dispose();
    super.dispose();
  }

  String _connLabel(TdAccount acc) {
    switch (acc.connectionState) {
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

  void _syncPageToNav() {
    if (!mounted || !_page.hasClients) return;
    if ((_page.page?.round() ?? _navIndex) != _navIndex) {
      _page.jumpToPage(_navIndex);
    }
  }

  void _revealPage() {
    if (!_reduceMotion) _pageFade.forward(from: 0);
  }

  void _select(int index) {
    final target = index.clamp(0, _navCount - 1);
    if (target != _navIndex) {
      unawaited(TouchFeedback.selection());
      setState(() => _navIndex = target);
    }
    if (_page.hasClients) {
      final current = _page.page?.round() ?? target;
      if (current != target) {
        // 对齐 Music：选中态与目标页同帧跳转，只播放一次整页淡入，不横滑翻页。
        _page.jumpToPage(target);
        _revealPage();
      }
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncPageToNav());
    }
  }

  void _selectRelative(int delta) => _select(_navIndex + delta);

  void _snapshotNestedTabs() {
    final handle = _navIndex == 0 ? _chatTabs : null;
    _nestedActive = handle?.active ?? false;
    _nestedIndex = handle?.index ?? 0;
    _nestedLength = handle?.length ?? 1;
  }

  void _onTopSwipe(int delta) {
    if (_nestedActive) {
      // 内部页签还没滑到边界时归内部消费，到首尾后再切换一级页签。
      if (delta > 0 && _nestedIndex < _nestedLength - 1) return;
      if (delta < 0 && _nestedIndex > 0) return;
    }
    _selectRelative(delta);
  }

  void _openChatFromFeed(int id, {int? returnToNavIndex}) {
    _chatHistory.clear();
    final origin = (returnToNavIndex ?? 0).clamp(0, _navCount - 1);
    setState(() {
      _selectedChatId = id;
      _focusMessageId = null;
      _navIndex = 0;
      _chatReturnNavIndex = origin;
    });
    _select(0);
  }

  void _openChatFromLink(int id, int? messageId) {
    // 链接可能来自压在主页之上的二级页面（如翻译网页），先回到根路由，
    // 否则主页会话已经切换但用户仍停在上层页面，看起来像没有跳转。
    final nav = Navigator.maybeOf(context);
    if (nav != null && nav.canPop()) {
      nav.popUntil((route) => route.isFirst);
    }
    final currentChat = _selectedChatId;
    if (_navIndex == 0 && currentChat != null) {
      if (currentChat == id && _focusMessageId == messageId) return;
      _chatHistory.add(_ChatLocation(currentChat, _focusMessageId));
    } else {
      _chatHistory.clear();
      _chatReturnNavIndex = _navIndex == 0 ? 0 : _navIndex;
    }
    setState(() {
      _selectedChatId = id;
      _focusMessageId = messageId;
      _navIndex = 0;
    });
    _select(0);
  }

  void _returnFromChat() {
    if (_chatHistory.isEmpty) {
      final target = _chatReturnNavIndex.clamp(0, _navCount - 1);
      setState(() {
        _selectedChatId = null;
        _focusMessageId = null;
        _navIndex = target;
      });
      if (_page.hasClients) {
        if ((_page.page?.round() ?? target) != target) {
          _page.jumpToPage(target);
          _revealPage();
        }
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) => _syncPageToNav());
      }
      return;
    }
    final previous = _chatHistory.removeLast();
    setState(() {
      _selectedChatId = previous.chatId;
      _focusMessageId = previous.focusMessageId;
    });
  }

  void _showLinkSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<bool> _openTelegramLink(String url) async {
    final target = parseTelegramLinkTarget(url);
    if (target == null) return false;
    final acc = widget.state.account;
    if (acc == null || acc.authState != 'ready') {
      widget.state.core.log('link ignored: account not ready');
      return true;
    }
    widget.state.core.log(
      'link open user=${target.username ?? ''} chat=${target.chatId ?? ''} '
      'msg=${target.messageId ?? ''} invite=${target.inviteHash ?? ''}',
    );
    if (target.isInviteLink) {
      return _openInviteLink(acc, target.inviteHash!);
    }
    final route = await acc.resolveTelegramLink(target);
    if (!mounted) return true;
    if (route == null) {
      final reason = (acc.lastError ?? '').trim();
      widget.state.core.log('link resolve failed: $reason');
      _showLinkSnack('无法在应用内打开该链接：${reason.isEmpty ? '未找到频道或尚未加入' : reason}');
      return true;
    }
    widget.state.core.log(
      'link resolved chat=${route.chatId} msg=${route.messageId ?? ''}',
    );
    _openChatFromLink(route.chatId, route.messageId);
    return true;
  }

  Future<bool> _openInviteLink(TdAccount acc, String hash) async {
    final info = await acc.inspectTelegramInvite(hash);
    if (!mounted) return true;
    if (info == null) {
      final reason = (acc.lastError ?? '').trim();
      widget.state.core.log('invite inspect failed: $reason');
      _showLinkSnack('无法读取该邀请链接${reason.isEmpty ? '' : '：$reason'}');
      return true;
    }
    if (info.chatId != 0) {
      final route = await acc.resolveTelegramLink(
        TelegramLinkTarget(chatId: info.chatId),
      );
      if (!mounted) return true;
      if (route != null) {
        _openChatFromLink(route.chatId, route.messageId);
        return true;
      }
    }
    if (info.title.isEmpty) {
      _showLinkSnack('无法打开该邀请链接');
      return true;
    }
    final memberText = info.memberCount > 0 ? ' · ${info.memberCount} 位成员' : '';
    final chatLabel = info.isChannel ? '频道' : '群组';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.group_add_rounded),
        title: Text('加入$chatLabel'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              info.title,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              '邀请链接$memberText',
              style: TextStyle(
                fontSize: 13,
                color: Theme.of(ctx).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              info.requiresApproval
                  ? '该链接需要管理员审批，提交申请后需等待通过。是否提交加入申请？'
                  : '是否加入并在 Nagigram 中打开？',
              style: const TextStyle(fontSize: 13),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(info.requiresApproval ? '提交申请' : '加入并打开'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return true;
    final route = await acc.joinTelegramInvite(hash);
    if (!mounted) return true;
    if (route == null) {
      final reason = acc.lastError ?? '请稍后重试';
      if (reason.startsWith('已提交加入申请')) {
        _showLinkSnack(reason);
      } else {
        _showLinkSnack('加入失败：$reason');
      }
      return true;
    }
    _openChatFromLink(route.chatId, null);
    return true;
  }

  /// 启动后延迟静默检查一次主程序更新：即使关闭「接收更新通知」也照常检查，
  /// 但只在开启通知时弹窗提示；同一版本只提示一次；网络失败不打扰用户。
  Future<void> _silentUpdateCheck() async {
    final state = widget.state;
    if (!mounted || state.demo) return;
    try {
      await state.updates.check(silent: true);
      if (!mounted) return;
      final version = promptableUpdateVersion(
        checker: state.updates,
        demo: state.demo,
        notificationsEnabled: state.updateNotifications,
        seenVersion: state.updateSeenVersion,
      );
      if (version == null) return;
      state.markUpdateSeen(version);
      final goUpdate = await showAppUpdateDialog(
        context,
        version: version,
        currentVersion: AppVersion.display,
      );
      if (!mounted || !goUpdate) return;
      _select(3);
    } catch (_) {
      // 网络不可用或限流时静默放弃。
    }
  }

  List<Widget> _buildPages(AppState state, TdAccount acc) {
    return [
      KeepAlivePage(
        key: const ValueKey('home-slot-0'),
        child: ChatsPage(
          state: state,
          account: acc,
          selectedChatId: _selectedChatId,
          focusMessageId: _focusMessageId,
          swipeHandle: _chatTabs,
          onSelect: (id) {
            if (id == null) {
              _returnFromChat();
              return;
            }
            state.core.log('select chat $id');
            setState(() {
              _chatHistory.clear();
              _chatReturnNavIndex = 0;
              _selectedChatId = id;
              _focusMessageId = null;
            });
          },
        ),
      ),
      KeepAlivePage(
        key: const ValueKey('home-slot-1'),
        child: ContactsPage(
          account: acc,
          onOpenChat: (id) => _openChatFromFeed(id, returnToNavIndex: 1),
        ),
      ),
      KeepAlivePage(
        key: const ValueKey('home-slot-2'),
        child: DiscoverPage(
          state: state,
          account: acc,
          onOpenChat: (id) => _openChatFromFeed(id, returnToNavIndex: 2),
        ),
      ),
      KeepAlivePage(
        key: const ValueKey('home-slot-3'),
        child: SettingsPage(state: state, account: acc),
      ),
    ];
  }

  Widget _buildPageView(List<Widget> pages, {required bool swipeEnabled}) {
    return HorizontalSwipeListener(
      enabled: swipeEnabled,
      onSwipeStart: _snapshotNestedTabs,
      onSwipe: _onTopSwipe,
      child: FadeTransition(
        key: const ValueKey('home-page-reveal'),
        opacity: _pageFadeCurve,
        child: ClipRect(
          child: PageView(
            controller: _page,
            // 页面由 PageView 保活；切页同帧跳转，外层只做整页淡入。
            allowImplicitScrolling: true,
            physics: const NeverScrollableScrollPhysics(),
            children: pages,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.state,
      builder: (context, _) {
        final state = widget.state;
        final acc = state.account;
        if (acc == null) return const SizedBox.shrink();
        if (acc.mePhotoFileId > 0 &&
            acc.mePhotoPath.isEmpty &&
            !acc.mePhotoRequested) {
          unawaited(acc.downloadMeAvatar());
        }
        if (_lastAccountKey != acc.key) {
          _lastAccountKey = acc.key;
          _chatHistory.clear();
          _chatReturnNavIndex = 0;
          WidgetsBinding.instance.addPostFrameCallback((_) => _syncPageToNav());
        }

        final pages = _buildPages(state, acc);

        return LayoutBuilder(
          builder: (context, constraints) {
            // 桌面（Windows/Linux）左侧 NavigationRail 两栏；
            // 手机（Android）窄屏与矮横屏改为底部 NavigationBar 单栏 + 安全区。
            final shortLandscape = isShortLandscape(context, constraints);
            final narrow = useCompactSinglePane(context, constraints);
            if (_lastNarrow != narrow) {
              _lastNarrow = narrow;
              WidgetsBinding.instance.addPostFrameCallback(
                (_) => _syncPageToNav(),
              );
            }
            // 手机打开聊天详情后横滑交给聊天页自己的返回逻辑，不切一级页签。
            final swipeEnabled =
                !(narrow && _navIndex == 0 && _selectedChatId != null);
            final pageView = _buildPageView(pages, swipeEnabled: swipeEnabled);

            if (narrow) {
              final chatOpen = _navIndex == 0 && _selectedChatId != null;
              return Scaffold(
                body: SafeArea(
                  bottom: chatOpen,
                  child: Column(
                    children: [
                      Expanded(child: pageView),
                      if (!chatOpen) const MiniPlayerBar(),
                    ],
                  ),
                ),
                bottomNavigationBar: chatOpen
                    ? null
                    : NavigationBar(
                        height: shortLandscape ? 58 : null,
                        selectedIndex: _navIndex,
                        onDestinationSelected: _select,
                        destinations: const [
                          NavigationDestination(
                            icon: Icon(Icons.chat_bubble_outline_rounded),
                            selectedIcon: Icon(Icons.chat_bubble_rounded),
                            label: '聊天',
                          ),
                          NavigationDestination(
                            icon: Icon(Icons.contacts_outlined),
                            selectedIcon: Icon(Icons.contacts_rounded),
                            label: '联系人',
                          ),
                          NavigationDestination(
                            icon: Icon(Icons.explore_outlined),
                            selectedIcon: Icon(Icons.explore_rounded),
                            label: '发现',
                          ),
                          NavigationDestination(
                            icon: Icon(Icons.person_outline_rounded),
                            selectedIcon: Icon(Icons.person_rounded),
                            label: '我的',
                          ),
                        ],
                      ),
              );
            }

            return Scaffold(
              body: Row(
                children: [
                  SizedBox(
                    width: 84,
                    child: Column(
                      children: [
                        Expanded(
                          child: NavigationRail(
                            selectedIndex: _navIndex,
                            onDestinationSelected: _select,
                            labelType: NavigationRailLabelType.all,
                            backgroundColor: Colors.transparent,
                            indicatorShape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            destinations: const [
                              NavigationRailDestination(
                                icon: Icon(Icons.chat_bubble_outline_rounded),
                                selectedIcon: Icon(Icons.chat_bubble_rounded),
                                label: Text('聊天'),
                              ),
                              NavigationRailDestination(
                                icon: Icon(Icons.contacts_outlined),
                                selectedIcon: Icon(Icons.contacts_rounded),
                                label: Text('联系人'),
                              ),
                              NavigationRailDestination(
                                icon: Icon(Icons.explore_outlined),
                                selectedIcon: Icon(Icons.explore_rounded),
                                label: Text('发现'),
                              ),
                              NavigationRailDestination(
                                icon: Icon(Icons.person_outline_rounded),
                                selectedIcon: Icon(Icons.person_rounded),
                                label: Text('我的'),
                              ),
                            ],
                          ),
                        ),
                        const Divider(indent: 16, endIndent: 16),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          child: Tooltip(
                            message:
                                '${acc.meName.isEmpty ? '未登录' : acc.meName}'
                                '${acc.mePhone.isEmpty ? '' : '\n${maskPhone(acc.mePhone)}'}'
                                '\n状态：${_connLabel(acc)}'
                                '\n账号数：${state.accounts.length} · 点击切换账号',
                            child: InkWell(
                              onTap: () => showAccountSwitcher(context, state),
                              borderRadius: BorderRadius.circular(22),
                              child: Badge(
                                isLabelVisible: state.accounts.length > 1,
                                label: Text('${state.accounts.length}'),
                                child: CircleAvatarName(
                                  name: acc.meName.isEmpty ? 'T' : acc.meName,
                                  size: 40,
                                  imagePath: acc.mePhotoPath,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: Column(
                      children: [
                        Expanded(child: pageView),
                        const MiniPlayerBar(),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

class _ChatLocation {
  const _ChatLocation(this.chatId, this.focusMessageId);

  final int chatId;
  final int? focusMessageId;
}
