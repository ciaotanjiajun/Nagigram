import 'dart:async';

import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/td_account.dart';
import '../core/telegram_link_service.dart';
import 'widgets.dart';

/// 发现 · 内容搜索：跨会话搜索全部主会话消息，也支持直接搜索 #话题。
class ContentSearchPage extends StatefulWidget {
  const ContentSearchPage({super.key, required this.account, this.initialQuery = ''});

  final TdAccount account;
  final String initialQuery;

  @override
  State<ContentSearchPage> createState() => _ContentSearchPageState();
}

class _ContentSearchPageState extends State<ContentSearchPage> {
  late final TextEditingController _ctrl;
  String _query = '';
  bool _searched = false;
  bool _loading = false;
  bool _hasMore = false;
  String _nextOffset = '';
  String? _error;
  final List<TgMessage> _items = [];

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialQuery);
    if (widget.initialQuery.trim().isNotEmpty) {
      _submit(widget.initialQuery);
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _submit(String raw) async {
    final query = raw.trim();
    if (query.isEmpty) return;
    setState(() {
      _query = query;
      _searched = true;
      _items.clear();
      _nextOffset = '';
      _hasMore = false;
      _error = null;
      _loading = true;
    });
    await _loadMore(reset: true);
  }

  Future<void> _loadMore({bool reset = false}) async {
    if (!reset && (_loading || !_hasMore)) return;
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final slice = await widget.account.searchContentMessages(
        query: _query,
        offset: reset ? '' : _nextOffset,
      );
      if (!mounted) return;
      setState(() {
        if (reset) _items.clear();
        _items.addAll(slice.messages);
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

  void _openResult(TgMessage m) {
    Navigator.of(context).pop();
    unawaited(TelegramLinks.instance.open('tg://openmessage?chat_id=${m.chatId}&message_id=${m.id}'));
  }

  String _preview(TgMessage m) {
    final body = m.translatableText.trim();
    if (body.isNotEmpty) return body;
    if (m.isPhoto) return '图片';
    if (m.isVideo) return m.videoName.trim().isNotEmpty ? m.videoName.trim() : '视频';
    if (m.isDocument) return m.docName.trim().isNotEmpty ? m.docName.trim() : '文件';
    if (m.isVoice) return '语音消息';
    if (m.isSticker) return '贴纸';
    return '消息';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('内容搜索')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
                child: TextField(
                  controller: _ctrl,
                  autofocus: widget.initialQuery.isEmpty,
                  textInputAction: TextInputAction.search,
                  onSubmitted: _submit,
                  decoration: InputDecoration(
                    hintText: '搜索消息内容或 #标签',
                    prefixIcon: const Icon(Icons.search_rounded, size: 21),
                    suffixIcon: IconButton(
                      tooltip: '搜索',
                      onPressed: () => _submit(_ctrl.text),
                      icon: const Icon(Icons.arrow_forward_rounded, size: 20),
                    ),
                  ),
                ),
              ),
              const Divider(height: 1),
              Expanded(child: _buildBody(scheme)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody(ColorScheme scheme) {
    if (!_searched) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.manage_search_rounded, size: 52, color: scheme.outline),
              const SizedBox(height: 12),
              const Text('输入关键词或 #标签，搜索全部会话', textAlign: TextAlign.center, style: TextStyle(fontSize: 15)),
            ],
          ),
        ),
      );
    }
    if (_loading && _items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline_rounded, size: 42, color: scheme.error),
              const SizedBox(height: 12),
              Text('搜索失败：$_error', textAlign: TextAlign.center, style: const TextStyle(fontSize: 14)),
              const SizedBox(height: 12),
              FilledButton(onPressed: () => _submit(_query), child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.search_off_rounded, size: 48, color: scheme.outline),
              const SizedBox(height: 12),
              Text('没有找到与「$_query」相关的消息', textAlign: TextAlign.center, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: _items.length + (_hasMore || _loading ? 1 : 0),
      separatorBuilder: (_, __) => const Divider(height: 1, indent: 72),
      itemBuilder: (context, index) {
        if (index >= _items.length) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Center(
              child: _loading
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : TextButton(onPressed: _loadMore, child: const Text('加载更多')),
            ),
          );
        }
        final m = _items[index];
        final chat = widget.account.chats[m.chatId];
        final title = chat?.title ?? '会话 ${m.chatId}';
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          leading: CircleAvatarName(name: title, size: 42, imagePath: chat?.photoPath ?? ''),
          title: Row(
            children: [
              Expanded(
                child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              ),
              const SizedBox(width: 8),
              Text(formatChatListTime(m.date), style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
            ],
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(
              _preview(m),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 14, height: 1.35, color: scheme.onSurfaceVariant),
            ),
          ),
          onTap: () => _openResult(m),
        );
      },
    );
  }
}