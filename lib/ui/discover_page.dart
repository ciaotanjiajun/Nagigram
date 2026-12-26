import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/td_account.dart';
import 'content_search_page.dart';
import 'settings_widgets.dart';
import 'timeline_page.dart';
import 'video_page.dart';

/// 发现：内容搜索、视频集合、频道订阅与音乐播单的二级入口。
class DiscoverPage extends StatelessWidget {
  const DiscoverPage({
    super.key,
    required this.state,
    required this.account,
    required this.onOpenChat,
  });

  final AppState state;
  final TdAccount account;
  final ValueChanged<int> onOpenChat;

  void _open(BuildContext context, Widget page) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 24),
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(8, 0, 8, 14),
          child: Text('发现', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
        ),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: SettingsGroupCard(
              children: [
                SettingsRow(
                  icon: Icons.manage_search_rounded,
                  title: '内容搜索',
                  showChevron: true,
                  onTap: () => _open(
                    context,
                    ContentSearchPage(account: account),
                  ),
                ),
                SettingsRow(
                  icon: Icons.smart_display_outlined,
                  title: '视频集合',
                  showChevron: true,
                  onTap: () => _open(
                    context,
                    Scaffold(
                      body: SafeArea(
                        child: VideoPage(
                          account: account,
                          onOpenChat: (id) {
                            Navigator.of(context).pop();
                            onOpenChat(id);
                          },
                        ),
                      ),
                    ),
                  ),
                ),
                SettingsRow(
                  icon: Icons.campaign_outlined,
                  title: '频道订阅',
                  showChevron: true,
                  onTap: () => _open(
                    context,
                    Scaffold(
                      body: SafeArea(
                        child: TimelinePage(
                          state: state,
                          account: account,
                          onOpenChat: (id) {
                            Navigator.of(context).pop();
                            onOpenChat(id);
                          },
                        ),
                      ),
                    ),
                  ),
                ),
                SettingsRow(
                  icon: Icons.music_note_rounded,
                  title: '音乐播单',
                  showChevron: true,
                  onTap: () => _open(context, const _MusicPlaylistsPage()),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _MusicPlaylistsPage extends StatelessWidget {
  const _MusicPlaylistsPage();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('音乐播单')),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.music_note_rounded, size: 48, color: scheme.outline),
            const SizedBox(height: 12),
            const Text('暂无音乐播单', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    );
  }
}