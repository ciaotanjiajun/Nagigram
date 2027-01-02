import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/local_file_picker.dart';
import '../core/story_models.dart';
import '../core/td_account.dart';
import 'chat_view.dart' show openVideoWithSystem;
import 'touch_feedback.dart';

/// 会话列表顶部的动态栏。
class StoriesStrip extends StatelessWidget {
  const StoriesStrip({super.key, required this.account});

  final TdAccount account;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: account,
      builder: (context, _) {
        final peers = account.storyPeers;
        final scheme = Theme.of(context).colorScheme;
        return SizedBox(
          height: 112,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            children: [
              _AddStoryButton(
                account: account,
                selfPeer: () {
                  for (final peer in peers) {
                    if (peer.isSelf) return peer;
                  }
                  return null;
                }(),
              ),
              for (final peer in peers)
                if (!peer.isSelf && peer.hasStories)
                  _PeerStoryButton(
                    account: account,
                    peer: peer,
                    onTap: () => _openViewer(context, peer),
                  ),
              if (peers.every((p) => p.isSelf))
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 22),
                  child: Text(
                    account.storiesLoading ? '正在加载动态…' : '还没有好友发布动态',
                    style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  void _openViewer(BuildContext context, TgStoryPeer peer) {
    final list = account.storyPeers.where((p) => p.hasStories).toList();
    final idx = list.indexWhere((p) => p.chatId == peer.chatId);
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => StoryViewerPage(account: account, peers: list, initialPeer: idx < 0 ? 0 : idx),
    ));
  }
}

class _AddStoryButton extends StatelessWidget {
  const _AddStoryButton({required this.account, required this.selfPeer});

  final TdAccount account;
  final TgStoryPeer? selfPeer;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final self = selfPeer;
    final hasStory = self != null && self.hasStories;
    return Padding(
      padding: const EdgeInsets.only(right: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: TouchFeedback.onTap(() async {
          if (hasStory) {
            await Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => StoryViewerPage(account: account, peers: [self], initialPeer: 0),
            ));
          } else {
            await Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => StoryPublishPage(account: account),
            ));
          }
        }),
        child: SizedBox(
          width: 72,
          child: Column(
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  Container(
                    padding: const EdgeInsets.all(2.5),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: hasStory
                          ? SweepGradient(colors: [scheme.primary, scheme.tertiary, scheme.primary])
                          : null,
                    ),
                    child: _StoryAvatar(
                      account: account,
                      photoPath: account.mePhotoPath,
                      photoFileId: self?.photoFileId ?? 0,
                      title: account.meName.isEmpty ? '我' : account.meName,
                      size: 64,
                    ),
                  ),
                  if (!hasStory)
                    Positioned(
                      right: -1,
                      bottom: -1,
                      child: Container(
                        decoration: BoxDecoration(
                          color: scheme.primary,
                          shape: BoxShape.circle,
                          border: Border.all(color: scheme.surface, width: 2),
                        ),
                        padding: const EdgeInsets.all(3),
                        child: Icon(Icons.add_rounded, size: 15, color: scheme.onPrimary),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '我的动态',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PeerStoryButton extends StatefulWidget {
  const _PeerStoryButton({required this.account, required this.peer, required this.onTap});

  final TdAccount account;
  final TgStoryPeer peer;
  final VoidCallback onTap;

  @override
  State<_PeerStoryButton> createState() => _PeerStoryButtonState();
}

class _PeerStoryButtonState extends State<_PeerStoryButton> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.account.ensureStoryAvatar(widget.peer);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final unread = widget.peer.hasUnread;
    final ringColor = unread ? scheme.primary : scheme.outlineVariant;
    return Padding(
      padding: const EdgeInsets.only(right: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: TouchFeedback.onTap(widget.onTap),
        child: SizedBox(
          width: 72,
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.all(2.5),
                decoration: BoxDecoration(shape: BoxShape.circle, color: ringColor),
                child: _StoryAvatar(
                  account: widget.account,
                  photoPath: widget.peer.photoPath,
                  photoFileId: widget.peer.photoFileId,
                  title: widget.peer.title,
                  size: 64,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                widget.peer.title.isEmpty ? '动态' : widget.peer.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: unread ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StoryAvatar extends StatelessWidget {
  const _StoryAvatar({
    required this.account,
    required this.photoPath,
    required this.photoFileId,
    required this.title,
    required this.size,
  });

  final TdAccount account;
  final String photoPath;
  final int photoFileId;
  final String title;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final image = photoPath.isNotEmpty && File(photoPath).existsSync()
        ? FileImage(File(photoPath))
        : null;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: scheme.primaryContainer,
        image: image == null
            ? null
            : DecorationImage(image: ResizeImage(image, width: 180, height: 180), fit: BoxFit.cover),
      ),
      alignment: Alignment.center,
      child: image == null
          ? Text(
              title.trim().isEmpty ? '?' : title.trim().characters.first.toUpperCase(),
              style: TextStyle(
                fontSize: size * 0.38,
                fontWeight: FontWeight.w700,
                color: scheme.onPrimaryContainer,
              ),
            )
          : null,
    );
  }
}

/// 动态查看页：全屏播放照片或视频，支持表情回应 · 回复 · 置顶 · 删除 · 查看访客。
class StoryViewerPage extends StatefulWidget {
  const StoryViewerPage({
    super.key,
    required this.account,
    required this.peers,
    this.initialPeer = 0,
  });

  final TdAccount account;
  final List<TgStoryPeer> peers;
  final int initialPeer;

  @override
  State<StoryViewerPage> createState() => _StoryViewerPageState();
}

class _StoryViewerPageState extends State<StoryViewerPage> {
  late PageController _pageController;
  late List<TgStoryPeer> _peers;
  int _peerIndex = 0;
  int _storyIndex = 0;
  Timer? _autoTimer;
  bool _holding = false;

  TgStoryPeer get _peer => _peers[_peerIndex];
  List<TgStory> get _stories => _peer.stories;
  TgStory? get _story => _stories.isEmpty ? null : _stories[_storyIndex.clamp(0, _stories.length - 1)];

  @override
  void initState() {
    super.initState();
    _peers = widget.peers.map((p) => p).toList();
    _peerIndex = widget.initialPeer.clamp(0, _peers.isEmpty ? 0 : _peers.length - 1);
    _pageController = PageController(initialPage: _peerIndex);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onStoryShown());
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  void _onStoryShown() {
    final peer = _peer;
    final story = _story;
    if (story == null) {
      _scheduleAuto();
      return;
    }
    widget.account.ensureStoryMedia(story);
    if (!peer.isSelf) {
      widget.account.markStoriesRead(peer.chatId, peer.newestId);
    }
    if (_storyIndex + 1 < _stories.length) {
      widget.account.ensureStoryMedia(_stories[_storyIndex + 1]);
    }
    _scheduleAuto();
  }

  void _scheduleAuto() {
    _autoTimer?.cancel();
    _autoTimer = null;
    final story = _story;
    if (story == null || _holding) return;
    if (story.isVideo) return;
    _autoTimer = Timer(const Duration(seconds: 5), _next);
  }

  void _next() {
    if (!mounted) return;
    if (_storyIndex + 1 < _stories.length) {
      setState(() => _storyIndex++);
      _onStoryShown();
      return;
    }
    _nextPeer();
  }

  void _prev() {
    if (_storyIndex > 0) {
      setState(() => _storyIndex--);
      _onStoryShown();
      return;
    }
    _prevPeer();
  }

  void _nextPeer() {
    if (_peerIndex + 1 >= _peers.length) {
      Navigator.of(context).maybePop();
      return;
    }
    setState(() {
      _peerIndex++;
      _storyIndex = 0;
    });
    if (_pageController.hasClients) {
      _pageController.jumpToPage(_peerIndex);
    }
    _onStoryShown();
  }

  void _prevPeer() {
    if (_peerIndex <= 0) return;
    setState(() {
      _peerIndex--;
      _storyIndex = 0;
    });
    if (_pageController.hasClients) {
      _pageController.jumpToPage(_peerIndex);
    }
    _onStoryShown();
  }

  String _timeLabel(int ts) {
    if (ts <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
    final diff = DateTime.now().difference(d);
    if (diff.inMinutes < 1) return '刚刚';
    if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
    if (diff.inDays < 1) return '${diff.inHours} 小时前';
    return '${d.month}月${d.day}日';
  }

  Future<void> _playVideo(TgStory story) async {
    _autoTimer?.cancel();
    var path = story.localPath;
    if (path.isEmpty) {
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const Center(child: CircularProgressIndicator()),
      );
      path = await widget.account.downloadStoryVideo(story);
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
    }
    if (!mounted) return;
    if (path.isNotEmpty) {
      openVideoWithSystem(path);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(story.mediaError.isEmpty ? '视频加载失败' : story.mediaError)),
      );
    }
  }

  Future<void> _react(String emoji) async {
    final peer = _peer;
    final story = _story;
    if (story == null) return;
    final target = story.sentReaction == emoji ? '' : emoji;
    final ok = await widget.account.reactStory(peer.chatId, story.id, target);
    if (!mounted) return;
    setState(() {});
    if (!ok && (widget.account.lastError ?? '').isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(widget.account.lastError ?? '')));
    }
  }

  Future<void> _reply() async {
    final story = _story;
    if (story == null) return;
    final ctrl = TextEditingController();
    final text = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.viewInsetsOf(ctx).bottom + 16),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: ctrl,
                autofocus: true,
                decoration: const InputDecoration(hintText: '回复这条动态…'),
              ),
            ),
            IconButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
              icon: const Icon(Icons.send_rounded),
            ),
          ],
        ),
      ),
    );
    if (text == null || text.isEmpty || !mounted) return;
    final ok = await widget.account.replyStory(_peer.chatId, story.id, text);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(ok ? '回复已发送' : ((widget.account.lastError ?? '').isEmpty ? '回复失败' : (widget.account.lastError ?? '')))),
    );
  }

  Future<void> _showMenu() async {
    final peer = _peer;
    final story = _story;
    if (story == null) return;
    final isOwn = peer.isSelf || story.out;
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isOwn && widget.account.demo == false) ...[
              ListTile(
                leading: const Icon(Icons.bar_chart_rounded),
                title: const Text('查看访客'),
                onTap: () => Navigator.pop(ctx, 'views'),
              ),
              ListTile(
                leading: Icon(story.pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined),
                title: Text(story.pinned ? '取消置顶' : '置顶到个人资料'),
                onTap: () => Navigator.pop(ctx, 'pin'),
              ),
            ],
            if (!isOwn) ...[
              ListTile(
                leading: const Icon(Icons.visibility_off_outlined),
                title: Text('隐藏 ${peer.title} 的动态'),
                onTap: () => Navigator.pop(ctx, 'hide'),
              ),
            ],
            if (isOwn && widget.account.demo == false)
              ListTile(
                leading: Icon(Icons.delete_outline_rounded, color: Theme.of(ctx).colorScheme.error),
                title: Text('删除动态', style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
                onTap: () => Navigator.pop(ctx, 'delete'),
              ),
          ],
        ),
      ),
    );
    if (action == null || !mounted) return;
    if (action == 'views') {
      Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => StoryViewsPage(account: widget.account, chatId: peer.chatId, storyId: story.id),
      ));
    } else if (action == 'pin') {
      final ok = await widget.account.toggleStoryPinned(peer.chatId, story.id, !story.pinned);
      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ok ? (story.pinned ? '已置顶' : '已取消置顶') : '操作失败')),
      );
    } else if (action == 'hide') {
      await widget.account.hideStoryPeer(peer.chatId);
      if (!mounted) return;
      Navigator.of(context).maybePop();
    } else if (action == 'delete') {
      final ok = await widget.account.deleteStory(peer.chatId, story.id);
      if (!mounted) return;
      if (ok) {
        if (_stories.isEmpty) {
          Navigator.of(context).maybePop();
        } else {
          setState(() => _storyIndex = _storyIndex.clamp(0, _stories.length - 1));
          _onStoryShown();
        }
      } else {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('删除失败')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: _peers.isEmpty
            ? const Center(child: Text('暂无动态', style: TextStyle(color: Colors.white70)))
            : PageView.builder(
                controller: _pageController,
                itemCount: _peers.length,
                onPageChanged: (i) {
                  if (i == _peerIndex) return;
                  setState(() {
                    _peerIndex = i;
                    _storyIndex = 0;
                  });
                  _onStoryShown();
                },
                itemBuilder: (context, peerIdx) => _buildPeerLayer(context, peerIdx == _peerIndex),
              ),
      ),
    );
  }

  Widget _buildPeerLayer(BuildContext context, bool active) {
    final peer = _peer;
    final stories = peer.stories;
    final story = stories.isEmpty ? null : stories[_storyIndex.clamp(0, stories.length - 1)];
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: (details) {
        if (!active) return;
        final width = MediaQuery.sizeOf(context).width;
        if (details.localPosition.dx < width * 0.32) {
          _prev();
        } else {
          _next();
        }
      },
      onLongPressStart: (_) {
        if (!active) return;
        _holding = true;
        _autoTimer?.cancel();
      },
      onLongPressEnd: (_) {
        if (!active) return;
        _holding = false;
        _scheduleAuto();
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          Container(color: Colors.black),
          if (story != null) _buildStoryMedia(story),
          // 顶部进度条与账号栏
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.black54, Colors.transparent],
                ),
              ),
              padding: const EdgeInsets.fromLTRB(10, 8, 6, 18),
              child: Column(
                children: [
                  Row(
                    children: [
                      for (var i = 0; i < stories.length; i++)
                        Expanded(
                          child: Container(
                            height: 3,
                            margin: const EdgeInsets.symmetric(horizontal: 2),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(2),
                              color: i < _storyIndex && active
                                  ? Colors.white
                                  : (i == _storyIndex && active ? Colors.white70 : Colors.white30),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      _StoryAvatar(
                        account: widget.account,
                        photoPath: peer.photoPath,
                        photoFileId: peer.photoFileId,
                        title: peer.title,
                        size: 34,
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Text(
                          peer.isSelf ? '我的动态' : (peer.title.isEmpty ? '动态' : peer.title),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontSize: 14.5, fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (story != null)
                        Text(
                          _timeLabel(story.date),
                          style: const TextStyle(color: Colors.white70, fontSize: 12),
                        ),
                      IconButton(
                        onPressed: active ? _showMenu : null,
                        icon: const Icon(Icons.more_horiz_rounded, color: Colors.white),
                      ),
                      IconButton(
                        onPressed: () => Navigator.of(context).maybePop(),
                        icon: const Icon(Icons.close_rounded, color: Colors.white),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (story != null && (story.caption.isNotEmpty || story.pinned))
            Positioned(
              left: 16,
              right: 16,
              bottom: 96,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (story.pinned)
                    Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.push_pin_rounded, size: 13, color: Colors.white),
                          SizedBox(width: 4),
                          Text('已置顶', style: TextStyle(color: Colors.white, fontSize: 12)),
                        ],
                      ),
                    ),
                  if (story.caption.isNotEmpty)
                    Text(
                      story.caption,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        height: 1.4,
                        shadows: [Shadow(blurRadius: 8, color: Colors.black54)],
                      ),
                    ),
                ],
              ),
            ),
          if (story != null)
            Positioned(
              left: 12,
              right: 12,
              bottom: 16,
              child: active ? _buildActions(story) : const SizedBox.shrink(),
            ),
        ],
      ),
    );
  }

  Widget _buildStoryMedia(TgStory story) {
    if (story.isVideo) {
      final imagePath = story.thumbLocalPath;
      return Stack(
        fit: StackFit.expand,
        children: [
          if (imagePath.isNotEmpty && File(imagePath).existsSync())
            Image.file(File(imagePath), fit: BoxFit.contain, gaplessPlayback: true)
          else if (story.mediaLoading)
            const Center(child: CircularProgressIndicator(color: Colors.white70))
          else
            Center(
              child: Text(
                story.mediaError.isEmpty ? '视频动态' : story.mediaError,
                style: const TextStyle(color: Colors.white70),
              ),
            ),
          Center(
            child: Material(
              color: Colors.black45,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: TouchFeedback.onTap(() => _playVideo(story)),
                child: const Padding(
                  padding: EdgeInsets.all(16),
                  child: Icon(Icons.play_arrow_rounded, size: 44, color: Colors.white),
                ),
              ),
            ),
          ),
        ],
      );
    }
    final path = story.localPath;
    if (path.isNotEmpty && File(path).existsSync()) {
      return Image.file(File(path), fit: BoxFit.contain, gaplessPlayback: true);
    }
    if (story.mediaLoading) {
      return const Center(child: CircularProgressIndicator(color: Colors.white70));
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.broken_image_outlined, size: 46, color: Colors.white.withValues(alpha: 0.55)),
          const SizedBox(height: 10),
          Text(
            story.mediaError.isEmpty ? '正在准备动态…' : story.mediaError,
            style: const TextStyle(color: Colors.white70, fontSize: 13.5),
          ),
        ],
      ),
    );
  }

  Widget _buildActions(TgStory story) {
    final isOwn = _peer.isSelf || story.out;
    final canReply = !isOwn && !widget.account.demo;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            if (!isOwn && !widget.account.demo)
              for (final emoji in const ['❤️', '🔥', '😂', '👍'])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Material(
                    color: story.sentReaction == emoji ? Colors.white24 : Colors.black45,
                    shape: const StadiumBorder(),
                    child: InkWell(
                      customBorder: const StadiumBorder(),
                      onTap: TouchFeedback.onTap(() => _react(emoji)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        child: Text(
                          emoji,
                          style: TextStyle(fontSize: 18, color: story.sentReaction == emoji ? Colors.white : null),
                        ),
                      ),
                    ),
                  ),
                ),
            const Spacer(),
            if (isOwn && !widget.account.demo)
              Material(
                color: Colors.black45,
                shape: const StadiumBorder(),
                child: InkWell(
                  customBorder: const StadiumBorder(),
                  onTap: TouchFeedback.onTap(() {
                    Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => StoryViewsPage(
                        account: widget.account,
                        chatId: _peer.chatId,
                        storyId: story.id,
                      ),
                    ));
                  }),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.visibility_rounded, size: 17, color: Colors.white),
                        const SizedBox(width: 5),
                        Text('${story.viewsCount}', style: const TextStyle(color: Colors.white, fontSize: 13)),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
        if (canReply)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              children: [
                Expanded(
                  child: GestureDetector(
                    onTap: _reply,
                    child: Container(
                      height: 44,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      alignment: Alignment.centerLeft,
                      decoration: BoxDecoration(
                        color: Colors.black45,
                        borderRadius: BorderRadius.circular(22),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: const Text('回复动态…', style: TextStyle(color: Colors.white70, fontSize: 14)),
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// 发布动态：选择照片或视频 · 写说明文字 · 选择可见范围。
class StoryPublishPage extends StatefulWidget {
  const StoryPublishPage({super.key, required this.account});

  final TdAccount account;

  @override
  State<StoryPublishPage> createState() => _StoryPublishPageState();
}

class _StoryPublishPageState extends State<StoryPublishPage> {
  final TextEditingController _captionCtrl = TextEditingController();
  PickedLocalFile? _picked;
  String _kind = 'photo';
  String _privacy = 'public';
  bool _busy = false;

  @override
  void dispose() {
    _captionCtrl.dispose();
    super.dispose();
  }

  Future<void> _pick(String kind) async {
    if (_busy) return;
    final file = await pickLocalFile(kind: kind);
    if (file == null || !mounted) return;
    setState(() {
      _picked = file;
      _kind = kind;
    });
  }

  Future<void> _publish() async {
    final file = _picked;
    if (file == null || _busy) return;
    setState(() => _busy = true);
    final ok = await widget.account.sendStory(
      path: file.path,
      mediaType: _kind,
      caption: _captionCtrl.text,
      privacy: _privacy,
      duration: file.durationSeconds,
      width: file.width,
      height: file.height,
      mime: file.mime,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('动态已发布')));
      Navigator.of(context).pop(true);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text((widget.account.lastError ?? '').isEmpty ? '发布失败' : (widget.account.lastError ?? ''))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final picked = _picked;
    return Scaffold(
      appBar: AppBar(title: const Text('发布动态')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
            children: [
              Container(
                height: 260,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
                ),
                clipBehavior: Clip.antiAlias,
                child: picked == null
                    ? Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.add_photo_alternate_outlined, size: 48, color: scheme.onSurfaceVariant),
                          const SizedBox(height: 12),
                          Text('选择一张照片或一段视频', style: TextStyle(color: scheme.onSurfaceVariant)),
                          const SizedBox(height: 16),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              FilledButton.tonalIcon(
                                onPressed: TouchFeedback.onTap(() => _pick('photo')),
                                icon: const Icon(Icons.photo_rounded, size: 18),
                                label: const Text('选择照片'),
                              ),
                              const SizedBox(width: 10),
                              FilledButton.tonalIcon(
                                onPressed: TouchFeedback.onTap(() => _pick('video')),
                                icon: const Icon(Icons.videocam_rounded, size: 18),
                                label: const Text('选择视频'),
                              ),
                            ],
                          ),
                        ],
                      )
                    : Stack(
                        fit: StackFit.expand,
                        children: [
                          if (_kind == 'photo')
                            Image.file(File(picked.path), fit: BoxFit.cover)
                          else
                            Center(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(Icons.movie_rounded, size: 46, color: scheme.primary),
                                  const SizedBox(height: 10),
                                  Text(picked.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                                  const SizedBox(height: 4),
                                  Text('${picked.readableSize} · 视频', style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
                                ],
                              ),
                            ),
                          Positioned(
                            right: 8,
                            top: 8,
                            child: Row(
                              children: [
                                Material(
                                  color: Colors.black54,
                                  shape: const CircleBorder(),
                                  child: IconButton(
                                    tooltip: _kind == 'photo' ? '更换照片' : '更换视频',
                                    onPressed: _busy ? null : () => _pick(_kind),
                                    icon: const Icon(Icons.swap_horiz_rounded, color: Colors.white),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Material(
                                  color: Colors.black54,
                                  shape: const CircleBorder(),
                                  child: IconButton(
                                    tooltip: '移除',
                                    onPressed: _busy ? null : () => setState(() => _picked = null),
                                    icon: const Icon(Icons.close_rounded, color: Colors.white),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _captionCtrl,
                minLines: 1,
                maxLines: 4,
                maxLength: 700,
                decoration: const InputDecoration(
                  labelText: '说点什么…',
                  prefixIcon: Icon(Icons.edit_note_rounded),
                ),
              ),
              const SizedBox(height: 4),
              Text('谁可以看', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: scheme.onSurfaceVariant)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final item in const [
                    ('public', '所有人', Icons.public_rounded),
                    ('contacts', '我的联系人', Icons.people_alt_rounded),
                    ('close_friends', '密友', Icons.favorite_rounded),
                  ])
                    ChoiceChip(
                      avatar: Icon(item.$3, size: 17),
                      label: Text(item.$2),
                      selected: _privacy == item.$1,
                      onSelected: _busy ? null : (_) => setState(() => _privacy = item.$1),
                    ),
                ],
              ),
              const SizedBox(height: 20),
              SizedBox(
                height: 48,
                child: FilledButton.icon(
                  onPressed: (picked == null || _busy) ? null : TouchFeedback.onTap(_publish),
                  icon: _busy
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.send_rounded),
                  label: const Text('发布动态'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 动态访客页：显示浏览 · 转发 · 回应统计与访客列表。
class StoryViewsPage extends StatefulWidget {
  const StoryViewsPage({super.key, required this.account, required this.chatId, required this.storyId});

  final TdAccount account;
  final int chatId;
  final int storyId;

  @override
  State<StoryViewsPage> createState() => _StoryViewsPageState();
}

class _StoryViewsPageState extends State<StoryViewsPage> {
  bool _loading = true;
  String _error = '';
  TgStoryViewsPage _page = const TgStoryViewsPage();
  String _nextOffset = '';
  bool _loadingMore = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final res = await widget.account.fetchStoryViews(widget.chatId, widget.storyId);
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (res == null) {
        _error = (widget.account.lastError ?? '').isEmpty ? '读取访客失败' : (widget.account.lastError ?? '');
      } else {
        _page = res;
        _nextOffset = res.nextOffset;
      }
    });
  }

  Future<void> _loadMore() async {
    if (_loadingMore || _nextOffset.isEmpty) return;
    setState(() => _loadingMore = true);
    final res = await widget.account.fetchStoryViews(
      widget.chatId,
      widget.storyId,
      offset: _nextOffset,
    );
    if (!mounted) return;
    setState(() {
      _loadingMore = false;
      if (res != null) {
        _page = TgStoryViewsPage(
          count: res.count,
          viewsCount: res.viewsCount,
          forwardsCount: res.forwardsCount,
          reactionsCount: res.reactionsCount,
          views: [..._page.views, ...res.views],
          nextOffset: res.nextOffset,
        );
        _nextOffset = res.nextOffset;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('动态访客')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error.isNotEmpty
                  ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error, textAlign: TextAlign.center)))
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
                      children: [
                        Row(
                          children: [
                            _statCard(scheme, Icons.visibility_rounded, '浏览', _page.viewsCount),
                            const SizedBox(width: 10),
                            _statCard(scheme, Icons.forward_rounded, '转发', _page.forwardsCount),
                            const SizedBox(width: 10),
                            _statCard(scheme, Icons.emoji_emotions_rounded, '回应', _page.reactionsCount),
                          ],
                        ),
                        const SizedBox(height: 18),
                        if (_page.views.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 48),
                            child: Center(
                              child: Text('还没有人看过这条动态', style: TextStyle(color: scheme.onSurfaceVariant)),
                            ),
                          )
                        else ...[
                          Text('访客', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: scheme.onSurfaceVariant)),
                          const SizedBox(height: 8),
                          for (final viewer in _page.views)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: CircleAvatar(
                                backgroundColor: scheme.primaryContainer,
                                child: Text(
                                  viewer.name.trim().isEmpty ? '?' : viewer.name.trim().characters.first.toUpperCase(),
                                  style: TextStyle(color: scheme.onPrimaryContainer, fontWeight: FontWeight.w700),
                                ),
                              ),
                              title: Text(viewer.name.isEmpty ? '未知用户' : viewer.name),
                              subtitle: viewer.isMy ? const Text('我') : null,
                              trailing: viewer.reaction.isNotEmpty
                                  ? Text(viewer.reaction, style: const TextStyle(fontSize: 20))
                                  : null,
                            ),
                          if (_nextOffset.isNotEmpty)
                            Center(
                              child: TextButton(
                                onPressed: _loadingMore ? null : _loadMore,
                                child: _loadingMore
                                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                                    : const Text('加载更多'),
                              ),
                            ),
                        ],
                      ],
                    ),
        ),
      ),
    );
  }

  Widget _statCard(ColorScheme scheme, IconData icon, String label, int value) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 10),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          children: [
            Icon(icon, size: 20, color: scheme.primary),
            const SizedBox(height: 6),
            Text('$value', style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
            const SizedBox(height: 2),
            Text(label, style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }
}

/// 置顶与归档动态页：查看自己已置顶和已归档的动态。
class StoryArchivePage extends StatefulWidget {
  const StoryArchivePage({super.key, required this.account, required this.chatId});

  final TdAccount account;
  final int chatId;

  @override
  State<StoryArchivePage> createState() => _StoryArchivePageState();
}

class _StoryArchivePageState extends State<StoryArchivePage> {
  bool _loading = true;
  List<TgStory> _pinned = const [];
  List<TgStory> _archived = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final results = await Future.wait<List<TgStory>>([
      widget.account.fetchPinnedStories(widget.chatId),
      widget.account.fetchArchivedStories(widget.chatId),
    ]);
    if (!mounted) return;
    setState(() {
      _pinned = results[0];
      _archived = results[1];
      _loading = false;
    });
  }

  String _dateLabel(int ts) {
    if (ts <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  void _open(List<TgStory> list, int index) {
    final peer = TgStoryPeer(chatId: widget.chatId, title: '我的动态', isSelf: true, stories: list);
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => StoryViewerPage(account: widget.account, peers: [peer], initialPeer: 0),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('置顶与归档动态')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
              children: [
                if (_pinned.isNotEmpty) ...[
                  Text('已置顶', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: scheme.onSurfaceVariant)),
                  const SizedBox(height: 8),
                  _section(_pinned),
                  const SizedBox(height: 18),
                ],
                Text('已归档', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: scheme.onSurfaceVariant)),
                const SizedBox(height: 8),
                if (_archived.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 30),
                    child: Center(child: Text('没有归档动态', style: TextStyle(color: scheme.onSurfaceVariant))),
                  )
                else
                  _section(_archived),
              ],
            ),
    );
  }

  Widget _section(List<TgStory> list) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          for (var i = 0; i < list.length; i++) ...[
            if (i > 0) Divider(height: 1, indent: 56, color: scheme.outlineVariant.withValues(alpha: 0.35)),
            ListTile(
              leading: CircleAvatar(
                backgroundColor: scheme.primaryContainer,
                child: Icon(
                  list[i].isVideo ? Icons.videocam_rounded : Icons.photo_rounded,
                  size: 19,
                  color: scheme.onPrimaryContainer,
                ),
              ),
              title: Text(list[i].caption.isEmpty ? (list[i].isVideo ? '视频动态' : '照片动态') : list[i].caption, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(_dateLabel(list[i].date)),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => _open(list, i),
            ),
          ],
        ],
      ),
    );
  }
}
