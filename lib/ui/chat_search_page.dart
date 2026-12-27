import 'dart:async';

import 'package:flutter/material.dart';

import '../core/message_search.dart';
import '../core/models.dart';
import '../core/td_account.dart';

/// 会话内搜索：只查找当前会话的消息，点结果返回消息给聊天页定位。
class ChatSearchPage extends StatefulWidget {
  const ChatSearchPage({
    super.key,
    required this.account,
    required this.chatId,
    required this.chatTitle,
  });

  final TdAccount account;
  final int chatId;
  final String chatTitle;

  @override
  State<ChatSearchPage> createState() => _ChatSearchPageState();
}

class _ChatSearchPageState extends State<ChatSearchPage> {
  final TextEditingController _ctrl = TextEditingController();
  String _query = '';
  bool _searched = false;
  bool _loading = false;
  bool _hasMore = false;
  String _nextOffset = '';
  String? _error;
  final List<TgMessage> _items = [];
  int _requestSeq = 0;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _submit(String raw) async {
    final query = raw.trim();
    if (query.isEmpty) {
      setState(() {
        _query = '';
        _searched = false;
        _items.clear();
        _nextOffset = '';
        _hasMore = false;
        _error = null;
        _loading = false;
      });
      return;
    }
    FocusScope.of(context).unfocus();
    final seq = ++_requestSeq;
    setState(() {
      _query = query;
      _searched = true;
      _items.clear();
      _nextOffset = '';
      _hasMore = false;
      _error = null;
      _loading = true;
    });
    await _loadMore(reset: true, seq: seq);
  }

  Future<void> _loadMore({bool reset = false, int? seq}) async {
    if (!reset && (_loading || !_hasMore)) return;
    final request = seq ?? ++_requestSeq;
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final slice = await widget.account.searchChatContentMessages(
        chatId: widget.chatId,
        query: _query,
        offset: reset ? '' : _nextOffset,
      );
      if (!mounted || request != _requestSeq) return;
      setState(() {
        if (reset) _items.clear();
        _items.addAll(slice.messages);
        _nextOffset = slice.nextOffset;
        _hasMore = slice.hasMore;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || request != _requestSeq) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  void _openResult(TgMessage message) {
    Navigator.of(context).pop(message);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final title = widget.chatTitle.trim().isEmpty
        ? '搜索消息'
        : '搜索 ${widget.chatTitle.trim()}';
    return Scaffold(
      appBar: AppBar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
                child: TextField(
                  controller: _ctrl,
                  autofocus: true,
                  textInputAction: TextInputAction.search,
                  onSubmitted: _submit,
                  decoration: InputDecoration(
                    hintText: '搜索此会话的消息',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: ValueListenableBuilder<TextEditingValue>(
                      valueListenable: _ctrl,
                      builder: (context, value, _) => value.text.isEmpty
                          ? const SizedBox.shrink()
                          : IconButton(
                              tooltip: '清空',
                              onPressed: () {
                                _ctrl.clear();
                                _submit('');
                              },
                              icon: const Icon(Icons.close_rounded),
                            ),
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                      borderSide: BorderSide.none,
                    ),
                    filled: true,
                    fillColor: scheme.surfaceContainerHigh,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                  ),
                ),
              ),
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
        child: Text(
          '输入关键词，查找当前会话里的文字消息',
          style: TextStyle(fontSize: 13.5, color: scheme.onSurfaceVariant),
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
          child: Text(
            '搜索失败：$_error',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: scheme.error),
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      return Center(
        child: Text(
          '没有找到包含「$_query」的消息',
          style: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
      itemCount: _items.length + (_hasMore || _loading ? 1 : 0),
      separatorBuilder: (_, _) => const SizedBox(height: 4),
      itemBuilder: (context, index) {
        if (index >= _items.length) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Center(
              child: _loading
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : TextButton(onPressed: _loadMore, child: const Text('加载更多')),
            ),
          );
        }
        final message = _items[index];
        final sender = widget.account.senderNameOf(message);
        final snippet = messageSearchSnippet(message);
        final preview = snippet.isEmpty ? message.actionPreview : snippet;
        return Material(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => _openResult(message),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          sender.isEmpty ? '消息' : sender,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: scheme.primary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        formatChatSearchTime(message.date),
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    preview,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.4,
                      color: scheme.onSurface,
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

/// 搜索结果时间：本地时间，今天只显示时分，其余显示月日与时分。
String formatChatSearchTime(int unixSeconds, {DateTime? now}) {
  if (unixSeconds <= 0) return '';
  final date = DateTime.fromMillisecondsSinceEpoch(
    unixSeconds * 1000,
    isUtc: false,
  ).toLocal();
  final current = (now ?? DateTime.now()).toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  final hhmm = '${two(date.hour)}:${two(date.minute)}';
  if (date.year == current.year &&
      date.month == current.month &&
      date.day == current.day) {
    return hhmm;
  }
  if (date.year == current.year) {
    return '${two(date.month)}-${two(date.day)} $hhmm';
  }
  return '${date.year}-${two(date.month)}-${two(date.day)} $hhmm';
}
