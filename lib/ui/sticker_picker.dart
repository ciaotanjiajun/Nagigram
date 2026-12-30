import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/profile_models.dart';
import '../core/td_account.dart';
import 'touch_feedback.dart';

/// 弹出贴纸搜索选择器；选中一张贴纸后返回它，由聊天页负责发送。
Future<TgStickerResult?> showStickerPicker(
  BuildContext context,
  TdAccount account,
) {
  return showModalBottomSheet<TgStickerResult>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => FractionallySizedBox(
      heightFactor: 0.74,
      child: StickerPickerSheet(account: account),
    ),
  );
}

class StickerPickerSheet extends StatefulWidget {
  const StickerPickerSheet({super.key, required this.account});

  final TdAccount account;

  @override
  State<StickerPickerSheet> createState() => _StickerPickerSheetState();
}

class _StickerPickerSheetState extends State<StickerPickerSheet> {
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _debounce;
  List<TgStickerResult> _items = const <TgStickerResult>[];
  bool _loading = true;
  String? _error;
  int _searchSeq = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _search(''));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 380), () {
      _search(value);
    });
  }

  Future<void> _search(String query) async {
    final seq = ++_searchSeq;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final list = await widget.account.searchStickers(query);
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _items = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 8, 8),
            child: Row(
              children: [
                Text(
                  '贴纸',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: scheme.onSurface,
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: TextField(
              controller: _searchCtrl,
              autofocus: false,
              textInputAction: TextInputAction.search,
              onChanged: _onQueryChanged,
              onSubmitted: (v) {
                _debounce?.cancel();
                _search(v);
              },
              decoration: InputDecoration(
                hintText: '搜索贴纸：输入表情或关键词',
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                suffixIcon: _searchCtrl.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清空',
                        onPressed: () {
                          _searchCtrl.clear();
                          _debounce?.cancel();
                          _search('');
                        },
                        icon: const Icon(Icons.close_rounded, size: 18),
                      ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 11,
                ),
              ),
            ),
          ),
          Expanded(child: _buildBody(scheme)),
        ],
      ),
    );
  }

  Widget _buildBody(ColorScheme scheme) {
    if (_loading) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2.4),
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.cloud_off_rounded, size: 38, color: scheme.error),
              const SizedBox(height: 10),
              Text(
                '贴纸搜索失败：$_error',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 12),
              FilledButton.tonal(
                onPressed: () => _search(_searchCtrl.text),
                child: const Text('重试'),
              ),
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
              Icon(
                Icons.emoji_emotions_outlined,
                size: 40,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 10),
              Text(
                _searchCtrl.text.trim().isEmpty
                    ? '暂时没有推荐的贴纸'
                    : '没有找到与「${_searchCtrl.text.trim()}」相关的贴纸',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '试试输入表情，例如 😂 或 ❤️',
                style: TextStyle(
                  fontSize: 12,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                ),
              ),
            ],
          ),
        ),
      );
    }
    final width = MediaQuery.sizeOf(context).width;
    final columns = width >= 900 ? 8 : (width >= 600 ? 6 : 4);
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
      ),
      itemCount: _items.length,
      itemBuilder: (context, index) {
        final sticker = _items[index];
        return _StickerTile(
          key: ValueKey<int>(sticker.id),
          account: widget.account,
          sticker: sticker,
          onTap: () {
            TouchFeedback.selection();
            Navigator.of(context).pop(sticker);
          },
        );
      },
    );
  }
}

class _StickerTile extends StatefulWidget {
  const _StickerTile({
    super.key,
    required this.account,
    required this.sticker,
    required this.onTap,
  });

  final TdAccount account;
  final TgStickerResult sticker;
  final VoidCallback onTap;

  @override
  State<_StickerTile> createState() => _StickerTileState();
}

class _StickerTileState extends State<_StickerTile> {
  late Future<String?> _thumbFuture;

  @override
  void initState() {
    super.initState();
    _thumbFuture = widget.account.downloadStickerThumb(widget.sticker);
  }

  @override
  void didUpdateWidget(covariant _StickerTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sticker.thumbFileId != widget.sticker.thumbFileId) {
      _thumbFuture = widget.account.downloadStickerThumb(widget.sticker);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: widget.onTap,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            children: [
              Expanded(
                child: FutureBuilder<String?>(
                  future: _thumbFuture,
                  builder: (context, snap) {
                    if (snap.connectionState != ConnectionState.done) {
                      return const Center(
                        child: SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      );
                    }
                    final path = snap.data;
                    if (snap.hasError || path == null || path.isEmpty) {
                      return Icon(
                        Icons.broken_image_outlined,
                        size: 26,
                        color: scheme.onSurfaceVariant,
                      );
                    }
                    return Image.file(
                      File(path),
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => Icon(
                        Icons.image_not_supported_outlined,
                        size: 26,
                        color: scheme.onSurfaceVariant,
                      ),
                    );
                  },
                ),
              ),
              if (widget.sticker.emoji.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(
                    widget.sticker.emoji,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class GifPickResult {
  const GifPickResult({required this.queryId, required this.gif});

  final int queryId;
  final TgGifResult gif;
}

/// 弹出 @gif 内联机器人 GIF 选择器；选中后返回 query_id 与结果，由聊天页负责发送。
Future<GifPickResult?> showGifPicker(
  BuildContext context,
  TdAccount account, {
  required int chatId,
}) {
  return showModalBottomSheet<GifPickResult>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => FractionallySizedBox(
      heightFactor: 0.78,
      child: GifPickerSheet(account: account, chatId: chatId),
    ),
  );
}

class GifPickerSheet extends StatefulWidget {
  const GifPickerSheet({
    super.key,
    required this.account,
    required this.chatId,
  });

  final TdAccount account;
  final int chatId;

  @override
  State<GifPickerSheet> createState() => _GifPickerSheetState();
}

class _GifPickerSheetState extends State<GifPickerSheet> {
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _debounce;
  List<TgGifResult> _items = const <TgGifResult>[];
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  int _queryId = 0;
  String _nextOffset = '';
  int _searchSeq = 0;
  String _sentQuery = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _search(''));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 420), () {
      _search(value);
    });
  }

  Future<void> _search(String query, {bool more = false}) async {
    if (more && (_loadingMore || _nextOffset.isEmpty || _queryId == 0)) return;
    final seq = ++_searchSeq;
    final clean = query.trim();
    if (mounted) {
      setState(() {
        if (more) {
          _loadingMore = true;
        } else {
          _loading = true;
          _error = null;
          _items = const <TgGifResult>[];
          _nextOffset = '';
        }
      });
    }
    final page = await widget.account.searchGifs(
      widget.chatId,
      clean,
      offset: more ? _nextOffset : '',
    );
    if (!mounted || seq != _searchSeq) return;
    if (page == null) {
      setState(() {
        _loading = false;
        _loadingMore = false;
        _error = widget.account.lastError ?? 'GIF 搜索失败';
      });
      return;
    }
    setState(() {
      if (!more && page.queryId != 0) _queryId = page.queryId;
      _sentQuery = clean;
      _items = more ? [..._items, ...page.results] : page.results;
      _nextOffset = page.nextOffset;
      _loading = false;
      _loadingMore = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 8, 8),
            child: Row(
              children: [
                Text(
                  'GIF',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '@gif',
                  style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                ),
                const Spacer(),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: TextField(
              controller: _searchCtrl,
              autofocus: false,
              textInputAction: TextInputAction.search,
              onChanged: _onQueryChanged,
              onSubmitted: (v) {
                _debounce?.cancel();
                _search(v);
              },
              decoration: InputDecoration(
                hintText: '搜索 GIF：输入关键词',
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                suffixIcon: _searchCtrl.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清空',
                        onPressed: () {
                          _searchCtrl.clear();
                          _debounce?.cancel();
                          _search('');
                        },
                        icon: const Icon(Icons.close_rounded, size: 18),
                      ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 11,
                ),
              ),
            ),
          ),
          Expanded(child: _buildBody(scheme)),
        ],
      ),
    );
  }

  Widget _buildBody(ColorScheme scheme) {
    if (_loading) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2.4),
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.gif_box_outlined, size: 40, color: scheme.error),
              const SizedBox(height: 10),
              Text(
                'GIF 搜索失败：$_error',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 12),
              FilledButton.tonal(
                onPressed: () => _search(_searchCtrl.text),
                child: const Text('重试'),
              ),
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
              Icon(Icons.gif_box_outlined, size: 44, color: scheme.onSurfaceVariant),
              const SizedBox(height: 10),
              Text(
                _sentQuery.isEmpty ? '暂时没有推荐的 GIF' : '没有找到与「$_sentQuery」相关的 GIF',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13.5, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }
    final width = MediaQuery.sizeOf(context).width;
    final columns = width >= 900 ? 4 : (width >= 600 ? 3 : 2);
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          sliver: SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 1.25,
            ),
            delegate: SliverChildBuilderDelegate(
              (context, index) {
                final gif = _items[index];
                return _GifTile(
                  key: ValueKey<String>(gif.id),
                  account: widget.account,
                  gif: gif,
                  onTap: () {
                    TouchFeedback.selection();
                    Navigator.of(context).pop(
                      GifPickResult(queryId: _queryId, gif: gif),
                    );
                  },
                );
              },
              childCount: _items.length,
            ),
          ),
        ),
        if (_nextOffset.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 18),
              child: Center(
                child: TextButton.icon(
                  onPressed: _loadingMore
                      ? null
                      : () => _search(_sentQuery, more: true),
                  icon: _loadingMore
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.expand_more_rounded),
                  label: Text(_loadingMore ? '加载中' : '加载更多'),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _GifTile extends StatefulWidget {
  const _GifTile({
    super.key,
    required this.account,
    required this.gif,
    required this.onTap,
  });

  final TdAccount account;
  final TgGifResult gif;
  final VoidCallback onTap;

  @override
  State<_GifTile> createState() => _GifTileState();
}

class _GifTileState extends State<_GifTile> {
  late Future<String?> _thumbFuture;

  @override
  void initState() {
    super.initState();
    _thumbFuture = widget.account.downloadGifThumb(widget.gif);
  }

  @override
  void didUpdateWidget(covariant _GifTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.gif.thumbFileId != widget.gif.thumbFileId) {
      _thumbFuture = widget.account.downloadGifThumb(widget.gif);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: widget.onTap,
        child: Stack(
          fit: StackFit.expand,
          children: [
            FutureBuilder<String?>(
              future: _thumbFuture,
              builder: (context, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return const Center(
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  );
                }
                final path = snap.data;
                if (snap.hasError || path == null || path.isEmpty) {
                  return _fallback(scheme);
                }
                return Image.file(
                  File(path),
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => _fallback(scheme),
                );
              },
            ),
            Positioned(
              left: 6,
              bottom: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: const Text(
                  'GIF',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _fallback(ColorScheme scheme) {
    final label = widget.gif.title.isNotEmpty ? widget.gif.title : 'GIF';
    return Container(
      alignment: Alignment.center,
      padding: const EdgeInsets.all(8),
      color: scheme.surfaceContainerHighest,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.gif_box_outlined, size: 30, color: scheme.primary),
          const SizedBox(height: 6),
          Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
