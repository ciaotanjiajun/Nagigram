import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/link_text.dart';
import '../core/media_player.dart';
import '../core/message_playback.dart';
import '../core/models.dart';
import '../core/td_account.dart';
import '../core/telegram_link.dart';
import 'chat_view.dart' show openVideoWithSystem, openWithSystem;
import 'link_preview_card.dart';
import 'hashtag_search_page.dart';
import 'linkified_text.dart';
import 'media_player_page.dart';
import 'photo_preview_page.dart';
import 'widgets.dart';

/// 网盘：我的收藏 + 跨会话聚合文件 / 图片 / 视频消息，支持分页、下载并用系统程序打开。
class CloudPage extends StatefulWidget {
  const CloudPage({
    super.key,
    required this.account,
    this.swipeHandle,
    this.initialIndex = 0,
  });

  final TdAccount account;
  final SwipeEdgeHandle? swipeHandle;
  final int initialIndex;

  @override
  State<CloudPage> createState() => _CloudPageState();
}

class _CloudPageState extends State<CloudPage> {
  static const _tabs = <(String, String)>[
    ('saved', '收藏'),
    ('searchMessagesFilterDocument', '文件'),
    ('searchMessagesFilterPhoto', '图片'),
  ];

  int _index = 0;
  List<TgMessage> _items = [];
  final Set<String> _seen = {};
  String _nextOffset = '';
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  int _requestId = 0;
  bool _savedSearchOpen = false;
  String _savedQuery = '';
  String _savedTag = '';

  static String _textOf(TgMessage m) {
    final body = m.translatableText.trim();
    if (body.isNotEmpty) return body;
    if (m.isVideo) {
      final name = m.videoName.trim();
      if (name.isNotEmpty) return name;
    }
    if (m.isDocument) {
      final name = m.docName.trim();
      if (name.isNotEmpty) return name;
    }
    if (m.isAudio) {
      final perf = m.audioPerformer.trim();
      return perf.isEmpty ? m.audioLabel : '${m.audioLabel} · $perf';
    }
    if (m.isPhoto) return '图片';
    if (m.isVoice) return '语音消息';
    if (m.isSticker) return '贴纸';
    if (m.webPageTitle.trim().isNotEmpty) return m.webPageTitle.trim();
    if (m.webPageDescription.trim().isNotEmpty) return m.webPageDescription.trim();
    if (m.hasWebPage) return m.webPageLabel;
    return '消息';
  }

  bool _matchesSaved(TgMessage m) {
    final text = _textOf(m);
    if (_savedTag.isNotEmpty) {
      final lower = text.toLowerCase();
      if (!lower.contains('#${_savedTag.toLowerCase()}')) return false;
    }
    if (_savedQuery.isNotEmpty) {
      final lower = text.toLowerCase();
      final q = _savedQuery.toLowerCase();
      if (!lower.contains(q) && !lower.contains('#$q')) return false;
    }
    return true;
  }

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex.clamp(0, _tabs.length - 1);
    _load();
  }

  @override
  void didUpdateWidget(covariant CloudPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.account != widget.account) _load();
  }

  String get _filter => _tabs[_index].$1;

  Future<MediaSlice> _fetch(
    String filter, {
    String offset = '',
    int limit = 40,
  }) {
    if (filter == 'saved') {
      return widget.account.fetchSavedMessages(offset: offset, limit: limit);
    }
    return widget.account.searchMedia(filter, offset: offset, limit: limit);
  }

  Future<void> _load() async {
    final req = ++_requestId;
    final filter = _filter;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _error = null;
    });
    _items = [];
    _seen.clear();
    _nextOffset = '';
    _hasMore = false;
    try {
      final slice = await _fetch(filter, limit: 40);
      if (!mounted || req != _requestId) return;
      final list = <TgMessage>[];
      for (final m in slice.messages) {
        if (_seen.add('${m.chatId}:${m.id}')) list.add(m);
      }
      setState(() {
        _items = list;
        _nextOffset = slice.nextOffset;
        _hasMore = slice.hasMore;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || req != _requestId) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    final req = _requestId;
    final filter = _filter;
    final offset = _nextOffset;
    setState(() => _loadingMore = true);
    try {
      final slice = await _fetch(filter, offset: offset, limit: 40);
      if (!mounted || req != _requestId) return;
      setState(() {
        for (final m in slice.messages) {
          if (_seen.add('${m.chatId}:${m.id}')) _items.add(m);
        }
        _nextOffset = slice.nextOffset;
        _hasMore = slice.hasMore;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted || req != _requestId) return;
      setState(() => _loadingMore = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('加载更多失败：${e.toString().replaceFirst('Exception: ', '')}')),
      );
    }
  }

  void _switchTab(int i) {
    if (i == _index || i < 0 || i >= _tabs.length) return;
    setState(() {
      _index = i;
      _savedSearchOpen = false;
      _savedQuery = '';
      _savedTag = '';
    });
    _load();
  }

  void _toggleSavedSearch() {
    setState(() {
      _savedSearchOpen = !_savedSearchOpen;
      if (!_savedSearchOpen) _savedQuery = '';
    });
  }

  void _selectSavedTag(String tag) {
    setState(() {
      _savedTag = _savedTag == tag ? '' : tag;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    widget.swipeHandle?.update(index: _index, length: _tabs.length, active: true);
    final canPop = Navigator.of(context).canPop();
    return HorizontalSwipeListener(
      onSwipe: (delta) => _switchTab(_index + delta),
      child: Column(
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
                const Text('网盘', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
                const Spacer(),
                IconButton(
                  tooltip: '刷新网盘',
                  onPressed: _loading || _loadingMore ? null : _load,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: LayoutBuilder(
              builder: (context, constraints) => Align(
                alignment: Alignment.centerLeft,
                child: SizedBox(
                  width: constraints.maxWidth.clamp(0, 420).toDouble(),
                  child: SlidingTabBar(
                    tabs: [for (final t in _tabs) t.$2],
                    index: _index,
                    onChanged: _switchTab,
                  ),
                ),
              ),
            ),
          ),
          if (_index == 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        _savedTag.isNotEmpty
                            ? '我的收藏 · 话题 #$_savedTag'
                            : '我的收藏 · 共 ${_items.length} 条',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      if (_savedTag.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        IconButton(
                          tooltip: '清除话题筛选',
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(width: 28, height: 28),
                          onPressed: () => setState(() => _savedTag = ''),
                          icon: Icon(Icons.close_rounded, size: 16, color: scheme.onSurfaceVariant),
                        ),
                      ],
                      const Spacer(),
                      IconButton(
                        tooltip: _savedSearchOpen ? '关闭搜索' : '搜索收藏',
                        onPressed: _toggleSavedSearch,
                        icon: Icon(_savedSearchOpen ? Icons.close_rounded : Icons.search_rounded),
                      ),
                    ],
                  ),
                  if (_savedSearchOpen)
                    Padding(
                      padding: const EdgeInsets.only(top: 2, right: 4),
                      child: TextField(
                        key: const ValueKey('saved-search-field'),
                        autofocus: true,
                        onChanged: (v) => setState(() => _savedQuery = v.trim()),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: '搜索收藏内容或 #话题',
                          prefixIcon: const Icon(Icons.search_rounded, size: 19),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          const Divider(height: 1),
          Expanded(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 240),
              reverseDuration: const Duration(milliseconds: 180),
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
                  begin: const Offset(0.05, 0),
                  end: Offset.zero,
                ).animate(animation);
                return FadeTransition(
                  opacity: animation,
                  child: SlideTransition(position: slide, child: child),
                );
              },
              child: KeyedSubtree(
                key: ValueKey('cloud-tab-$_index'),
                child: _buildBody(context, scheme),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSavedTimeline(BuildContext context, ColorScheme scheme) {
    final filtered = _items.where(_matchesSaved).toList();
    if (filtered.isEmpty) {
      final hasFilter = _savedQuery.isNotEmpty || _savedTag.isNotEmpty;
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(hasFilter ? Icons.search_off_rounded : Icons.bookmark_border_rounded, size: 44, color: scheme.outline),
            const SizedBox(height: 12),
            Text(
              hasFilter ? '没有匹配的收藏' : '暂无收藏',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: scheme.onSurface),
            ),
            if (hasFilter) ...[
              const SizedBox(height: 6),
              Text(
                '已加载 ${_items.length} 条收藏，可继续加载更多或清除筛选',
                style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
              ),
            ],
          ],
        ),
      );
    }

    final entries = <Object>[];
    var lastDay = '';
    for (final m in filtered) {
      final dt = DateTime.fromMillisecondsSinceEpoch(m.date * 1000);
      final day = '${dt.year}-${dt.month}-${dt.day}';
      if (day != lastDay) {
        lastDay = day;
        entries.add(DateTime(dt.year, dt.month, dt.day));
      }
      entries.add(m);
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView.builder(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 24),
          itemCount: entries.length + (_hasMore ? 1 : 0),
          itemBuilder: (context, i) {
            if (i >= entries.length) {
              return Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 8),
                child: Center(
                  child: OutlinedButton.icon(
                    onPressed: _loadingMore ? null : _loadMore,
                    icon: _loadingMore
                        ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.expand_more_rounded, size: 18),
                    label: Text(_loadingMore ? '正在加载…' : '加载更多'),
                  ),
                ),
              );
            }
            final entry = entries[i];
            if (entry is DateTime) {
              return Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 10),
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest.withValues(alpha: 0.78),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '${entry.year}年${entry.month}月${entry.day}日',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              );
            }
            final m = entry as TgMessage;
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Align(
                alignment: Alignment.centerRight,
                child: _SavedRow(
                  key: ValueKey('saved-${m.chatId}-${m.id}'),
                  message: m,
                  account: widget.account,
                  onHashtag: _selectSavedTag,
                ),
              ),
            );
          },
        ),
      ),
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
              Icon(Icons.cloud_off_outlined, size: 44, color: scheme.onSurfaceVariant),
              const SizedBox(height: 12),
              const Text('读取网盘失败', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Text(_error!, textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, color: scheme.error)),
              const SizedBox(height: 16),
              FilledButton(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    if (_index == 0) return _buildSavedTimeline(context, scheme);
    if (_items.isEmpty) {
      final emptyLabel = switch (_index) {
        0 => '暂无收藏',
        1 => '暂无文件',
        _ => '暂无图片',
      };
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _index == 0 ? Icons.bookmark_border_rounded : Icons.cloud_outlined,
              size: 44,
              color: scheme.outline,
            ),
            const SizedBox(height: 12),
            Text(emptyLabel, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: scheme.onSurface)),
          ],
        ),
      );
    }
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: ListView.separated(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
          itemCount: _items.length + (_hasMore ? 1 : 0),
          separatorBuilder: (_, __) => const SizedBox(height: 8),
          itemBuilder: (context, i) {
            if (i >= _items.length) {
              return Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Center(
                  child: OutlinedButton.icon(
                    onPressed: _loadingMore ? null : _loadMore,
                    icon: _loadingMore
                        ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.expand_more_rounded, size: 18),
                    label: Text(_loadingMore ? '正在加载…' : '加载更多'),
                  ),
                ),
              );
            }
            final m = _items[i];
            final chatTitle = _index == 0
                ? '我的收藏'
                : (widget.account.chats[m.chatId]?.title ?? '未知会话');
            if (_index == 0) {
              return _SavedRow(
                key: ValueKey('saved-${m.chatId}-${m.id}'),
                message: m,
                account: widget.account,
              );
            }
            if (_index == 2) {
              return _PhotoRow(
                key: ValueKey('${m.chatId}-${m.id}'),
                message: m,
                chatTitle: chatTitle,
                account: widget.account,
              );
            }
            return _MediaRow(
              key: ValueKey('${m.chatId}-${m.id}'),
              message: m,
              chatTitle: chatTitle,
              account: widget.account,
              videoMode: _index == 3,
            );
          },
        ),
      ),
    );
  }
}

String _formatBytes(int bytes) {
  if (bytes <= 0) return '';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

IconData _fileIcon(String name) {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  if (ext == 'pdf') return Icons.picture_as_pdf_outlined;
  if (const {'zip', 'rar', '7z', 'tar', 'gz', 'bz2', 'xz'}.contains(ext)) return Icons.folder_zip_outlined;
  if (const {'doc', 'docx', 'odt', 'rtf'}.contains(ext)) return Icons.description_outlined;
  if (const {'xls', 'xlsx', 'csv', 'ods'}.contains(ext)) return Icons.table_chart_outlined;
  if (const {'ppt', 'pptx', 'odp'}.contains(ext)) return Icons.slideshow_outlined;
  if (const {'mp4', 'mov', 'mkv', 'avi', 'webm', 'm4v'}.contains(ext)) return Icons.movie_outlined;
  if (const {'mp3', 'wav', 'flac', 'ogg', 'm4a', 'aac'}.contains(ext)) return Icons.audiotrack_outlined;
  if (const {'jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp', 'heic'}.contains(ext)) return Icons.image_outlined;
  if (const {'apk', 'exe', 'dmg', 'deb', 'msi'}.contains(ext)) return Icons.install_desktop_outlined;
  if (const {'txt', 'md', 'json', 'xml', 'yaml', 'yml', 'log'}.contains(ext)) return Icons.article_outlined;
  return Icons.insert_drive_file_outlined;
}

class _SavedRow extends StatefulWidget {
  const _SavedRow({super.key, required this.message, required this.account, this.onHashtag});

  final TgMessage message;
  final TdAccount account;
  final ValueChanged<String>? onHashtag;

  @override
  State<_SavedRow> createState() => _SavedRowState();
}

class _SavedRowState extends State<_SavedRow> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (m.isPhoto) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _ensurePhoto());
    } else if (m.isVideo) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _ensureThumb());
    }
  }

  Future<void> _ensurePhoto() async {
    if (!mounted || !m.isPhoto || m.photoFileId <= 0 || m.photoLoading) return;
    if (m.photoPath.isNotEmpty && File(m.photoPath).existsSync()) return;
    await acc.downloadPhoto(m);
    if (mounted) setState(() {});
  }

  Future<void> _ensureThumb() async {
    if (!mounted || m.videoThumbFileId == 0 || m.videoThumbPath.isNotEmpty || m.videoThumbRequested) return;
    await acc.downloadVideoThumb(m);
    if (mounted) setState(() {});
  }

  TgMessage get m => widget.message;
  TdAccount get acc => widget.account;

  List<TextLink> get _links =>
      (m.isPhoto || m.isDocument || m.isVoice || m.isAudio || m.isVideo)
      ? m.captionLinks
      : m.textLinks;

  String get _text {
    final body = m.translatableText.trim();
    if (body.isNotEmpty) return body;
    if (m.isVideo) {
      final name = m.videoName.trim();
      if (name.isNotEmpty) return name;
    }
    if (m.isDocument) {
      final name = m.docName.trim();
      if (name.isNotEmpty) return name;
    }
    if (m.isAudio) {
      final perf = m.audioPerformer.trim();
      return perf.isEmpty ? m.audioLabel : '${m.audioLabel} · $perf';
    }
    if (m.isPhoto) return '图片';
    if (m.isVoice) return '语音消息';
    if (m.isSticker) return '贴纸';
    if (m.webPageTitle.trim().isNotEmpty) return m.webPageTitle.trim();
    if (m.webPageDescription.trim().isNotEmpty) return m.webPageDescription.trim();
    if (m.hasWebPage) return m.webPageLabel;
    return '消息';
  }

  bool get _bodyMentionsWebPage {
    if (!m.hasWebPage) return false;
    final body = _text;
    final label = m.webPageLabel.trim();
    return body.contains(m.webPageUrl.trim()) || (label.isNotEmpty && body.contains(label));
  }

  List<TextLink> get _resolvedLinks => resolveLinks(_text, _links);

  /// 收藏详情里需要列出的全部链接：链接预览优先，其后是正文与说明里解析出的链接。
  List<({String label, String url})> get _allLinks {
    final out = <({String label, String url})>[];
    final seen = <String>{};
    void add(String rawUrl, String rawLabel) {
      final url = rawUrl.trim();
      if (url.isEmpty || !seen.add(url)) return;
      final label = rawLabel.trim().isEmpty ? url : rawLabel.trim();
      out.add((label: label, url: url));
    }

    if (m.hasWebPage) add(m.webPageUrl, m.webPageLabel);
    for (final link in _resolvedLinks) {
      add(link.url, link.label);
    }
    return out;
  }

  String get _primaryLink {
    if (m.hasWebPage) return m.webPageUrl.trim();
    final links = _resolvedLinks;
    return links.isEmpty ? '' : links.first.url;
  }

  Future<bool> _openLinkOrHashtag(String url, {BuildContext? dialogContext}) async {
    final tag = hashtagFromUrl(url);
    if (tag.isNotEmpty) {
      if (dialogContext != null && Navigator.of(dialogContext).canPop()) {
        Navigator.pop(dialogContext);
      }
      final opened = await HashtagSearchLauncher.open(tag);
      if (opened) return true;
      widget.onHashtag?.call(tag);
      return true;
    }
    return openLinkUrl(url);
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _openMedia({
    required String Function() pathOf,
    required Future<void> Function() download,
    required String? Function() errorOf,
    required String fallbackError,
    bool video = false,
    Future<String?> Function()? prepareVideo,
  }) async {
    if (_busy) return;
    final local = pathOf();
    if (local.isNotEmpty && File(local).existsSync()) {
      if (video) {
        openVideoWithSystem(local);
      } else {
        openWithSystem(local);
      }
      return;
    }
    setState(() => _busy = true);
    try {
      if (video && prepareVideo != null) {
        final target = await prepareVideo();
        if (!mounted) return;
        if (target != null && target.isNotEmpty) {
          openVideoWithSystem(target);
        } else {
          _snack('视频加载失败：${errorOf() ?? fallbackError}');
        }
        return;
      }
      await download();
      if (!mounted) return;
      final next = pathOf();
      if (next.isNotEmpty && File(next).existsSync()) {
        if (video) {
          openVideoWithSystem(next);
        } else {
          openWithSystem(next);
        }
      } else {
        _snack('下载失败：${errorOf() ?? fallbackError}');
      }
    } catch (e) {
      if (mounted) _snack('加载失败：${e.toString().replaceFirst('Exception: ', '')}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _playInAppPlayer({required bool voice}) async {
    if (_busy) return;
    final track = voice
        ? voicePlaybackTrack(acc, m, extraSubtitle: '我的收藏')
        : audioPlaybackTrack(acc, m, extraSubtitle: '我的收藏');
    unawaited(MediaPlayerController.instance.openQueue([track]));
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const MediaPlayerPage()),
    );
  }

  Future<void> _openSticker() async {
    if (_busy) return;
    if (m.stickerPath.isNotEmpty && File(m.stickerPath).existsSync()) {
      openPhotoPreview(context, m.stickerPath);
      return;
    }
    setState(() => _busy = true);
    try {
      await acc.downloadSticker(m);
      if (!mounted) return;
      if (m.stickerPath.isNotEmpty && File(m.stickerPath).existsSync()) {
        openPhotoPreview(context, m.stickerPath);
      } else {
        _snack('下载失败：${m.stickerError ?? '未完成'}');
      }
    } catch (e) {
      if (mounted) _snack('下载失败：${e.toString().replaceFirst('Exception: ', '')}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _open() async {
    if (_busy) return;
    if (m.isPhoto) {
      await showDialog<void>(
        context: context,
        builder: (_) => _PhotoPreviewDialog(
          message: m,
          chatTitle: '我的收藏',
          account: acc,
        ),
      );
      return;
    }
    if (m.isSticker) {
      await _openSticker();
      return;
    }
    if (m.isVideo) {
      await _openMedia(
        pathOf: () => m.videoPath,
        download: () => acc.downloadVideo(m),
        prepareVideo: () => acc.prepareVideoPlayback(m),
        errorOf: () => m.videoError,
        fallbackError: '未完成',
        video: true,
      );
      return;
    }
    if (m.isDocument) {
      await _openMedia(
        pathOf: () => m.docPath,
        download: () => acc.downloadDocument(m),
        errorOf: () => m.docError,
        fallbackError: '未完成',
      );
      return;
    }
    if (m.isVoice) {
      await _playInAppPlayer(voice: true);
      return;
    }
    if (m.isAudio) {
      await _playInAppPlayer(voice: false);
      return;
    }
    await _showTextDialog();
  }

  Future<void> _showTextDialog() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        final primary = _primaryLink;
        final telegramPrimary = primary.isNotEmpty && parseTelegramLinkTarget(primary) != null;
        final allLinks = _allLinks;
        return AlertDialog(
          icon: Icon(Icons.bookmark_rounded, color: scheme.primary),
          title: const Text('我的收藏'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LinkifiedText(
                    _text,
                    links: _links,
                    style: const TextStyle(fontSize: 14.5, height: 1.5),
                    opener: (url) => _openLinkOrHashtag(url, dialogContext: ctx),
                  ),
                  if (m.hasWebPage && !_bodyMentionsWebPage) ...[
                    const SizedBox(height: 10),
                    WebPageLinkCard(message: m),
                  ],
                  if (allLinks.length > 1) ...[
                    const SizedBox(height: 14),
                    Text(
                      '全部链接 · ${allLinks.length}',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 6),
                    for (final link in allLinks)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              Navigator.pop(ctx);
                              await _openLinkOrHashtag(link.url);
                            },
                            icon: Icon(
                              parseTelegramLinkTarget(link.url) != null
                                  ? Icons.send_rounded
                                  : Icons.link_rounded,
                              size: 16,
                            ),
                            label: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 320),
                              child: Text(
                                link.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('关闭'),
            ),
            TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: _text));
                if (ctx.mounted) Navigator.pop(ctx);
                _snack('已复制收藏内容');
              },
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: const Text('复制'),
            ),
            if (primary.isNotEmpty)
              FilledButton.icon(
                onPressed: () async {
                  Navigator.pop(ctx);
                  await _openLinkOrHashtag(primary);
                },
                icon: Icon(telegramPrimary ? Icons.open_in_new_rounded : Icons.link_rounded, size: 17),
                label: Text(telegramPrimary ? '在应用内打开' : '打开链接'),
              ),
          ],
        );
      },
    );
  }

  Widget _photoPlaceholder(ColorScheme scheme) {
    final loading = m.photoLoading || (m.photoFileId > 0 && m.photoPath.isEmpty);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.14),
      ),
      child: Center(
        child: loading
            ? SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(strokeWidth: 2.6, color: scheme.primary),
              )
            : Icon(Icons.image_outlined, size: 42, color: scheme.primary.withValues(alpha: 0.75)),
      ),
    );
  }

  Widget _videoCoverPlaceholder(ColorScheme scheme) {
    final loading = m.videoThumbLoading || (m.videoThumbFileId != 0 && m.videoThumbPath.isEmpty);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.14),
      ),
      child: Center(
        child: loading
            ? SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(strokeWidth: 2.6, color: scheme.primary),
              )
            : Icon(Icons.movie_outlined, size: 42, color: scheme.primary.withValues(alpha: 0.75)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = scheme.onPrimaryContainer;
    final viewWidth = MediaQuery.sizeOf(context).width;
    final maxBubble = viewWidth > 700 ? 560.0 : viewWidth * 0.84;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxBubble),
      child: Material(
        color: scheme.primaryContainer,
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(18),
            topRight: Radius.circular(18),
            bottomLeft: Radius.circular(18),
            bottomRight: Radius.circular(5),
          ),
          side: BorderSide(color: scheme.primary.withValues(alpha: 0.16)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _busy ? null : _open,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(13, 10, 11, 7),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (m.isPhoto) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: SizedBox(
                      width: maxBubble - 24,
                      height: 170,
                      child: m.photoPath.isNotEmpty && File(m.photoPath).existsSync()
                          ? Image.file(
                              File(m.photoPath),
                              fit: BoxFit.cover,
                              gaplessPlayback: true,
                              errorBuilder: (_, __, ___) => _photoPlaceholder(scheme),
                            )
                          : _photoPlaceholder(scheme),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                if (m.isVideo) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: SizedBox(
                      width: maxBubble - 24,
                      height: 150,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (m.videoThumbPath.isNotEmpty && File(m.videoThumbPath).existsSync())
                            Image.file(
                              File(m.videoThumbPath),
                              fit: BoxFit.cover,
                              gaplessPlayback: true,
                              errorBuilder: (_, __, ___) => _videoCoverPlaceholder(scheme),
                            )
                          else
                            _videoCoverPlaceholder(scheme),
                          Center(
                            child: Container(
                              width: 42,
                              height: 42,
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.5),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(Icons.play_arrow_rounded, size: 30, color: Colors.white),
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
                  ),
                  const SizedBox(height: 8),
                ],
                LinkifiedText(
                  _text,
                  links: _links,
                  style: TextStyle(fontSize: 15, height: 1.42, color: fg),
                  opener: (url) => _openLinkOrHashtag(url),
                ),
                const SizedBox(height: 5),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_busy) ...[
                      SizedBox(
                        width: 11,
                        height: 11,
                        child: CircularProgressIndicator(strokeWidth: 1.8, color: fg.withValues(alpha: 0.7)),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Text(
                      formatTimeHm(m.date),
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w500,
                        color: fg.withValues(alpha: 0.68),
                      ),
                    ),
                    const SizedBox(width: 3),
                    Icon(Icons.check_rounded, size: 13, color: fg.withValues(alpha: 0.72)),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MediaRow extends StatefulWidget {
  const _MediaRow({
    super.key,
    required this.message,
    required this.chatTitle,
    required this.account,
    this.videoMode = false,
  });

  final TgMessage message;
  final String chatTitle;
  final TdAccount account;
  final bool videoMode;

  @override
  State<_MediaRow> createState() => _MediaRowState();
}

class _MediaRowState extends State<_MediaRow> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (widget.videoMode) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _ensureThumb());
    }
  }

  Future<void> _ensureThumb() async {
    final m = widget.message;
    if (!mounted || m.videoThumbFileId == 0 || m.videoThumbPath.isNotEmpty || m.videoThumbRequested) return;
    await widget.account.downloadVideoThumb(m);
    if (mounted) setState(() {});
  }

  String get _localPath => widget.videoMode ? widget.message.videoPath : widget.message.docPath;

  Future<void> _openOrDownload() async {
    if (_busy) return;
    final m = widget.message;
    if (_localPath.isNotEmpty && File(_localPath).existsSync()) {
      if (widget.videoMode) {
        openVideoWithSystem(_localPath);
      } else {
        openWithSystem(_localPath);
      }
      return;
    }
    setState(() => _busy = true);
    try {
      if (widget.videoMode) {
        final target = await widget.account.prepareVideoPlayback(m);
        if (!mounted) return;
        if (target != null && target.isNotEmpty) {
          openVideoWithSystem(target);
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('视频加载失败：${m.videoError ?? '未完成'}')),
          );
        }
        return;
      }
      await widget.account.downloadDocument(m);
      if (!mounted) return;
      final path = _localPath;
      if (path.isNotEmpty && File(path).existsSync()) {
        openWithSystem(path);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('下载失败：${m.docError ?? '未完成'}')),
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
    final rawName = widget.videoMode
        ? (m.videoName.trim().isNotEmpty ? m.videoName.trim() : (m.caption.trim().isNotEmpty ? m.caption.trim() : '未命名视频'))
        : (m.docName.trim().isNotEmpty ? m.docName.trim() : '未命名文件');
    final size = _formatBytes(widget.videoMode ? m.videoSize : m.docSize);
    final parts = <String>[
      if (widget.videoMode && m.videoDuration > 0) formatDuration(m.videoDuration),
      if (size.isNotEmpty) size,
      widget.chatTitle,
      formatChatListTime(m.date),
    ];
    final hasLocal = _localPath.isNotEmpty && File(_localPath).existsSync();
    final hasThumb = widget.videoMode &&
        m.videoThumbPath.isNotEmpty &&
        File(m.videoThumbPath).existsSync();
    final icon = widget.videoMode ? Icons.movie_outlined : _fileIcon(rawName);
    return Material(
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.45)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _busy ? null : _openOrDownload,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
          child: Row(
            children: [
              if (widget.videoMode)
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: SizedBox(
                    width: 88,
                    height: 58,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (hasThumb)
                          Image.file(
                            File(m.videoThumbPath),
                            fit: BoxFit.cover,
                            gaplessPlayback: true,
                            errorBuilder: (_, __, ___) => ColoredBox(
                              color: scheme.primaryContainer.withValues(alpha: 0.7),
                              child: Icon(icon, size: 24, color: scheme.onPrimaryContainer),
                            ),
                          )
                        else
                          ColoredBox(
                            color: scheme.primaryContainer.withValues(alpha: 0.7),
                            child: Icon(icon, size: 24, color: scheme.onPrimaryContainer),
                          ),
                        Center(
                          child: Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.5),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(Icons.play_arrow_rounded, size: 21, color: Colors.white),
                          ),
                        ),
                        if (m.videoDuration > 0)
                          Positioned(
                            right: 4,
                            bottom: 4,
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.62),
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(
                                formatDuration(m.videoDuration),
                                style: const TextStyle(fontSize: 10, color: Colors.white, fontWeight: FontWeight.w600),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                )
              else
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(icon, size: 22, color: scheme.onPrimaryContainer),
                ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      rawName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      parts.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              if (_busy)
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2)),
                )
              else
                IconButton(
                  tooltip: hasLocal ? '打开' : (widget.videoMode ? '播放' : '下载'),
                  onPressed: _openOrDownload,
                  icon: Icon(hasLocal ? Icons.open_in_new_rounded : (widget.videoMode ? Icons.play_circle_outline_rounded : Icons.download_rounded)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PhotoRow extends StatefulWidget {
  const _PhotoRow({
    super.key,
    required this.message,
    required this.chatTitle,
    required this.account,
  });

  final TgMessage message;
  final String chatTitle;
  final TdAccount account;

  @override
  State<_PhotoRow> createState() => _PhotoRowState();
}

class _PhotoRowState extends State<_PhotoRow> {
  Future<void> _open() async {
    await showDialog<void>(
      context: context,
      builder: (_) => _PhotoPreviewDialog(
        message: widget.message,
        chatTitle: widget.chatTitle,
        account: widget.account,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final m = widget.message;
    final title = m.caption.trim().isNotEmpty ? m.caption.trim() : '图片';
    final hasThumb = m.photoPath.isNotEmpty && File(m.photoPath).existsSync();
    return Material(
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.45)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _open,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: hasThumb
                      ? Image.file(File(m.photoPath), fit: BoxFit.cover)
                      : ColoredBox(
                          color: scheme.primaryContainer.withValues(alpha: 0.7),
                          child: Icon(Icons.image_outlined, size: 22, color: scheme.onPrimaryContainer),
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${widget.chatTitle} · ${formatChatListTime(m.date)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                tooltip: '查看图片',
                onPressed: _open,
                icon: const Icon(Icons.visibility_outlined),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PhotoPreviewDialog extends StatefulWidget {
  const _PhotoPreviewDialog({
    required this.message,
    required this.chatTitle,
    required this.account,
  });

  final TgMessage message;
  final String chatTitle;
  final TdAccount account;

  @override
  State<_PhotoPreviewDialog> createState() => _PhotoPreviewDialogState();
}

class _PhotoPreviewDialogState extends State<_PhotoPreviewDialog> {
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensureLoaded());
  }

  Future<void> _ensureLoaded() async {
    final m = widget.message;
    if (m.photoPath.isNotEmpty && File(m.photoPath).existsSync()) return;
    if (m.photoFileId <= 0) {
      setState(() => _error = '这张图片没有可下载的源文件');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await widget.account.downloadPhoto(m);
      if (!mounted) return;
      setState(() {
        _loading = false;
        if (m.photoPath.isEmpty || !File(m.photoPath).existsSync()) {
          _error = m.photoError ?? '图片下载未完成';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final m = widget.message;
    final title = m.caption.trim().isNotEmpty ? m.caption.trim() : (widget.chatTitle);
    final hasImage = m.photoPath.isNotEmpty && File(m.photoPath).existsSync();
    final imageHeight = (MediaQuery.sizeOf(context).height * 0.55).clamp(220.0, 500.0);
    final caption = m.caption.trim();
    final pageLabel = m.webPageLabel.trim();
    final showPage = m.hasWebPage &&
        !(caption.contains(m.webPageUrl.trim()) || (pageLabel.isNotEmpty && caption.contains(pageLabel)));
    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            SizedBox(
              height: imageHeight,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: Container(
                    color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
                    width: double.infinity,
                    alignment: Alignment.center,
                    child: hasImage
                        ? MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: () => openPhotoPreview(context, m.photoPath),
                              child: Image.file(
                                File(m.photoPath),
                                fit: BoxFit.contain,
                                errorBuilder: (_, __, ___) => _errorBox(scheme, '图片加载失败'),
                              ),
                            ),
                          )
                        : _loading
                            ? const Padding(
                                padding: EdgeInsets.all(36),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2.4)),
                                    SizedBox(height: 12),
                                    Text('正在下载图片…', style: TextStyle(fontSize: 13)),
                                  ],
                                ),
                              )
                            : _errorBox(scheme, _error ?? '暂无图片'),
                  ),
                ),
              ),
            ),
            if (caption.isNotEmpty || showPage)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 150),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (caption.isNotEmpty)
                          LinkifiedText(
                            m.caption,
                            links: m.captionLinks,
                            style: const TextStyle(fontSize: 14, height: 1.45),
                          ),
                        if (showPage) ...[
                          if (caption.isNotEmpty) const SizedBox(height: 8),
                          WebPageLinkCard(message: m),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            if (_error != null && !hasImage && !_loading)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Align(
                  child: FilledButton(onPressed: _ensureLoaded, child: const Text('重试')),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _errorBox(ColorScheme scheme, String text) {
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.broken_image_outlined, size: 34, color: scheme.onSurfaceVariant),
          const SizedBox(height: 10),
          Text(text, textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
        ],
      ),
    );
  }
}