import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/link_text.dart';
import '../core/models.dart';
import '../core/td_account.dart';
import 'linkified_text.dart';
import 'photo_preview_page.dart';
import 'translator_labels.dart';
import 'widgets.dart';

/// 频道 Timeline：把已加入频道最近的帖子聚合成一条按时间倒序的信息流（对应 Turrit 的 Timeline）。
/// 支持分页「加载更多」，点卡片标题可跳到对应频道的会话页。
class TimelinePage extends StatefulWidget {
  const TimelinePage({
    super.key,
    required this.state,
    required this.account,
    this.onOpenChat,
  });

  final AppState state;
  final TdAccount account;
  final ValueChanged<int>? onOpenChat;

  @override
  State<TimelinePage> createState() => _TimelinePageState();
}

class _TimelinePageState extends State<TimelinePage> {
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  List<TimelinePost> _posts = const [];
  final Set<String> _seen = {};
  Map<int, int> _cursors = {};
  Set<int> _exhausted = {};
  bool _hasMore = false;
  Map<int, int> _read = {};
  int _newCount = 0;
  StreamSubscription<TgMessage>? _newSub;

  @override
  void initState() {
    super.initState();
    _read = widget.account.loadTimelineReadPositions();
    _newSub = widget.account.newMessages.listen(_onNewMessage);
    _load();
  }

  @override
  void didUpdateWidget(covariant TimelinePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.account != widget.account) {
      unawaited(_newSub?.cancel());
      _read = widget.account.loadTimelineReadPositions();
      _newSub = widget.account.newMessages.listen(_onNewMessage);
      _load();
    }
  }

  @override
  void dispose() {
    unawaited(_newSub?.cancel());
    super.dispose();
  }

  int _totalChannels() => widget.account.chats.values
      .where((c) => c.isChannel && c.inMainList)
      .length;

  Set<int> _timelineChannelIds() {
    final channels =
        widget.account.chats.values
            .where((c) => c.isChannel && c.inMainList)
            .toList()
          ..sort((a, b) => b.lastDate.compareTo(a.lastDate));
    return channels.take(12).map((c) => c.id).toSet();
  }

  int _countUnread(List<TimelinePost> posts, Map<int, int> read) =>
      posts.where((p) => timelinePostIsUnread(p, read)).length;

  void _onNewMessage(TgMessage message) {
    if (!mounted) return;
    final chat = widget.account.chats[message.chatId];
    if (chat == null || !chat.isChannel || !chat.inMainList) return;
    if (!_timelineChannelIds().contains(message.chatId)) return;
    if (message.translatableText.trim().isEmpty) return;
    final key = '${message.chatId}:${message.id}';
    if (_seen.contains(key)) return;
    setState(() {
      _seen.add(key);
      _posts = <TimelinePost>[
        TimelinePost(
          chatId: message.chatId,
          chatTitle: chat.title,
          message: message,
        ),
        ..._posts,
      ]..sort((a, b) => b.message.date.compareTo(a.message.date));
      _newCount = _countUnread(_posts, _read);
    });
  }

  void _markAllRead() {
    if (_posts.isEmpty) return;
    final next = Map<int, int>.of(_read);
    for (final post in _posts) {
      final current = next[post.chatId] ?? 0;
      if (post.message.id > current) next[post.chatId] = post.message.id;
    }
    widget.account.saveTimelineReadPositions(next);
    setState(() {
      _read = next;
      _newCount = 0;
    });
  }

  void _markChannelRead(int chatId) {
    final next = Map<int, int>.of(_read);
    var changed = false;
    for (final post in _posts.where((p) => p.chatId == chatId)) {
      final current = next[chatId] ?? 0;
      if (post.message.id > current) {
        next[chatId] = post.message.id;
        changed = true;
      }
    }
    if (!changed) return;
    widget.account.saveTimelineReadPositions(next);
    setState(() {
      _read = next;
      _newCount = _countUnread(_posts, next);
    });
  }

  /// 合并一页结果：去重、推进游标、判断是否还有更多。
  void _applySlice(TimelineSlice slice, List<TimelinePost> into) {
    for (final p in slice.posts) {
      final key = '${p.chatId}:${p.message.id}';
      if (_seen.add(key)) into.add(p);
    }
    _cursors = {..._cursors, ...slice.cursors};
    _exhausted = {..._exhausted, ...slice.exhausted};
    into.sort((a, b) => b.message.date.compareTo(a.message.date));
    // 本页空且已经有频道被标记到底 → 没有更多；所有频道都到底 → 没有更多
    _hasMore =
        !(slice.posts.isEmpty && slice.exhausted.isNotEmpty) &&
        _exhausted.length < _totalChannels();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    _seen.clear();
    _cursors = {};
    _exhausted = {};
    _hasMore = false;
    try {
      final slice = await widget.account.fetchTimelineSlice();
      if (!mounted) return;
      final list = <TimelinePost>[];
      _applySlice(slice, list);
      final stored = widget.account.loadTimelineReadPositions();
      if (stored.isEmpty && list.isNotEmpty) {
        final baseline = <int, int>{};
        for (final post in list) {
          final current = baseline[post.chatId] ?? 0;
          if (post.message.id > current)
            baseline[post.chatId] = post.message.id;
        }
        widget.account.saveTimelineReadPositions(baseline);
        stored.addAll(baseline);
      }
      setState(() {
        _posts = list;
        _read = stored;
        _newCount = _countUnread(list, stored);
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
      final slice = await widget.account.fetchTimelineSlice(cursors: _cursors);
      if (!mounted) return;
      final list = List<TimelinePost>.of(_posts);
      _applySlice(slice, list);
      setState(() {
        _posts = list;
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
    final canPop = Navigator.of(context).canPop();
    return Column(
      children: [
        Container(
          height: 64,
          padding: EdgeInsets.fromLTRB(canPop ? 8 : 24, 0, 16, 0),
          child: Row(
            children: [
              if (canPop)
                IconButton(
                  tooltip: '返回',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.arrow_back_rounded),
                ),
              const Text(
                '频道订阅',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
              ),
              const Spacer(),
              if (_newCount > 0)
                TextButton.icon(
                  key: const ValueKey('timeline-mark-read'),
                  onPressed: _markAllRead,
                  icon: const Icon(Icons.done_all_rounded, size: 17),
                  label: Text('全部已读 · $_newCount'),
                ),
              IconButton(
                tooltip: '刷新频道订阅',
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
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.rss_feed_rounded,
                size: 44,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 12),
              Text(
                '读取频道帖子失败',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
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
    if (_posts.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.dynamic_feed_outlined,
                size: 44,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 12),
              Text(
                '暂无频道帖子',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '加入频道后，这里会聚合它们最近的帖子；也可以切到「聊天」页给频道标星。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }
    final divider = timelineReadDividerIndex(_posts, _read);
    final rows = <Widget>[];
    for (var i = 0; i < _posts.length; i++) {
      if (divider == i) rows.add(_buildReadDivider(scheme));
      final post = _posts[i];
      rows.add(
        _TimelineCard(
          key: ValueKey('${post.chatId}-${post.message.id}'),
          post: post,
          state: widget.state,
          account: widget.account,
          isNew: timelinePostIsUnread(post, _read),
          onOpenChat: widget.onOpenChat == null
              ? null
              : (id) {
                  _markChannelRead(id);
                  widget.onOpenChat!(id);
                },
        ),
      );
    }
    rows.add(_buildFooter(scheme));
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 880),
        child: ListView.builder(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 20),
          itemCount: rows.length,
          itemBuilder: (context, i) => rows[i],
        ),
      ),
    );
  }

  Widget _buildReadDivider(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Expanded(child: Divider(color: scheme.outlineVariant)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Text(
              '上次看到这里',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(child: Divider(color: scheme.outlineVariant)),
        ],
      ),
    );
  }

  Widget _buildFooter(ColorScheme scheme) {
    if (_hasMore) {
      return Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 8),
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
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 14),
      child: Center(
        child: Text(
          '已加载全部帖子',
          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
      ),
    );
  }
}

class _TimelineCard extends StatefulWidget {
  const _TimelineCard({
    super.key,
    required this.post,
    required this.state,
    required this.account,
    this.isNew = false,
    this.onOpenChat,
  });

  final TimelinePost post;
  final AppState state;
  final TdAccount account;
  final bool isNew;
  final ValueChanged<int>? onOpenChat;

  @override
  State<_TimelineCard> createState() => _TimelineCardState();
}

class _TimelineCardState extends State<_TimelineCard> {
  bool _translating = false;
  String? _translation;
  List<TextLink> _translationLinks = const [];
  String? _error;

  @override
  void initState() {
    super.initState();
    final m = widget.post.message;
    if (widget.state.autoTranslate &&
        !m.isOutgoing &&
        m.translatableText.trim().isNotEmpty &&
        widget.state.shouldAutoTranslateText(m.translatableText)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _translate(auto: true);
      });
    }
  }

  Future<void> _translate({bool auto = false}) async {
    final m = widget.post.message;
    if (_translating || m.translatableText.trim().isEmpty) return;
    setState(() {
      _translating = true;
      _error = null;
      _translationLinks = const [];
    });
    try {
      final sourceLinks = m.isPhoto
          ? m.captionLinks
          : (m.isDocument
                ? (m.caption.isEmpty ? m.textLinks : m.captionLinks)
                : m.textLinks);
      final out = await widget.state.translateRich(
        m.translatableText,
        links: sourceLinks,
      );
      if (!mounted) return;
      if (auto && m.translatableText.trim() == out.text.trim()) {
        setState(() => _translating = false);
        return;
      }
      setState(() {
        _translation = out.text;
        _translationLinks = out.links;
        _translating = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _translating = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final post = widget.post;
    final m = post.message;
    final chat = widget.account.chats[post.chatId];
    if (chat != null &&
        chat.photoFileId > 0 &&
        chat.photoPath.isEmpty &&
        !chat.photoRequested) {
      unawaited(widget.account.downloadAvatar(chat));
    }
    final photoOk =
        m.isPhoto && m.photoPath.isNotEmpty && File(m.photoPath).existsSync();
    final body = m.isPhoto
        ? (m.caption.isEmpty ? '[图片]' : m.caption)
        : (m.isDocument
              ? (m.caption.isEmpty ? '[文件] ${m.docName}' : m.caption)
              : m.text);
    final bodyLinks = m.isPhoto
        ? m.captionLinks
        : (m.isDocument
              ? (m.caption.isEmpty ? m.textLinks : m.captionLinks)
              : m.textLinks);
    final onOpen = widget.onOpenChat == null
        ? null
        : () => widget.onOpenChat!(post.chatId);

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: widget.isNew
              ? scheme.primary.withValues(alpha: 0.55)
              : scheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: onOpen,
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  CircleAvatarName(
                    name: post.chatTitle,
                    size: 34,
                    imagePath: chat?.photoPath ?? '',
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          post.chatTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          formatChatListTime(m.date),
                          style: TextStyle(
                            fontSize: 11.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (onOpen != null)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  if (widget.isNew) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.primary,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        '新',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: scheme.onPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.secondaryContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '频道',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSecondaryContainer,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (photoOk) ...[
            const SizedBox(height: 10),
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () => openPhotoPreview(context, m.photoPath),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 260),
                    child: Image.file(
                      File(m.photoPath),
                      width: double.infinity,
                      fit: BoxFit.cover,
                      errorBuilder: (context, error, stack) =>
                          const SizedBox.shrink(),
                    ),
                  ),
                ),
              ),
            ),
          ],
          if (body.trim().isNotEmpty) ...[
            const SizedBox(height: 10),
            LinkifiedText(
              body,
              links: bodyLinks,
              style: TextStyle(
                fontSize: 14.5,
                height: 1.5,
                color: scheme.onSurface,
              ),
              chatId: post.chatId,
            ),
          ],
          if (_translation != null) ...[
            const SizedBox(height: 8),
            Container(
              height: 1,
              color: scheme.outlineVariant.withValues(alpha: 0.5),
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(
                    Icons.translate_rounded,
                    size: 14,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: LinkifiedText(
                    _translation!,
                    links: _translationLinks,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.5,
                      color: scheme.onSurface.withValues(alpha: 0.86),
                    ),
                    chatId: post.chatId,
                  ),
                ),
              ],
            ),
          ],
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '翻译失败：$_error',
                style: TextStyle(fontSize: 12, color: scheme.error),
              ),
            ),
          if (m.translatableText.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                if (_translating)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(strokeWidth: 1.6),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '翻译中…',
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  )
                else
                  InkWell(
                    onTap: _translate,
                    borderRadius: BorderRadius.circular(6),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 3,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.translate_rounded,
                            size: 14,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            _translation == null
                                ? '翻译为${TranslatorLabels.labelOf(widget.state.targetLang)}'
                                : '重新翻译',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: scheme.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
