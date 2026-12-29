import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/td_account.dart';

/// 最近通话：读取 TDLib `searchCallMessages` 的通话记录，支持全部与未接筛选。
class RecentCallsPage extends StatefulWidget {
  const RecentCallsPage({
    super.key,
    required this.account,
    required this.onOpenChat,
  });

  final TdAccount account;
  final ValueChanged<int> onOpenChat;

  @override
  State<RecentCallsPage> createState() => _RecentCallsPageState();
}

class _RecentCallsPageState extends State<RecentCallsPage> {
  final List<TgMessage> _items = [];
  final Set<String> _seen = {};
  String _nextOffset = '';
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  bool _onlyMissed = false;
  String? _error;
  int _total = 0;

  @override
  void initState() {
    super.initState();
    _load();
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
      final slice = await widget.account.searchCallMessages(
        limit: 40,
        onlyMissed: _onlyMissed,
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

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      final slice = await widget.account.searchCallMessages(
        offset: _nextOffset,
        limit: 40,
        onlyMissed: _onlyMissed,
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

  void _setMissed(bool value) {
    if (_onlyMissed == value) return;
    setState(() => _onlyMissed = value);
    _load();
  }

  String _chatTitle(TgMessage m) {
    final chat = widget.account.chats[m.chatId];
    final title = chat?.title.trim() ?? '';
    if (title.isNotEmpty) return title;
    final user = widget.account.users[m.chatId];
    final name = user?.name.trim() ?? '';
    return name.isNotEmpty ? name : '未知会话';
  }

  String _formatCallDate(int seconds) {
    final date = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
    final now = DateTime.now();
    final hm =
        '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
    if (date.year == now.year &&
        date.month == now.month &&
        date.day == now.day) {
      return '今天 $hm';
    }
    final y = DateTime(now.year, now.month, now.day);
    final d = DateTime(date.year, date.month, date.day);
    final diff = y.difference(d).inDays;
    if (diff == 1) return '昨天 $hm';
    if (date.year == now.year) {
      return '${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')} $hm';
    }
    return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('最近通话'),
        actions: [
          IconButton(
            tooltip: '刷新最近通话',
            onPressed: _loading || _loadingMore ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: _buildBody(context, scheme),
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
              Icon(
                Icons.phone_in_talk_outlined,
                size: 44,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 12),
              const Text(
                '读取最近通话失败',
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
    final count = _total > 0 ? _total : _items.length;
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
                        Icons.phone_in_talk_rounded,
                        color: scheme.onPrimary,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _onlyMissed ? '共 $count 条未接来电' : '共 $count 条通话记录',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: scheme.onPrimaryContainer,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '通过自研 MTProto 通话协议同步语音与视频通话记录',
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
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  FilterChip(
                    label: const Text('全部'),
                    selected: !_onlyMissed,
                    onSelected: (_) => _setMissed(false),
                  ),
                  const SizedBox(width: 8),
                  FilterChip(
                    label: const Text('未接来电'),
                    selected: _onlyMissed,
                    onSelected: (_) => _setMissed(true),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (_items.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 54, horizontal: 24),
                  child: Column(
                    children: [
                      Icon(
                        Icons.phone_disabled_rounded,
                        size: 46,
                        color: scheme.outline,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _onlyMissed ? '暂无未接来电' : '暂无通话记录',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '私聊里的语音与视频通话会汇总到这里。',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                )
              else
                for (final m in _items)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _CallRow(
                      key: ValueKey('call-${m.chatId}-${m.id}'),
                      message: m,
                      title: _chatTitle(m),
                      dateLabel: _formatCallDate(m.date),
                      onTap: () {
                        Navigator.of(context).pop();
                        widget.onOpenChat(m.chatId);
                      },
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

class _CallRow extends StatelessWidget {
  const _CallRow({
    super.key,
    required this.message,
    required this.title,
    required this.dateLabel,
    required this.onTap,
  });

  final TgMessage message;
  final String title;
  final String dateLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final missed = message.callMissed;
    final accent = missed ? scheme.error : scheme.primary;
    final icon = missed
        ? Icons.call_missed_rounded
        : (message.isOutgoing
              ? Icons.call_made_rounded
              : Icons.call_received_rounded);
    final duration = message.callDuration > 0
        ? formatDuration(message.callDuration)
        : '';
    final detail = [
      message.callStatusLabel,
      if (duration.isNotEmpty) duration,
      message.callIsVideo ? '视频' : '语音',
    ].join(' · ');
    return Material(
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.45)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  message.callIsVideo
                      ? Icons.videocam_rounded
                      : Icons.phone_rounded,
                  color: accent,
                  size: 22,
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
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Icon(icon, size: 14, color: accent),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            detail,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: missed
                                  ? scheme.error
                                  : scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                dateLabel,
                style: TextStyle(
                  fontSize: 11.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.chevron_right_rounded,
                color: scheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}