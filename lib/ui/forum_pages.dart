import 'dart:async';

import 'package:flutter/material.dart';

import '../core/forum_models.dart';
import '../core/models.dart';
import '../core/td_account.dart';
import 'touch_feedback.dart';

/// 论坛话题群组的话题列表页：置顶 · 搜索 · 未读 · 新建话题 · 置顶与关闭管理。
class ForumTopicsPage extends StatefulWidget {
  const ForumTopicsPage({
    super.key,
    required this.account,
    required this.chatId,
    required this.title,
    this.onBack,
  });

  final TdAccount account;
  final int chatId;
  final String title;
  final VoidCallback? onBack;

  @override
  State<ForumTopicsPage> createState() => _ForumTopicsPageState();
}

class _ForumTopicsPageState extends State<ForumTopicsPage> {
  final TextEditingController _searchCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  final List<TgForumTopic> _topics = [];
  bool _loading = true;
  bool _loadingMore = false;
  bool _searching = false;
  String _error = '';
  String _query = '';
  int _count = 0;
  bool _canLoadMore = true;

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
    _load(reset: true);
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    if (_scrollCtrl.position.pixels > _scrollCtrl.position.maxScrollExtent - 280) {
      _loadMore();
    }
  }

  Future<void> _load({bool reset = false}) async {
    if (reset) {
      setState(() {
        _loading = true;
        _error = '';
        _canLoadMore = true;
      });
    }
    try {
      final page = await widget.account.fetchForumTopics(
        chatId: widget.chatId,
        query: _query,
        limit: 40,
      );
      if (!mounted) return;
      setState(() {
        if (reset) _topics.clear();
        _topics.addAll(page.topics);
        _count = page.count;
        _canLoadMore = page.topics.length >= 40;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = (widget.account.lastError ?? '').isEmpty ? '加载话题失败' : (widget.account.lastError ?? '');
        _loading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_canLoadMore || _topics.isEmpty) return;
    setState(() => _loadingMore = true);
    final last = _topics.last;
    try {
      final page = await widget.account.fetchForumTopics(
        chatId: widget.chatId,
        query: _query,
        offsetDate: last.date,
        offsetId: last.topMessageId,
        offsetTopic: last.id,
        limit: 40,
      );
      if (!mounted) return;
      setState(() {
        final existing = _topics.map((t) => t.id).toSet();
        final fresh = page.topics.where((t) => !existing.contains(t.id)).toList();
        _topics.addAll(fresh);
        _count = page.count;
        _canLoadMore = page.topics.length >= 40 && fresh.isNotEmpty;
        _loadingMore = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  Future<void> _createTopic() async {
    final ctrl = TextEditingController();
    String? error;
    final title = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('新建话题'),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            maxLength: 128,
            decoration: InputDecoration(labelText: '话题名称', errorText: error),
            onChanged: (_) {
              if (error != null) setDialogState(() => error = null);
            },
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(
              onPressed: () {
                if (ctrl.text.trim().isEmpty) {
                  setDialogState(() => error = '请输入话题名称');
                  return;
                }
                Navigator.pop(ctx, ctrl.text.trim());
              },
              child: const Text('创建'),
            ),
          ],
        ),
      ),
    );
    if (title == null || !mounted) return;
    final ok = await widget.account.createForumTopic(widget.chatId, title);
    if (!mounted) return;
    if (ok) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('话题已创建')));
      _load(reset: true);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text((widget.account.lastError ?? '').isEmpty ? '创建话题失败' : (widget.account.lastError ?? ''))),
      );
    }
  }

  Future<void> _showTopicMenu(TgForumTopic topic) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(topic.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            ),
            ListTile(
              leading: Icon(topic.pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined),
              title: Text(topic.pinned ? '取消置顶' : '置顶话题'),
              onTap: () => Navigator.pop(ctx, 'pin'),
            ),
            ListTile(
              leading: Icon(topic.closed ? Icons.lock_open_rounded : Icons.lock_outline_rounded),
              title: Text(topic.closed ? '重新开启话题' : '关闭话题'),
              onTap: () => Navigator.pop(ctx, 'close'),
            ),
          ],
        ),
      ),
    );
    if (action == null || !mounted) return;
    bool ok;
    if (action == 'pin') {
      ok = await widget.account.toggleForumTopicPinned(widget.chatId, topic.id, !topic.pinned);
      if (ok) topic.pinned = !topic.pinned;
    } else {
      ok = await widget.account.setForumTopicClosed(widget.chatId, topic.id, !topic.closed);
      if (ok) topic.closed = !topic.closed;
    }
    if (!mounted) return;
    setState(() {});
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text((widget.account.lastError ?? '').isEmpty ? '操作失败' : (widget.account.lastError ?? ''))),
      );
    }
  }

  Future<void> _openTopic(TgForumTopic topic) async {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ForumTopicChatPage(
        account: widget.account,
        chatId: widget.chatId,
        topic: topic,
      ),
    ));
    if (!mounted) return;
    _load(reset: true);
  }

  String _timeLabel(int ts) {
    if (ts <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
    final now = DateTime.now();
    final diff = now.difference(d);
    if (diff.inMinutes < 1) return '刚刚';
    if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
    if (diff.inDays < 1) return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
    return '${d.month}/${d.day}';
  }

  List<TgForumTopic> get _pinnedTopics => _topics.where((t) => t.pinned).toList();
  List<TgForumTopic> get _normalTopics => _topics.where((t) => !t.pinned).toList();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        leading: widget.onBack == null
            ? null
            : IconButton(
                tooltip: '返回会话列表',
                onPressed: widget.onBack,
                icon: const Icon(Icons.arrow_back_rounded),
              ),
        title: _searching
            ? TextField(
                controller: _searchCtrl,
                autofocus: true,
                decoration: const InputDecoration(hintText: '搜索话题', border: InputBorder.none),
                onSubmitted: (v) {
                  _query = v.trim();
                  _load(reset: true);
                },
              )
            : Text('${widget.title} · 话题', maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: _searching ? '关闭搜索' : '搜索话题',
            onPressed: () {
              setState(() {
                _searching = !_searching;
                if (!_searching) {
                  _searchCtrl.clear();
                  if (_query.isNotEmpty) {
                    _query = '';
                    _load(reset: true);
                  }
                }
              });
            },
            icon: Icon(_searching ? Icons.close_rounded : Icons.search_rounded),
          ),
          IconButton(
            tooltip: '新建话题',
            onPressed: TouchFeedback.onTap(_createTopic),
            icon: const Icon(Icons.add_comment_rounded),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error.isNotEmpty && _topics.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_error, textAlign: TextAlign.center),
                          const SizedBox(height: 12),
                          FilledButton(onPressed: () => _load(reset: true), child: const Text('重试')),
                        ],
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: () => _load(reset: true),
                      child: ListView(
                        controller: _scrollCtrl,
                        padding: const EdgeInsets.fromLTRB(0, 4, 0, 28),
                        children: [
                          if (_pinnedTopics.isNotEmpty) ...[
                            _sectionLabel(scheme, '已置顶'),
                            for (final t in _pinnedTopics) _topicTile(t, scheme),
                          ],
                          if (_normalTopics.isNotEmpty) ...[
                            _sectionLabel(scheme, '话题 · $_count'),
                            for (final t in _normalTopics) _topicTile(t, scheme),
                          ],
                          if (_topics.isEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 54, horizontal: 24),
                              child: Column(
                                children: [
                                  Icon(Icons.forum_outlined, size: 44, color: scheme.onSurfaceVariant),
                                  const SizedBox(height: 12),
                                  Text(
                                    _query.isEmpty ? '还没有话题，点右上角新建一个' : '没有找到匹配的话题',
                                    style: TextStyle(color: scheme.onSurfaceVariant),
                                  ),
                                ],
                              ),
                            ),
                          if (_loadingMore)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 18),
                              child: Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))),
                            ),
                        ],
                      ),
                    ),
        ),
      ),
    );
  }

  Widget _sectionLabel(ColorScheme scheme, String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Text(
        text,
        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: scheme.onSurfaceVariant),
      ),
    );
  }

  Widget _topicTile(TgForumTopic topic, ColorScheme scheme) {
    final last = topic.lastMessage;
    final preview = last == null
        ? (topic.isGeneral ? '群组通用话题' : '暂无消息')
        : (last.text.isNotEmpty ? last.text : (last.caption.isNotEmpty ? last.caption : '媒体消息'));
    final unread = topic.unreadCount;
    final iconBg = topic.isGeneral
        ? scheme.primaryContainer
        : scheme.surfaceContainerHighest;
    final iconFg = topic.isGeneral ? scheme.onPrimaryContainer : scheme.onSurfaceVariant;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: TouchFeedback.onTap(() => _openTopic(topic)),
        onLongPress: () {
          unawaited(TouchFeedback.heavy());
          _showTopicMenu(topic);
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 9, 10, 9),
          child: Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(color: iconBg, shape: BoxShape.circle),
                child: Icon(
                  topic.isGeneral ? Icons.forum_rounded : Icons.tag_rounded,
                  size: 23,
                  color: iconFg,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (topic.closed)
                          Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: Icon(Icons.lock_rounded, size: 14, color: scheme.onSurfaceVariant),
                          ),
                        Flexible(
                          child: Text(
                            topic.title.isEmpty ? '话题' : topic.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      preview,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13.5, color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    last != null ? _timeLabel(last.date) : _timeLabel(topic.date),
                    style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 5),
                  if (unread > 0)
                    Container(
                      constraints: const BoxConstraints(minWidth: 22),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: scheme.primary,
                        borderRadius: BorderRadius.circular(11),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        unread > 99 ? '99+' : '$unread',
                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: scheme.onPrimary),
                      ),
                    )
                  else
                    const SizedBox(height: 20),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 话题内消息页：加载该话题的线程消息 · 向上翻页历史 · 发送纯文本消息。
class ForumTopicChatPage extends StatefulWidget {
  const ForumTopicChatPage({
    super.key,
    required this.account,
    required this.chatId,
    required this.topic,
  });

  final TdAccount account;
  final int chatId;
  final TgForumTopic topic;

  @override
  State<ForumTopicChatPage> createState() => _ForumTopicChatPageState();
}

class _ForumTopicChatPageState extends State<ForumTopicChatPage> {
  final TextEditingController _inputCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  final List<TgMessage> _messages = [];
  bool _loading = true;
  bool _loadingMore = false;
  bool _sending = false;
  bool _hasMore = true;
  String _error = '';

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
    _loadInitial();
  }

  @override
  void dispose() {
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    if (_scrollCtrl.position.pixels <= 120) _loadMore();
  }

  Future<void> _loadInitial() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final list = await widget.account.fetchForumTopicMessages(
        chatId: widget.chatId,
        topicId: widget.topic.id,
        limit: 50,
      );
      if (!mounted) return;
      setState(() {
        _messages
          ..clear()
          ..addAll(list);
        _hasMore = list.length >= 50;
        _loading = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scrollCtrl.hasClients) {
          _scrollCtrl.jumpTo(_scrollCtrl.position.maxScrollExtent);
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = (widget.account.lastError ?? '').isEmpty ? '加载话题消息失败' : (widget.account.lastError ?? '');
        _loading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMore || _messages.isEmpty) return;
    setState(() => _loadingMore = true);
    final oldestId = _messages.first.id;
    try {
      final list = await widget.account.fetchForumTopicMessages(
        chatId: widget.chatId,
        topicId: widget.topic.id,
        fromMessageId: oldestId,
        limit: 50,
      );
      if (!mounted) return;
      final known = _messages.map((m) => m.id).toSet();
      final older = list.where((m) => !known.contains(m.id)).toList();
      setState(() {
        _messages.insertAll(0, older);
        _hasMore = older.isNotEmpty && list.length >= 50;
        _loadingMore = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  Future<void> _send() async {
    final text = _inputCtrl.text.trim();
    if (text.isEmpty || _sending || widget.topic.closed) return;
    setState(() => _sending = true);
    final msg = await widget.account.sendForumTopicText(widget.chatId, widget.topic.id, text);
    if (!mounted) return;
    setState(() {
      _sending = false;
      if (msg != null) {
        _messages.add(msg);
        _inputCtrl.clear();
      }
    });
    if (msg == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text((widget.account.lastError ?? '').isEmpty ? '发送失败' : (widget.account.lastError ?? ''))),
      );
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      }
    });
  }

  String _timeLabel(int ts) {
    if (ts <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
    return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final topic = widget.topic;
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Icon(topic.isGeneral ? Icons.forum_rounded : Icons.tag_rounded, size: 20),
            const SizedBox(width: 6),
            Expanded(
              child: Text(topic.title.isEmpty ? '话题' : topic.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            if (topic.closed)
              Padding(
                padding: const EdgeInsets.only(left: 6),
                child: Icon(Icons.lock_rounded, size: 17, color: scheme.onSurfaceVariant),
              ),
          ],
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Column(
            children: [
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error.isNotEmpty
                        ? Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(_error, textAlign: TextAlign.center),
                                const SizedBox(height: 12),
                                FilledButton(onPressed: _loadInitial, child: const Text('重试')),
                              ],
                            ),
                          )
                        : _messages.isEmpty
                            ? Center(
                                child: Text('这个话题还没有消息', style: TextStyle(color: scheme.onSurfaceVariant)),
                              )
                            : ListView.builder(
                                controller: _scrollCtrl,
                                padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
                                itemCount: _messages.length + (_loadingMore ? 1 : 0),
                                itemBuilder: (context, index) {
                                  if (_loadingMore && index == 0) {
                                    return const Padding(
                                      padding: EdgeInsets.symmetric(vertical: 12),
                                      child: Center(
                                        child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                                      ),
                                    );
                                  }
                                  final m = _messages[index - (_loadingMore ? 1 : 0)];
                                  return _buildBubble(m, scheme);
                                },
                              ),
              ),
              if (topic.closed)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  color: scheme.surfaceContainerHigh,
                  child: Row(
                    children: [
                      Icon(Icons.lock_rounded, size: 17, color: scheme.onSurfaceVariant),
                      const SizedBox(width: 8),
                      Text('话题已关闭，无法发送新消息', style: TextStyle(fontSize: 13.5, color: scheme.onSurfaceVariant)),
                    ],
                  ),
                )
              else
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 6, 8, 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _inputCtrl,
                            minLines: 1,
                            maxLines: 5,
                            textInputAction: TextInputAction.send,
                            onSubmitted: (_) => _send(),
                            decoration: const InputDecoration(
                              hintText: '在话题中发送消息…',
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        IconButton.filled(
                          tooltip: '发送',
                          onPressed: _sending ? null : TouchFeedback.onTap(_send),
                          icon: _sending
                              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.send_rounded),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBubble(TgMessage m, ColorScheme scheme) {
    final mine = m.isOutgoing;
    final sender = mine ? '我' : widget.account.senderNameOf(m);
    final content = m.text.isNotEmpty ? m.text : (m.caption.isNotEmpty ? m.caption : '[媒体消息]');
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.78),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
          decoration: BoxDecoration(
            color: mine ? scheme.primaryContainer : scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(16),
              topRight: const Radius.circular(16),
              bottomLeft: Radius.circular(mine ? 16 : 4),
              bottomRight: Radius.circular(mine ? 4 : 16),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!mine || sender.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Text(
                    sender.isEmpty ? '成员' : sender,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: scheme.primary,
                    ),
                  ),
                ),
              Text(
                content,
                style: TextStyle(
                  fontSize: 14.5,
                  height: 1.35,
                  color: mine ? scheme.onPrimaryContainer : scheme.onSurface,
                ),
              ),
              const SizedBox(height: 2),
              Align(
                alignment: Alignment.centerRight,
                child: Text(
                  _timeLabel(m.date),
                  style: TextStyle(
                    fontSize: 10.5,
                    color: (mine ? scheme.onPrimaryContainer : scheme.onSurfaceVariant).withValues(alpha: 0.7),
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
