import 'dart:async';

import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/td_account.dart';
import '../core/telegram_link_service.dart';
import 'widgets.dart';

/// 话题搜索页的全局入口：任意消息里的 #标签 点击后打开；
/// 通过全局 Navigator 推入结果页，结果点击再走 Telegram 深链定位到原消息。
class HashtagSearchLauncher {
  HashtagSearchLauncher._();

  static GlobalKey<NavigatorState>? navigatorKey;
  static TdAccount? account;

  static Future<bool> open(String tag, {int? chatId}) async {
    final clean = tag.trim().replaceFirst(RegExp(r'^#+'), '');
    final nav = navigatorKey?.currentState;
    final acc = account;
    if (clean.isEmpty || nav == null || acc == null) return false;
    unawaited(
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => HashtagSearchPage(
            account: acc,
            initialTag: clean,
            chatId: chatId,
            chatTitle: chatId == null
                ? ''
                : (acc.chats[chatId]?.title ?? '当前会话'),
          ),
        ),
      ),
    );
    return true;
  }
}

class HashtagSearchPage extends StatefulWidget {
  const HashtagSearchPage({
    super.key,
    required this.account,
    required this.initialTag,
    this.chatId,
    this.chatTitle = '',
  });

  final TdAccount account;
  final String initialTag;
  final int? chatId;
  final String chatTitle;

  @override
  State<HashtagSearchPage> createState() => _HashtagSearchPageState();
}

class _HashtagSearchPageState extends State<HashtagSearchPage> {
  late final TextEditingController _searchCtrl;
  late String _tag;
  late bool _hasChatTab;
  late int _tab;
  bool _loading = false;
  String? _error;
  bool _hasMore = false;
  String _nextOffset = '';
  int _total = 0;
  final List<TgMessage> _items = [];

  List<String> get _tabs =>
      _hasChatTab ? const ['此聊天', '我的聊天', '公开帖子'] : const ['我的聊天', '公开帖子'];

  int get _myIndex => _hasChatTab ? 1 : 0;

  int get _publicIndex => _hasChatTab ? 2 : 1;

  bool get _isChatTab => _hasChatTab && _tab == 0;

  bool get _isPublicTab => _tab == _publicIndex;

  @override
  void initState() {
    super.initState();
    _tag = widget.initialTag;
    _searchCtrl = TextEditingController(text: '#$_tag');
    _hasChatTab = widget.chatId != null && widget.chatId != 0;
    // 从聊天里点标签时默认停在「我的聊天」，避免只看到当前会话的少量结果。
    _tab = _myIndex;
    _reload();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  int? get _activeChatId => _isChatTab ? widget.chatId : null;

  Future<void> _reload() async {
    setState(() {
      _items.clear();
      _nextOffset = '';
      _hasMore = false;
      _total = 0;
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
      final slice = _isPublicTab
          ? await widget.account.searchPublicHashtagMessages(
              tag: _tag,
              offset: reset ? '' : _nextOffset,
            )
          : await widget.account.searchHashtagMessages(
              tag: _tag,
              chatId: _activeChatId,
              offset: reset ? '' : _nextOffset,
            );
      if (!mounted) return;
      setState(() {
        if (reset) _items.clear();
        _items.addAll(slice.messages);
        _nextOffset = slice.nextOffset;
        _hasMore = slice.hasMore;
        if (slice.total > 0) _total = slice.total;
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

  void _submitSearch(String raw) {
    final clean = raw.trim().replaceFirst(RegExp(r'^#+'), '');
    if (clean.isEmpty) return;
    _tag = clean;
    _searchCtrl.text = '#$clean';
    _searchCtrl.selection = TextSelection.collapsed(
      offset: _searchCtrl.text.length,
    );
    _reload();
  }

  void _switchTab(int index) {
    if (index == _tab) return;
    setState(() => _tab = index);
    _reload();
  }

  void _openResult(TgMessage m) {
    Navigator.of(context).pop();
    unawaited(
      TelegramLinks.instance.open(
        'tg://openmessage?chat_id=${m.chatId}&message_id=${m.id}',
      ),
    );
  }

  String _preview(TgMessage m) {
    final body = m.translatableText.trim();
    if (body.isNotEmpty) return body;
    if (m.isPhoto) return '图片';
    if (m.isVideo)
      return m.videoName.trim().isNotEmpty ? m.videoName.trim() : '视频';
    if (m.isDocument)
      return m.docName.trim().isNotEmpty ? m.docName.trim() : '文件';
    if (m.isVoice) return '语音消息';
    if (m.isSticker) return '贴纸';
    return '消息';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tabs = _tabs;
    return Scaffold(
      appBar: AppBar(title: Text('#$_tag')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
                child: TextField(
                  controller: _searchCtrl,
                  textInputAction: TextInputAction.search,
                  onSubmitted: _submitSearch,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search_rounded, size: 21),
                    suffixIcon: IconButton(
                      tooltip: '搜索',
                      onPressed: () => _submitSearch(_searchCtrl.text),
                      icon: const Icon(Icons.arrow_forward_rounded, size: 20),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: SlidingTabBar(
                  tabs: tabs,
                  index: _tab,
                  onChanged: _switchTab,
                ),
              ),
              if ((_hasChatTab && widget.chatTitle.isNotEmpty) || _total > 0)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _isChatTab
                              ? widget.chatTitle
                              : (_isPublicTab ? '公开频道帖子' : '全部会话'),
                          style: TextStyle(
                            fontSize: 14,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (_total > 0)
                        Text(
                          '共 $_total 条',
                          style: TextStyle(
                            fontSize: 13,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              const Divider(height: 1),
              Expanded(child: _buildBody(scheme)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody(ColorScheme scheme) {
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
              Text(
                '搜索失败：$_error',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 14),
              ),
              const SizedBox(height: 12),
              FilledButton(onPressed: _reload, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      final String emptyTitle;
      final String hint;
      if (_isPublicTab) {
        emptyTitle = '没有找到公开帖子里的 #$_tag';
        hint = '可以切到「我的聊天」看看自己的会话';
      } else if (_isChatTab) {
        emptyTitle = '没有找到此聊天的 #$_tag';
        hint = '可以切到「我的聊天」或「公开帖子」';
      } else {
        emptyTitle = '没有找到 #$_tag 的消息';
        hint = '可以切到「公开帖子」看看公开频道里的内容';
      }
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.tag_rounded, size: 48, color: scheme.outline),
              const SizedBox(height: 12),
              Text(
                emptyTitle,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                hint,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant),
              ),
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
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : TextButton(onPressed: _loadMore, child: const Text('加载更多')),
            ),
          );
        }
        final m = _items[index];
        final chat = widget.account.chats[m.chatId];
        final title = chat?.title ?? (_isPublicTab ? '公开频道' : '会话 ${m.chatId}');
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 4,
          ),
          leading: CircleAvatarName(
            name: title,
            size: 42,
            imagePath: chat?.photoPath ?? '',
          ),
          title: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                formatChatListTime(m.date),
                style: TextStyle(
                  fontSize: 12.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(
              _preview(m),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                height: 1.35,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          onTap: () => _openResult(m),
        );
      },
    );
  }
}
