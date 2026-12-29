import 'package:flutter/material.dart';

import '../core/media_player.dart';
import 'touch_feedback.dart';

String _formatPlaybackDuration(Duration duration) {
  final total = duration.inSeconds < 0 ? 0 : duration.inSeconds;
  final m = total ~/ 60;
  final s = (total % 60).toString().padLeft(2, '0');
  return '$m:$s';
}

/// 应用内统一媒体播放器：播放进度 · 暂停 · 上一首下一首 · 队列管理。
/// 音乐播单、音频消息、收藏音频与下载管理都跳转到这个页面。
class MediaPlayerPage extends StatelessWidget {
  const MediaPlayerPage({super.key, this.controller});

  final MediaPlayerController? controller;

  MediaPlayerController get _c => controller ?? MediaPlayerController.instance;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('正在播放'),
        actions: [
          AnimatedBuilder(
            animation: _c,
            builder: (context, _) => IconButton(
              tooltip: '清空队列',
              onPressed: _c.hasTrack
                  ? TouchFeedback.onTap(() => _c.stop())
                  : null,
              icon: const Icon(Icons.clear_all_rounded),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, _) {
            final track = _c.current;
            if (track == null) {
              return _EmptyPlayer(scheme: scheme);
            }
            final duration = _c.duration;
            final position = _c.position;
            final progress = duration.inMilliseconds <= 0
                ? 0.0
                : (position.inMilliseconds / duration.inMilliseconds)
                      .clamp(0.0, 1.0);
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(18, 10, 18, 28),
                  children: [
                    Container(
                      padding: const EdgeInsets.fromLTRB(18, 24, 18, 22),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            scheme.primaryContainer,
                            scheme.surfaceContainerHigh,
                          ],
                        ),
                        borderRadius: BorderRadius.circular(26),
                      ),
                      child: Column(
                        children: [
                          Container(
                            width: 116,
                            height: 116,
                            decoration: BoxDecoration(
                              color: scheme.primary,
                              borderRadius: BorderRadius.circular(28),
                              boxShadow: [
                                BoxShadow(
                                  color: scheme.primary.withValues(alpha: 0.28),
                                  blurRadius: 22,
                                  offset: const Offset(0, 10),
                                ),
                              ],
                            ),
                            child: Icon(
                              Icons.graphic_eq_rounded,
                              size: 54,
                              color: scheme.onPrimary,
                            ),
                          ),
                          const SizedBox(height: 20),
                          Text(
                            track.title,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 21,
                              fontWeight: FontWeight.w800,
                              color: scheme.onSurface,
                            ),
                          ),
                          if (track.subtitle.trim().isNotEmpty) ...[
                            const SizedBox(height: 5),
                            Text(
                              track.subtitle.trim(),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 13.5,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                          const SizedBox(height: 4),
                          Text(
                            _c.usesSystemFallback
                                ? '应用内队列 · 当前曲目使用系统播放组件'
                                : '应用内播放器 · 自动连续播放',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: scheme.onSurfaceVariant.withValues(
                                alpha: 0.85,
                              ),
                            ),
                          ),
                          const SizedBox(height: 18),
                          if (_c.loading)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 16),
                              child: Column(
                                children: [
                                  CircularProgressIndicator(),
                                  SizedBox(height: 10),
                                  Text('正在加载音频…'),
                                ],
                              ),
                            )
                          else ...[
                            Slider(
                              value: progress,
                              onChanged: duration.inMilliseconds <= 0
                                  ? null
                                  : TouchFeedback.onChanged<double>((v) {
                                      _c.seek(
                                        Duration(
                                          milliseconds:
                                              (duration.inMilliseconds * v)
                                                  .round(),
                                        ),
                                      );
                                    }),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 4),
                              child: Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    _formatPlaybackDuration(position),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                  Text(
                                    _formatPlaybackDuration(duration),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (_c.error != null) ...[
                              const SizedBox(height: 12),
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: scheme.errorContainer,
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: Column(
                                  children: [
                                    Text(
                                      _c.error!,
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        color: scheme.onErrorContainer,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    FilledButton.tonalIcon(
                                      onPressed: TouchFeedback.onTap(
                                        () => _c.playAt(_c.currentIndex),
                                      ),
                                      icon: const Icon(Icons.refresh_rounded),
                                      label: const Text('重试'),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                            const SizedBox(height: 8),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                IconButton(
                                  tooltip: '上一首',
                                  iconSize: 34,
                                  onPressed: TouchFeedback.onTap(
                                    () => _c.previous(),
                                  ),
                                  icon: const Icon(Icons.skip_previous_rounded),
                                ),
                                const SizedBox(width: 14),
                                FilledButton(
                                  onPressed: TouchFeedback.onTap(
                                    () => _c.toggle(),
                                    haptic: TouchHaptic.medium,
                                  ),
                                  style: FilledButton.styleFrom(
                                    shape: const CircleBorder(),
                                    padding: const EdgeInsets.all(18),
                                  ),
                                  child: Icon(
                                    _c.playing
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded,
                                    size: 34,
                                  ),
                                ),
                                const SizedBox(width: 14),
                                IconButton(
                                  tooltip: '下一首',
                                  iconSize: 34,
                                  onPressed: TouchFeedback.onTap(
                                    () => _c.next(),
                                  ),
                                  icon: const Icon(Icons.skip_next_rounded),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Icon(
                          Icons.queue_music_rounded,
                          size: 19,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '播放队列 · ${_c.queue.length} 首',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                        Text(
                          '${_c.currentIndex + 1} / ${_c.queue.length}',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    for (var i = 0; i < _c.queue.length; i++)
                      _QueueRow(
                        key: ValueKey('queue-${_c.queue[i].id}-$i'),
                        index: i,
                        track: _c.queue[i],
                        active: i == _c.currentIndex,
                        playing: i == _c.currentIndex && _c.playing,
                        onTap: () => _c.playAt(i),
                        onRemove: () => _c.removeAt(i),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _EmptyPlayer extends StatelessWidget {
  const _EmptyPlayer({required this.scheme});

  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.headphones_rounded,
              size: 52,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            const Text(
              '当前没有播放内容',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(
              '从音乐播单、收藏音频或消息里的音频点击播放，就会加入应用内队列并连续播放。',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

class _QueueRow extends StatelessWidget {
  const _QueueRow({
    super.key,
    required this.index,
    required this.track,
    required this.active,
    required this.playing,
    required this.onTap,
    required this.onRemove,
  });

  final int index;
  final PlaybackTrack track;
  final bool active;
  final bool playing;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Material(
        color: active
            ? scheme.primaryContainer.withValues(alpha: 0.62)
            : scheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: active
                ? scheme.primary.withValues(alpha: 0.4)
                : scheme.outlineVariant.withValues(alpha: 0.4),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: TouchFeedback.onTap(onTap),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 9, 4, 9),
            child: Row(
              children: [
                SizedBox(
                  width: 24,
                  child: active
                      ? Icon(
                          playing
                              ? Icons.graphic_eq_rounded
                              : Icons.pause_circle_outline_rounded,
                          size: 18,
                          color: scheme.primary,
                        )
                      : Text(
                          '${index + 1}'.padLeft(2, '0'),
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        track.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                          color: scheme.onSurface,
                        ),
                      ),
                      if (track.subtitle.trim().isNotEmpty)
                        Text(
                          track.subtitle.trim(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '移出队列',
                  onPressed: TouchFeedback.onTap(
                    onRemove,
                    haptic: TouchHaptic.heavy,
                  ),
                  icon: Icon(
                    Icons.close_rounded,
                    size: 18,
                    color: scheme.onSurfaceVariant,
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

/// 主页底部的迷你播放条：常驻展示当前曲目，点击进入完整播放器。
class MiniPlayerBar extends StatelessWidget {
  const MiniPlayerBar({super.key, this.controller});

  final MediaPlayerController? controller;

  MediaPlayerController get _c => controller ?? MediaPlayerController.instance;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        final track = _c.current;
        if (track == null) return const SizedBox.shrink();
        final subtitle = _c.error != null
            ? _c.error!
            : (_c.loading
                  ? '正在加载…'
                  : (track.subtitle.trim().isNotEmpty
                        ? track.subtitle.trim()
                        : (_c.playing ? '正在播放' : '已暂停')));
        return Material(
          color: scheme.surfaceContainerHigh,
          child: InkWell(
            onTap: TouchFeedback.onTap(() {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => MediaPlayerPage(controller: controller),
                ),
              );
            }),
            child: Container(
              height: 62,
              padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(
                    color: scheme.outlineVariant.withValues(alpha: 0.45),
                  ),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      _c.loading
                          ? Icons.hourglass_top_rounded
                          : Icons.graphic_eq_rounded,
                      color: scheme.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface,
                          ),
                        ),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: _c.error != null
                                ? scheme.error
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: _c.playing ? '暂停' : '播放',
                    onPressed: _c.loading
                        ? null
                        : TouchFeedback.onTap(
                            () => _c.toggle(),
                            haptic: TouchHaptic.medium,
                          ),
                    icon: Icon(
                      _c.playing
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      color: scheme.primary,
                    ),
                  ),
                  IconButton(
                    tooltip: '下一首',
                    onPressed: TouchFeedback.onTap(() => _c.next()),
                    icon: const Icon(Icons.skip_next_rounded),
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