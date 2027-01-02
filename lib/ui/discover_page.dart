import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/media_player.dart';
import '../core/message_playback.dart';
import '../core/models.dart';
import '../core/td_account.dart';
import 'media_player_page.dart';
import 'content_search_page.dart';
import 'recent_calls_page.dart';
import 'settings_widgets.dart';
import 'story_pages.dart';
import 'timeline_page.dart';
import 'video_page.dart';
import 'widgets.dart';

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
      padding: EdgeInsets.zero,
      children: [
        const AppPageHeader(title: '发现'),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Container(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(20),
                ),
                padding: const EdgeInsets.only(top: 14, bottom: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Text(
                        '动态',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: Theme.of(context).colorScheme.onSurface,
                        ),
                      ),
                    ),
                    StoriesStrip(account: account),
                  ],
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: SettingsGroupCard(
                children: [
                  SettingsRow(
                    icon: Icons.manage_search_rounded,
                    title: '内容搜索',
                    showChevron: true,
                    onTap: () =>
                        _open(context, ContentSearchPage(account: account)),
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
                    onTap: () =>
                        _open(context, _MusicPlaylistsPage(account: account)),
                  ),
                  SettingsRow(
                    icon: Icons.phone_in_talk_rounded,
                    title: '最近通话',
                    showChevron: true,
                    onTap: () => _open(
                      context,
                      RecentCallsPage(
                        account: account,
                        onOpenChat: (id) {
                          Navigator.of(context).pop();
                          onOpenChat(id);
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _MusicPlaylistsPage extends StatefulWidget {
  const _MusicPlaylistsPage({required this.account});

  final TdAccount account;

  @override
  State<_MusicPlaylistsPage> createState() => _MusicPlaylistsPageState();
}

class _MusicPlaylistsPageState extends State<_MusicPlaylistsPage> {
  final List<TgMessage> _items = [];
  final Set<String> _seen = {};
  String _nextOffset = '';
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  int _total = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _MusicPlaylistsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.account != widget.account) _load();
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _error = null;
      _total = 0;
    });
    _items.clear();
    _seen.clear();
    _nextOffset = '';
    _hasMore = false;
    try {
      final slice = await widget.account.searchMedia(
        'searchMessagesFilterAudio',
        limit: 40,
      );
      if (!mounted) return;
      setState(() {
        for (final m in slice.messages) {
          if (_seen.add('${m.chatId}:${m.id}')) _items.add(m);
        }
        _nextOffset = slice.nextOffset;
        _hasMore = slice.hasMore;
        _total = slice.total;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  Future<void> _playFrom(int index) async {
    if (index < 0 || index >= _items.length) return;
    final m = _items[index];
    final trackId = 'audio:${m.chatId}:${m.id}';
    if (MediaPlayerController.instance.current?.id != trackId) {
      final tracks = audioPlaybackQueue(
        widget.account,
        _items,
        subtitleOf: (item) =>
            widget.account.chats[item.chatId]?.title ?? '未知会话',
      );
      if (tracks.isEmpty) return;
      unawaited(
        MediaPlayerController.instance.openQueue(tracks, startIndex: index),
      );
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const MediaPlayerPage()),
    );
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      final slice = await widget.account.searchMedia(
        'searchMessagesFilterAudio',
        offset: _nextOffset,
        limit: 40,
      );
      if (!mounted) return;
      setState(() {
        for (final m in slice.messages) {
          if (_seen.add('${m.chatId}:${m.id}')) _items.add(m);
        }
        _nextOffset = slice.nextOffset;
        _hasMore = slice.hasMore;
        if (slice.total > _total) _total = slice.total;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '加载更多失败：${e.toString().replaceFirst('Exception: ', '')}',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final count = _total > 0 ? _total : _items.length;
    return Scaffold(
      appBar: AppBar(
        title: const Text('音乐播单'),
        actions: [
          IconButton(
            tooltip: '刷新音乐播单',
            onPressed: _loading || _loadingMore ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: _buildBody(context, scheme, count),
    );
  }

  Widget _buildBody(BuildContext context, ColorScheme scheme, int count) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.library_music_outlined,
                size: 44,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 12),
              const Text(
                '读取音乐播单失败',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: scheme.error),
              ),
              const SizedBox(height: 16),
              FilledButton(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.music_note_rounded, size: 48, color: scheme.outline),
              const SizedBox(height: 12),
              Text(
                '暂无音乐',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '主会话里收到的音频消息会汇总到这里，点击即可下载并播放。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
            children: [
              Container(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                decoration: BoxDecoration(
                  color: scheme.primaryContainer.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: scheme.primary,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.queue_music_rounded,
                        color: scheme.onPrimary,
                        size: 23,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '共 $count 首音频',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: scheme.onPrimaryContainer,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '点击即加入应用内队列，自动连续播放下一首',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: scheme.onPrimaryContainer.withValues(
                                alpha: 0.78,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonalIcon(
                      onPressed: () => _playFrom(0),
                      icon: const Icon(Icons.play_arrow_rounded, size: 19),
                      label: const Text('播放全部'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              for (var i = 0; i < _items.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _MusicRow(
                    key: ValueKey('music-${_items[i].chatId}-${_items[i].id}'),
                    index: i + 1,
                    message: _items[i],
                    chatTitle:
                        widget.account.chats[_items[i].chatId]?.title ?? '未知会话',
                    account: widget.account,
                    onPlay: () => _playFrom(i),
                  ),
                ),
              if (_hasMore)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Center(
                    child: OutlinedButton.icon(
                      onPressed: _loadingMore ? null : _loadMore,
                      icon: _loadingMore
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.expand_more_rounded, size: 18),
                      label: Text(_loadingMore ? '正在加载…' : '加载更多'),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MusicRow extends StatelessWidget {
  const _MusicRow({
    super.key,
    required this.index,
    required this.message,
    required this.chatTitle,
    required this.account,
    required this.onPlay,
  });

  final int index;
  final TgMessage message;
  final String chatTitle;
  final TdAccount account;
  final VoidCallback onPlay;

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024)
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final m = message;
    final performer = m.audioPerformer.trim();
    final meta = <String>[
      if (performer.isNotEmpty) performer,
      chatTitle,
    ].join(' · ');
    final duration = m.audioDuration > 0 ? formatDuration(m.audioDuration) : '';
    final size = _formatBytes(m.audioSize);
    return AnimatedBuilder(
      animation: MediaPlayerController.instance,
      builder: (context, _) {
        final controller = MediaPlayerController.instance;
        final trackId = 'audio:${m.chatId}:${m.id}';
        final active = controller.current?.id == trackId;
        final busy = active && controller.loading;
        final downloaded =
            m.audioPath.isNotEmpty && File(m.audioPath).existsSync();
        final detail = [
          if (duration.isNotEmpty) duration,
          if (size.isNotEmpty) size,
          if (busy)
            '正在加载'
          else if (active && controller.playing)
            '正在播放'
          else if (active)
            '已暂停'
          else if (downloaded)
            '已下载',
        ].join(' · ');
        return Material(
          color: scheme.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: active
                  ? scheme.primary.withValues(alpha: 0.55)
                  : scheme.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPlay,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
              child: Row(
                children: [
                  SizedBox(
                    width: 34,
                    child: Text(
                      '$index'.padLeft(2, '0'),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: active
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      active
                          ? Icons.graphic_eq_rounded
                          : (downloaded
                                ? Icons.graphic_eq_rounded
                                : Icons.music_note_rounded),
                      color: scheme.onPrimaryContainer,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          m.audioLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: active ? scheme.primary : scheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          meta.isEmpty
                              ? detail
                              : (detail.isEmpty ? meta : '$meta · $detail'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: active
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (busy)
                    const Padding(
                      padding: EdgeInsets.all(11),
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2.2),
                      ),
                    )
                  else
                    IconButton(
                      tooltip: active ? '打开播放器' : '播放并加入队列',
                      onPressed: onPlay,
                      icon: Icon(
                        active
                            ? (controller.playing
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded)
                            : (downloaded
                                  ? Icons.play_arrow_rounded
                                  : Icons.download_rounded),
                        color: scheme.primary,
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
