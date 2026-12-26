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
  int _navIndex = 0;
  int? _selectedChatId;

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

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.state,
      builder: (context, _) {
        final state = widget.state;
        final acc = state.account;
        if (acc == null) return const SizedBox.shrink();
        if (acc.mePhotoFileId > 0 && acc.mePhotoPath.isEmpty && !acc.mePhotoRequested) {
          unawaited(acc.downloadMeAvatar());
        }

        final Widget body = switch (_navIndex) {
          0 => ChatsPage(
              state: state,
              account: acc,
              selectedChatId: _selectedChatId,
              onSelect: (id) {
                if (id == null) {
                  setState(() => _selectedChatId = null);
                  return;
                }
                state.core.log('select chat $id');
                setState(() => _selectedChatId = id);
              },
            ),
          1 => TimelinePage(
              state: state,
              account: acc,
              onOpenChat: (id) => setState(() {
                _selectedChatId = id;
                _navIndex = 0;
              }),
            ),
          2 => VideoPage(
              account: acc,
              onOpenChat: (id) => setState(() {
                _selectedChatId = id;
                _navIndex = 0;
              }),
            ),
          3 => CloudPage(account: acc),
          _ => SettingsPage(state: state, account: acc),
        };

        return LayoutBuilder(builder: (context, constraints) {
          // 桌面（Windows/Linux）左侧 NavigationRail 两栏；
          // 手机（Android）窄屏改为底部 NavigationBar 单栏 + 安全区。
          final narrow = constraints.maxWidth < 760;
          if (narrow) {
            return Scaffold(
              body: SafeArea(bottom: false, child: body),
              bottomNavigationBar: NavigationBar(
                selectedIndex: _navIndex,
                onDestinationSelected: (i) => setState(() => _navIndex = i),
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
                          onDestinationSelected: (i) => setState(() => _navIndex = i),
                          labelType: NavigationRailLabelType.all,
                          backgroundColor: Colors.transparent,
                          indicatorShape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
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
                          message: '${acc.meName.isEmpty ? '未登录' : acc.meName}'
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
                Expanded(child: body),
              ],
            ),
          );
        });
      },
    );
  }
}