import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/phone_mask.dart';
import '../core/td_account.dart';
import 'account_switcher.dart';
import 'chats_page.dart';
import 'cloud_page.dart';
import 'settings_page.dart';
import 'timeline_page.dart';
import 'video_page.dart';
import 'widgets.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.state});

  final AppState state;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  static const _navCount = 5;

  int _navIndex = 0;
  int? _selectedChatId;

  /// 一级页签用 PageView 承载，点选与横滑都直接跳页，选中态与内容同帧切换。
  final PageController _page = PageController();

  /// 聊天筛选页签、网盘页签各自维护边界快照，供一级横滑判断是否让内部消费。
  final SwipeEdgeHandle _chatTabs = SwipeEdgeHandle();
  final SwipeEdgeHandle _cloudTabs = SwipeEdgeHandle();
  bool _nestedActive = false;
  int _nestedIndex = 0;
  int _nestedLength = 1;

  bool? _lastNarrow;
  String? _lastAccountKey;

  @override
  void dispose() {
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

  void _select(int index) {
    final target = index.clamp(0, _navCount - 1);
    if (target != _navIndex) {
      setState(() => _navIndex = target);
    }
    if (_page.hasClients) {
      if ((_page.page?.round() ?? target) != target) _page.jumpToPage(target);
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncPageToNav());
    }
  }

  void _selectRelative(int delta) => _select(_navIndex + delta);

  void _snapshotNestedTabs() {
    final handle = switch (_navIndex) {
      0 => _chatTabs,
      3 => _cloudTabs,
      _ => null,
    };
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

  void _openChatFromFeed(int id) {
    setState(() {
      _selectedChatId = id;
      _navIndex = 0;
    });
    _select(0);
  }

  List<Widget> _buildPages(AppState state, TdAccount acc) {
    return [
      KeepAlivePage(
        key: const ValueKey('home-slot-0'),
        child: ChatsPage(
          state: state,
          account: acc,
          selectedChatId: _selectedChatId,
          swipeHandle: _chatTabs,
          onSelect: (id) {
            if (id == null) {
              setState(() => _selectedChatId = null);
              return;
            }
            state.core.log('select chat $id');
            setState(() => _selectedChatId = id);
          },
        ),
      ),
      KeepAlivePage(
        key: const ValueKey('home-slot-1'),
        child: TimelinePage(
          state: state,
          account: acc,
          onOpenChat: _openChatFromFeed,
        ),
      ),
      KeepAlivePage(
        key: const ValueKey('home-slot-2'),
        child: VideoPage(account: acc, onOpenChat: _openChatFromFeed),
      ),
      KeepAlivePage(
        key: const ValueKey('home-slot-3'),
        child: CloudPage(account: acc, swipeHandle: _cloudTabs),
      ),
      KeepAlivePage(
        key: const ValueKey('home-slot-4'),
        child: SettingsPage(state: state, account: acc),
      ),
    ];
  }

  Widget _buildPageView(List<Widget> pages, {required bool swipeEnabled}) {
    return HorizontalSwipeListener(
      enabled: swipeEnabled,
      onSwipeStart: _snapshotNestedTabs,
      onSwipe: _onTopSwipe,
      child: PageView(
        controller: _page,
        // 与 Music 一致：页面由 PageView 保活，左滑右滑都抬手即切、无需动画。
        allowImplicitScrolling: true,
        physics: const NeverScrollableScrollPhysics(),
        children: pages,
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
          WidgetsBinding.instance.addPostFrameCallback((_) => _syncPageToNav());
        }

        final pages = _buildPages(state, acc);

        return LayoutBuilder(
          builder: (context, constraints) {
            // 桌面（Windows/Linux）左侧 NavigationRail 两栏；
            // 手机（Android）窄屏改为底部 NavigationBar 单栏 + 安全区。
            final narrow = constraints.maxWidth < 760;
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
              return Scaffold(
                body: SafeArea(bottom: false, child: pageView),
                bottomNavigationBar: NavigationBar(
                  selectedIndex: _navIndex,
                  onDestinationSelected: _select,
                  destinations: const [
                    NavigationDestination(
                      icon: Icon(Icons.chat_bubble_outline_rounded),
                      selectedIcon: Icon(Icons.chat_bubble_rounded),
                      label: '聊天',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.dynamic_feed_outlined),
                      selectedIcon: Icon(Icons.dynamic_feed_rounded),
                      label: '频道',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.smart_display_outlined),
                      selectedIcon: Icon(Icons.smart_display_rounded),
                      label: '视频',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.cloud_outlined),
                      selectedIcon: Icon(Icons.cloud_rounded),
                      label: '网盘',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.settings_outlined),
                      selectedIcon: Icon(Icons.settings_rounded),
                      label: '设置',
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
                        Padding(
                          padding: const EdgeInsets.only(top: 18, bottom: 6),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(14),
                            child: Image.asset(
                              'assets/app_icon.png',
                              width: 42,
                              height: 42,
                              fit: BoxFit.cover,
                            ),
                          ),
                        ),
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
                                icon: Icon(Icons.dynamic_feed_outlined),
                                selectedIcon: Icon(Icons.dynamic_feed_rounded),
                                label: Text('频道'),
                              ),
                              NavigationRailDestination(
                                icon: Icon(Icons.smart_display_outlined),
                                selectedIcon: Icon(Icons.smart_display_rounded),
                                label: Text('视频'),
                              ),
                              NavigationRailDestination(
                                icon: Icon(Icons.cloud_outlined),
                                selectedIcon: Icon(Icons.cloud_rounded),
                                label: Text('网盘'),
                              ),
                              NavigationRailDestination(
                                icon: Icon(Icons.settings_outlined),
                                selectedIcon: Icon(Icons.settings_rounded),
                                label: Text('设置'),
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
                  Expanded(child: pageView),
                ],
              ),
            );
          },
        );
      },
    );
  }
}
