import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/td_account.dart';
import 'chat_view.dart' show openVideoWithSystem;

/// 视频：跨会话聚合主列表里的视频消息，按时间倒序分页展示封面、时长与来源会话。
class VideoPage extends StatefulWidget {
  const VideoPage({
    super.key,
    required this.account,
    this.onOpenChat,
  });

  final TdAccount account;
  final ValueChanged<int>? onOpenChat;

  @override
  State<VideoPage> createState() => _VideoPageState();
}

class _VideoPageState extends State<VideoPage> {
  final List<TgMessage> _items = [];
  final Set<String> _seen = {};
  String _nextOffset = '';
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant VideoPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.account != widget.account) _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadingMore = false;
      _error = null;
    });
    _items.clear();
    _seen.clear();
    _nextOffset = '';
    _hasMore = false;
    try {
      final slice = await widget.account.searchMedia('searchMessagesFilterVideo', limit: 40);
      if (!mounted) return;
      for (final m in slice.messages) {
        if (_seen.add('${m.chatId}:${m.id}')) _items.add(m);
      }
      setState(() {
        _nextOffset = slice.nextOffset;
        _hasMore = slice.hasMore;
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

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      final slice = await widget.account.searchMedia(
        'searchMessagesFilterVideo',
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
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('加载更多失败：${e.toString().replaceFirst('Exception: ', '')}')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final canPop = Navigator.of(context).canPop();
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(canPop ? 8 : 24, 18, 16, 12),
          child: Row(
            children: [
              if (canPop)
                IconButton(
                  tooltip: '返回',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.arrow_back_rounded),
                ),
              const Text('视频集合', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
              const Spacer(),
              IconButton(
                tooltip: '刷新视频',
                onPressed: _loading || _loadingMore ? null : _load,
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(child: _buildBody(context, scheme)),
      ],
    );
  }

  Widget _buildBody(BuildContext context, ColorScheme scheme) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.smart_display_outlined, size: 44, color: scheme.onSurfaceVariant),
              const SizedBox(height: 12),
              const Text('读取视频失败', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Text(_error!, textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, color: scheme.error)),
              const SizedBox(height: 16),
              FilledButton(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.smart_display_outlined, size: 44, color: scheme.outline),
            const SizedBox(height: 12),
            Text('暂无视频', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: scheme.onSurface)),
          ],
        ),
      );
    }
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1120),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final avail = constraints.maxWidth - 32;
            final cols = (avail / 280).floor().clamp(2, 4);
            const gap = 14.0;
            final itemWidth = (avail - gap * (cols - 1)) / cols;
            final itemHeight = itemWidth * 9 / 16 + 68;
            return CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                  sliver: SliverGrid(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: cols,
                      crossAxisSpacing: gap,
                      mainAxisSpacing: gap,
                      mainAxisExtent: itemHeight,
                    ),
                    delegate: SliverChildBuilderDelegate(
                      (context, i) {
                        final m = _items[i];
                        return _VideoCard(
                          key: ValueKey('${m.chatId}-${m.id}'),
                          message: m,
                          chatTitle: widget.account.chats[m.chatId]?.title ?? '未知会话',
                          account: widget.account,
                          onOpenChat: widget.onOpenChat == null ? null : () => widget.onOpenChat!(m.chatId),
                        );
                      },
                      childCount: _items.length,
                    ),
                  ),
                ),
                if (_hasMore)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 20),
                      child: Center(
                        child: OutlinedButton.icon(
                          onPressed: _loadingMore ? null : _loadMore,
                          icon: _loadingMore
                              ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.expand_more_rounded, size: 18),
                          label: Text(_loadingMore ? '正在加载…' : '加载更多'),
                        ),
                      ),
                    ),
                  )
                else
                  const SliverToBoxAdapter(child: SizedBox(height: 12)),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _VideoCard extends StatefulWidget {
  const _VideoCard({
    super.key,
    required this.message,
    required this.chatTitle,
    required this.account,
    this.onOpenChat,
  });

  final TgMessage message;
  final String chatTitle;
  final TdAccount account;
  final VoidCallback? onOpenChat;

  @override
  State<_VideoCard> createState() => _VideoCardState();
}

class _VideoCardState extends State<_VideoCard> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensureThumb());
  }

  Future<void> _ensureThumb() async {
    final m = widget.message;
    if (!mounted || m.videoThumbFileId <= 0 || m.videoThumbPath.isNotEmpty || m.videoThumbRequested) return;
    await widget.account.downloadVideoThumb(m);
    if (mounted) setState(() {});
  }

  Future<void> _play() async {
    if (_busy) return;
    final m = widget.message;
    setState(() => _busy = true);
    try {
      final target = await widget.account.prepareVideoPlayback(m);
      if (!mounted) return;
      if (target != null && target.isNotEmpty) {
        openVideoWithSystem(target);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('视频加载失败：${m.videoError ?? '未完成'}')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('视频加载失败：${e.toString().replaceFirst('Exception: ', '')}')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final m = widget.message;
    final title = m.videoName.trim().isNotEmpty
        ? m.videoName.trim()
        : (m.caption.trim().isNotEmpty ? m.caption.trim() : '未命名视频');
    final hasThumb = m.videoThumbPath.isNotEmpty && File(m.videoThumbPath).existsSync();
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (hasThumb)
                  Image.file(
                    File(m.videoThumbPath),
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => _placeholder(scheme),
                  )
                else
                  _placeholder(scheme),
                Material(
                  color: Colors.black.withValues(alpha: 0.22),
                  child: InkWell(
                    onTap: _busy ? null : _play,
                    child: Center(
                      child: Container(
                        width: 46,
                        height: 46,
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.45),
                          shape: BoxShape.circle,
                        ),
                        alignment: Alignment.center,
                        child: _busy
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white),
                              )
                            : const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 30),
                      ),
                    ),
                  ),
                ),
                if (m.videoDuration > 0)
                  Positioned(
                    right: 8,
                    bottom: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.62),
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Text(
                        formatDuration(m.videoDuration),
                        style: const TextStyle(fontSize: 11, color: Colors.white, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 5),
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: widget.onOpenChat,
                        borderRadius: BorderRadius.circular(6),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text(
                            widget.chatTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      formatChatListTime(m.date),
                      style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _placeholder(ColorScheme scheme) {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            scheme.primaryContainer.withValues(alpha: 0.55),
            scheme.surfaceContainerHighest,
          ],
        ),
      ),
      alignment: Alignment.center,
      child: Icon(Icons.movie_creation_outlined, size: 36, color: scheme.onPrimaryContainer.withValues(alpha: 0.45)),
    );
  }
}