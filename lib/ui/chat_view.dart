import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_state.dart';
import '../core/chat_history_logic.dart';
import '../core/link_text.dart';
import '../core/local_file_picker.dart';
import '../core/media_player.dart';
import '../core/media_send.dart';
import '../core/message_album.dart';
import '../core/message_playback.dart';
import '../core/models.dart';
import '../core/td_account.dart';
import '../core/translator.dart';
import '../core/update_checker.dart';
import '../core/voice_recorder.dart';
import 'chat_info_page.dart';
import 'chat_search_page.dart';
import 'forward_picker.dart';
import 'language_picker.dart';
import 'link_preview_card.dart';
import 'linkified_text.dart';
import 'media_player_page.dart';
import 'message_menu.dart';
import 'photo_preview_page.dart';
import 'poll_view.dart';
import 'sticker_picker.dart';
import 'touch_feedback.dart';
import 'translator_labels.dart';
import 'voice_record_sheet.dart';
import 'web_translate_page.dart';
import 'widgets.dart';

export 'message_menu.dart';

/// 距离底部不超过该像素时视为仍在底部：新消息自动跟随，否则保留当前阅读位置。
const double chatJumpToLatestThreshold = 120;

/// PC 宽屏与手机横屏下聊天内容列的最大宽度；超出后头部 · 消息 · 输入区一起居中。
const double chatContentMaxWidth = 780;

/// 机器人回调返回的「正在更新…」等临时进度文案不弹底部提示，筛选结果会直接刷新。
bool shouldShowCallbackAnswerToast(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return false;
  if (trimmed == '正在更新') return false;
  if (trimmed.startsWith('正在') &&
      (trimmed.endsWith('…') || trimmed.endsWith('...'))) {
    return false;
  }
  return true;
}

/// 倒序消息列表以距底部距离作为滚动偏移，0 即最新消息位置。
bool chatIsNearBottom(
  double offsetFromBottom, {
  double threshold = chatJumpToLatestThreshold,
}) => offsetFromBottom <= threshold;

/// 倒序消息列表的显示下标：最新一条在下标 0，位于列表底部。
int chatReverseItemIndex(int itemCount, int index) => itemCount - 1 - index;

/// 倒序列表底部插入新消息后，当前内容会整体上移新增的高度；
/// 阅读历史时把滚动偏移同步增加同样的高度，保持屏幕上的旧消息不动。
double chatReversePreservedOffset({
  required double oldOffset,
  required double extentDelta,
  required double newMaxScrollExtent,
}) {
  final cap = newMaxScrollExtent > 0 ? newMaxScrollExtent : 0.0;
  final adjusted = oldOffset + (extentDelta > 0 ? extentDelta : 0.0);
  return adjusted.clamp(0.0, cap);
}

/// 新消息到达时是否自动滚到底部：本来就在底部就跟随；自己发出的消息也回到底部；
/// 阅读历史时收到别人的新消息不打断阅读，改为显示「回到底部」按钮。
bool chatShouldAutoScrollOnGrowth({
  required bool wasNearBottom,
  required bool lastIsOutgoing,
}) => wasNearBottom || lastIsOutgoing;

/// 消息操作菜单尺寸与落点已移至 message_menu.dart，这里保留导出以兼容测试与调用方。

/// 多选消息时按会话顺序拼出要复制的文本，每条之间空一行。
String selectedMessagesCopyText(
  List<TgMessage> messages,
  Set<int> selectedIds,
) {
  final parts = <String>[];
  for (final message in messages) {
    if (!selectedIds.contains(message.id)) continue;
    final text = message.translatableText.trim().isNotEmpty
        ? message.translatableText.trim()
        : message.caption.trim();
    if (text.isNotEmpty) parts.add(text);
  }
  return parts.join('\n\n');
}

/// 用系统默认程序打开本地文件：Windows 走 cmd start，Linux 走 xdg-open，
/// Android 通过 MethodChannel 以 FileProvider URI 调 ACTION_VIEW。
void openWithSystem(String path) {
  if (Platform.isWindows) {
    Process.run('cmd', [
      '/c',
      'start',
      '',
      path,
    ]).catchError((_) => ProcessResult(0, 1, '', ''));
  } else if (Platform.isLinux) {
    Process.run('xdg-open', [
      path,
    ]).catchError((_) => ProcessResult(0, 1, '', ''));
  } else if (Platform.isAndroid) {
    const MethodChannel('nagigram/platform')
        .invokeMethod('openFile', {'path': path})
        .catchError((_) => null);
  }
}

/// 打开视频：Android 优先走应用内全屏播放器，支持本地路径与本地 HTTP 流地址；
/// 其余平台交给系统默认播放器。
void openVideoWithSystem(String target) {
  if (Platform.isAndroid) {
    final isUrl = target.startsWith('http://') || target.startsWith('https://');
    const MethodChannel('nagigram/platform')
        .invokeMethod<bool>(
          'playVideo',
          isUrl ? {'url': target} : {'path': target},
        )
        .then((ok) {
          if (ok != true) openWithSystem(target);
        })
        .catchError((_) {
          openWithSystem(target);
        });
    return;
  }
  openWithSystem(target);
}

class ChatView extends StatefulWidget {
  const ChatView({
    super.key,
    required this.state,
    required this.account,
    required this.chatId,
    this.focusMessageId,
    this.onBack,
    this.onLeftChat,
    this.onOpenChat,
  });

  final AppState state;
  final TdAccount account;
  final int chatId;

  /// 从 t.me 链接进入时定位并高亮到指定消息。
  final int? focusMessageId;

  /// 窄屏（Android 手机）下从会话页返回会话列表；桌面两栏模式为空。
  final VoidCallback? onBack;

  /// 在会话资料页退出群组或频道后清空当前选中会话。
  final VoidCallback? onLeftChat;

  /// 在会话内点击联系人名片等入口时切换到另一个会话。
  final ValueChanged<int>? onOpenChat;

  @override
  State<ChatView> createState() => _ChatViewState();
}

enum _DeleteScope { local, everyone }

class _ChatViewState extends State<ChatView> with WidgetsBindingObserver {
  final TextEditingController _inputCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  final FocusNode _inputFocus = FocusNode();
  final GlobalKey _focusKey = GlobalKey();
  final Set<int> _autoTried = {};
  final Set<int> _revealedTranslationOriginal = {};
  int _lastCount = -1;
  bool _focusScrolled = false;
  int? _focusMessageId;
  bool _sending = false;
  bool _joiningChat = false;
  int _focusSeekToken = 0;
  bool _sendingMedia = false;
  bool _messageMenuOpen = false;
  final Set<int> _selectedIds = <int>{};
  final Set<String> _inlineButtonBusy = <String>{};
  bool get _selectionMode => _selectedIds.isNotEmpty;
  Offset? _longPressGlobal;
  bool _showJumpToLatest = false;
  bool _hasNewBelow = false;
  bool _loadingOlder = false;
  bool _openingChat = true;
  bool _hasMoreHistory = true;
  bool _olderLoadFailed = false;
  bool _suppressOlderGrowth = false;
  TgMessage? _replyTarget;
  TgMessage? _editTarget;
  Timer? _liveSyncTimer;
  bool _liveSyncing = false;

  /// 记住每个会话离开前的滚动位置，站内链接跳转后返回能回到原来的消息页面。
  static final Map<int, double> _scrollMemory = <int, double>{};
  double? _pendingRestoreOffset;
  late final bool _reverseList;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _reverseList = widget.focusMessageId == null || widget.focusMessageId! <= 0;
    _scrollCtrl.addListener(_onScroll);
    final restoredDraft = widget.account.draftForChat(widget.chatId);
    if (restoredDraft.isNotEmpty) {
      _inputCtrl.text = restoredDraft;
      _inputCtrl.selection = TextSelection.collapsed(
        offset: restoredDraft.length,
      );
    }
    _inputCtrl.addListener(_onInputChanged);
    _startLiveSync();
    final focus = widget.focusMessageId;
    _focusMessageId = focus;
    if (focus == null || focus <= 0) {
      _pendingRestoreOffset = _scrollMemory[widget.chatId];
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final opening = focus != null && focus > 0
          ? widget.account.openChatAtMessage(widget.chatId, focus)
          : widget.account.openChat(widget.chatId);
      unawaited(
        opening.whenComplete(() {
          if (!mounted) return;
          // 首屏拉取完成前 messages 可能为空，不能把“列表还空着”误判成
          // 历史已到头；完成后再恢复可翻页状态并检查是否需要补满视口。
          setState(() {
            _openingChat = false;
            _hasMoreHistory = true;
            _olderLoadFailed = false;
          });
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _syncJumpToLatest();
            _ensureViewportFilled();
          });
        }),
      );
    });
  }

  /// 会话页在前台打开时每 2 秒轻量同步一次最新消息，作为推送丢失时的兜底：
  /// 实时推送到达会立即显示，推送延迟或漏掉时也能在很短时间内自动补齐，无需退出重进。
  void _startLiveSync() {
    _liveSyncTimer?.cancel();
    _liveSyncTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!mounted || _openingChat || _liveSyncing) return;
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
      _liveSyncing = true;
      unawaited(
        widget.account
            .syncChatLatest(widget.chatId)
            .whenComplete(() => _liveSyncing = false),
      );
    });
  }

  @override
  void dispose() {
    _liveSyncTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    if (_reverseList && _scrollCtrl.hasClients) {
      _scrollMemory[widget.chatId] = _scrollCtrl.offset;
    }
    _scrollCtrl.removeListener(_onScroll);
    _inputCtrl.removeListener(_onInputChanged);
    if (_editTarget == null) {
      widget.account.setDraft(widget.chatId, _inputCtrl.text);
    }
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  bool _isNearBottom() {
    if (!_scrollCtrl.hasClients) return true;
    final position = _scrollCtrl.position;
    if (_reverseList) return chatIsNearBottom(position.pixels);
    return position.maxScrollExtent - position.pixels <=
        chatJumpToLatestThreshold;
  }

  void _onScroll() {
    _syncJumpToLatest();
    _maybeLoadOlder();
  }

  void _maybeLoadOlder() {
    if (_openingChat ||
        _loadingOlder ||
        !_hasMoreHistory ||
        !_scrollCtrl.hasClients) {
      return;
    }
    _olderLoadFailed = false;
    final position = _scrollCtrl.position;
    final nearOldest = chatHistoryNeedsLoadOlder(
      pixels: position.pixels,
      maxScrollExtent: position.maxScrollExtent,
      reverse: _reverseList,
      hasFocusMessage: _focusMessageId != null,
    );
    if (!nearOldest) return;
    unawaited(_loadOlder());
  }

  /// 布局完成后补载历史：只在已加载内容不足一屏、滚动范围为 0 时继续取页，
  /// 避免短列表没有滚动事件而永远停在“只有最新消息”的状态；用户滚到最上端
  /// 的翻页只由滚动事件触发，避免每页完成后自动连锁拉完整个长历史。
  void _ensureViewportFilled() {
    if (_openingChat ||
        !mounted ||
        _loadingOlder ||
        !_hasMoreHistory ||
        _olderLoadFailed) {
      return;
    }
    if (!_scrollCtrl.hasClients) return;
    final position = _scrollCtrl.position;
    if (!chatHistoryViewportUnderfilled(position.maxScrollExtent)) return;
    unawaited(_loadOlder());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    // 从系统播放器或视频页返回后，重新校准回到底部按钮并按需补齐历史，
    // 不重新请求最新一页，也不清空已经加载的更早消息。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _olderLoadFailed = false;
      _syncJumpToLatest();
      _ensureViewportFilled();
      _maybeLoadOlder();
    });
  }

  Future<void> _loadOlder() async {
    if (_openingChat || _loadingOlder || !_hasMoreHistory) return;
    _loadingOlder = true;
    _suppressOlderGrowth = true;
    final before = widget.account.messagesOf(widget.chatId).length;
    try {
      final hasMore = await widget.account.loadOlderMessages(
        widget.chatId,
        limit: 50,
      );
      if (!mounted) return;
      _loadingOlder = false;
      final grew = widget.account.messagesOf(widget.chatId).length > before;
      // 另一处正在翻页时可能返回“可能还有”但这次没有新增，先停自动补页，
      // 等用户再次滚动或回到前台再重试，避免帧回调反复空转。
      _olderLoadFailed = hasMore && !grew;
      _hasMoreHistory = hasMore;
      setState(() {});
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _syncJumpToLatest();
        _ensureViewportFilled();
      });
    } catch (_) {
      if (!mounted) return;
      _loadingOlder = false;
      _olderLoadFailed = true;
      setState(() {});
    }
  }

  void _syncJumpToLatest({bool markNew = false}) {
    if (!mounted || !_scrollCtrl.hasClients) return;
    final show = !_isNearBottom();
    final hasNew = (markNew || _hasNewBelow) && show;
    if (show == _showJumpToLatest && hasNew == _hasNewBelow) return;
    setState(() {
      _showJumpToLatest = show;
      _hasNewBelow = hasNew;
    });
  }

  Future<void> _scrollToBottom({bool animate = false}) async {
    if (!_scrollCtrl.hasClients) return;
    final target = _reverseList ? 0.0 : _scrollCtrl.position.maxScrollExtent;
    if (animate) {
      await _scrollCtrl.animateTo(
        target,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
      );
    } else {
      _scrollCtrl.jumpTo(target);
    }
    if (mounted) _syncJumpToLatest();
  }

  Future<void> _jumpToLatest() async {
    if (!_scrollCtrl.hasClients) return;
    if (_hasNewBelow) setState(() => _hasNewBelow = false);
    await _scrollToBottom(animate: true);
  }

  void _afterFrame(
    List<TgMessage> messages,
    bool wasNearBottom,
    double? previousPixels,
    double? previousMaxExtent,
  ) {
    final suppressGrowth = _suppressOlderGrowth;
    _suppressOlderGrowth = false;
    if (_lastCount != messages.length) {
      final previous = _lastCount;
      final grew = previous >= 0 && messages.length > previous;
      _lastCount = messages.length;
      if (_focusMessageId == null && !(grew && suppressGrowth)) {
        final lastOutgoing = messages.isNotEmpty && messages.last.isOutgoing;
        if (grew &&
            chatShouldAutoScrollOnGrowth(
              wasNearBottom: wasNearBottom,
              lastIsOutgoing: lastOutgoing,
            )) {
          if (mounted) unawaited(_scrollToBottom(animate: true));
        } else if (grew) {
          if (_reverseList &&
              previousPixels != null &&
              previousMaxExtent != null &&
              _scrollCtrl.hasClients) {
            final position = _scrollCtrl.position;
            final extentDelta = position.maxScrollExtent - previousMaxExtent;
            final target = chatReversePreservedOffset(
              oldOffset: previousPixels,
              extentDelta: extentDelta,
              newMaxScrollExtent: position.maxScrollExtent,
            );
            if ((target - position.pixels).abs() > 0.5) {
              _scrollCtrl.jumpTo(target);
            }
          }
          if (mounted) _syncJumpToLatest(markNew: true);
        }
      }
    }
    if (_pendingRestoreOffset != null && messages.isNotEmpty) {
      final offset = _pendingRestoreOffset!;
      _pendingRestoreOffset = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scrollCtrl.hasClients) return;
        final max = _scrollCtrl.position.maxScrollExtent;
        if (max > 0) _scrollCtrl.jumpTo(offset.clamp(0.0, max));
      });
    }
    if (_focusMessageId != null && !_focusScrolled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _focusScrolled) return;
        final targetContext = _focusKey.currentContext;
        if (targetContext == null) return;
        _focusScrolled = true;
        unawaited(
          Scrollable.ensureVisible(
            targetContext,
            alignment: 0.45,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOut,
          ).then((_) {
            if (mounted && _focusMessageId != null) {
              setState(() => _focusMessageId = null);
            }
          }),
        );
      });
    }
    // 历史页不足一屏或已到已加载最上端时自动补页；放在帧回调末尾，确保
    // 滚动范围已经按本帧的新数据更新。
    _ensureViewportFilled();
    // 图片消息：还没下载的开始下载（downloadPhoto 内部会去重并触发重建）
    final isGroup = widget.account.chats[widget.chatId]?.isGroup == true;
    for (final m in messages) {
      if (isGroup && !m.isOutgoing && m.hasSenderIdentity) {
        widget.account.ensureSenderProfile(m);
      }
      if (m.isPhoto &&
          m.photoPath.isEmpty &&
          !m.photoLoading &&
          m.photoError == null) {
        unawaited(widget.account.downloadPhoto(m));
      }
      if (m.isSticker &&
          m.stickerPath.isEmpty &&
          !m.stickerLoading &&
          m.stickerError == null) {
        unawaited(widget.account.downloadSticker(m));
      }
    }
    if (widget.state.autoTranslate) {
      var started = 0;
      for (final m in messages) {
        if (started >= 2) break;
        if (m.isOutgoing || m.translatableText.isEmpty) continue;
        if (m.translation != null || m.translationLoading) continue;
        if (_autoTried.contains(m.id)) continue;
        _autoTried.add(m.id);
        if (widget.state.isBlocked(m.text)) continue;
        if (!widget.state.shouldAutoTranslateText(m.translatableText)) {
          continue;
        }
        started++;
        unawaited(_translate(m, auto: true));
      }
    }
  }

  Future<void> _translate(TgMessage m, {bool auto = false}) async {
    if (m.translationLoading) return;
    if (auto) _autoTried.add(m.id);
    setState(() {
      m.translationLoading = true;
      m.translationError = null;
      m.translationLinks = const [];
    });
    try {
      final hasCaption = m.isPhoto || m.isDocument || m.isVoice || m.isVideo;
      final out = await widget.state.translateRich(
        m.translatableText,
        links: hasCaption ? m.captionLinks : m.textLinks,
      );
      if (!mounted) return;
      final source = m.translatableText.trim();
      if (auto && out.text.trim() == source) {
        setState(() {
          m.translation = null;
          m.translationLinks = const [];
          m.translationLoading = false;
        });
        return;
      }
      setState(() {
        m.translation = out.text;
        m.translationLinks = out.links;
        m.translationLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        m.translationLoading = false;
        if (!auto) {
          m.translationError = e.toString().replaceFirst('Exception: ', '');
        }
      });
    }
  }

  Widget _buildDisplayItem(MessageDisplayItem item) {
    if (!item.isAlbum) return _buildBubble(item.messages.first);
    return _buildAlbumBubble(item.messages);
  }

  Widget _buildAlbumBubble(List<TgMessage> items) {
    final scheme = Theme.of(context).colorScheme;
    final lead = items.first;
    final outgoing = lead.isOutgoing;
    final fg = outgoing ? scheme.onPrimaryContainer : scheme.onSurface;
    final chat = widget.account.chats[widget.chatId];
    final showSender = chat?.isGroup == true && !outgoing;
    TgMessage? captionItem;
    for (final message in items) {
      if (message.caption.trim().isNotEmpty) {
        captionItem = message;
        break;
      }
    }
    final caption = captionItem?.caption.trim() ?? '';
    final menuTarget = captionItem ?? lead;
    final pinned = items.any((m) => m.isPinned);
    final lastDate = items.last.date;

    final bubble = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPressStart: (details) {
        unawaited(TouchFeedback.heavy());
        _longPressGlobal = details.globalPosition;
      },
      onLongPressEnd: (_) {
        final pos = _longPressGlobal;
        _longPressGlobal = null;
        if (pos != null) _showMessageMenu(menuTarget, globalPosition: pos);
      },
      onLongPressCancel: () => _longPressGlobal = null,
      onSecondaryTapDown: (details) {
        _showMessageMenu(
          menuTarget,
          globalPosition: details.globalPosition,
          alignToPointer: true,
        );
      },
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
          decoration: BoxDecoration(
            color: outgoing
                ? scheme.primaryContainer
                : scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(16),
              topRight: const Radius.circular(16),
              bottomLeft: Radius.circular(outgoing ? 16 : 4),
              bottomRight: Radius.circular(outgoing ? 4 : 16),
            ),
            border: outgoing
                ? null
                : Border.all(
                    color: scheme.outlineVariant.withValues(alpha: 0.35),
                  ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _albumGrid(items),
              if (captionItem != null && caption.isNotEmpty) ...[
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: LinkifiedText(
                          captionItem.caption,
                          links: captionItem.captionLinks,
                          style: TextStyle(
                            fontSize: 15,
                            height: 1.42,
                            color: fg,
                          ),
                          chatId: captionItem.chatId,
                        ),
                      ),
                      const SizedBox(width: 4),
                      InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: captionItem.translationLoading
                            ? null
                            : () => _translate(captionItem!),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 2,
                          ),
                          child: Text(
                            captionItem.translationLoading
                                ? '翻译中…'
                                : captionItem.translation == null
                                ? '翻译'
                                : '重新翻译',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: fg.withValues(alpha: 0.7),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (captionItem.translation != null &&
                    captionItem.translation!.trim().isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: LinkifiedText(
                      captionItem.translation!,
                      links: captionItem.translationLinks,
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.42,
                        color: fg.withValues(alpha: 0.86),
                      ),
                      chatId: captionItem.chatId,
                    ),
                  ),
                ],
                if (captionItem.translationError != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 4, 6, 0),
                    child: Text(
                      '翻译失败：${captionItem.translationError}',
                      style: TextStyle(fontSize: 12, color: scheme.error),
                    ),
                  ),
              ],
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 5, 2, 0),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${items.length} 项',
                      style: TextStyle(
                        fontSize: 10.5,
                        color: fg.withValues(alpha: 0.58),
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (pinned)
                      Padding(
                        padding: const EdgeInsets.only(right: 5),
                        child: Icon(
                          Icons.push_pin_rounded,
                          size: 12,
                          color: fg.withValues(alpha: 0.62),
                        ),
                      ),
                    Text(
                      formatTimeHm(lastDate),
                      style: TextStyle(
                        fontSize: 11,
                        color: fg.withValues(alpha: 0.62),
                      ),
                    ),
                    Builder(
                      builder: (btnContext) => InkWell(
                        enableFeedback: false,
                        onTap: TouchFeedback.onTap(
                          () => _showMessageMenu(
                            menuTarget,
                            anchorContext: btnContext,
                          ),
                        ),
                        borderRadius: BorderRadius.circular(6),
                        child: Padding(
                          padding: const EdgeInsets.all(3),
                          child: Icon(
                            Icons.more_horiz_rounded,
                            size: 16,
                            color: fg.withValues(alpha: 0.68),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (!showSender) {
      return Align(
        alignment: outgoing ? Alignment.centerRight : Alignment.centerLeft,
        child: bubble,
      );
    }
    final senderName = widget.account.senderNameOf(lead).trim();
    return Align(
      alignment: Alignment.centerLeft,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: CircleAvatarName(
              name: senderName.isEmpty ? '群' : senderName,
              size: 30,
              imagePath: widget.account.senderAvatarOf(lead),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (senderName.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 4, bottom: 3),
                    child: Text(
                      senderName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: scheme.primary,
                      ),
                    ),
                  ),
                bubble,
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _albumGrid(List<TgMessage> items) {
    final columns = items.length == 2 || items.length == 4 ? 2 : 3;
    final ratio = items.length == 2
        ? 1.28
        : items.length == 4
        ? 1.06
        : 1.0;
    const spacing = 2.0;
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final cellWidth =
              (constraints.maxWidth - spacing * (columns - 1)) / columns;
          final cellHeight = cellWidth / ratio;
          return Wrap(
            spacing: spacing,
            runSpacing: spacing,
            children: [
              for (final message in items)
                SizedBox(
                  width: cellWidth,
                  height: cellHeight,
                  child: _albumTile(message),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _albumTile(TgMessage message) {
    final scheme = Theme.of(context).colorScheme;
    final isVideo = message.isVideo;
    if (isVideo &&
        message.videoThumbFileId != 0 &&
        message.videoThumbPath.isEmpty &&
        !message.videoThumbRequested) {
      unawaited(widget.account.downloadVideoThumb(message));
    }
    Widget media;
    if (isVideo) {
      final thumbReady = message.videoThumbPath.isNotEmpty;
      media = Stack(
        fit: StackFit.expand,
        children: [
          if (thumbReady)
            Image.file(
              File(message.videoThumbPath),
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => ColoredBox(
                color: scheme.primary.withValues(alpha: 0.16),
                child: Icon(
                  Icons.movie_outlined,
                  size: 30,
                  color: scheme.primary,
                ),
              ),
            )
          else
            ColoredBox(
              color: scheme.primary.withValues(alpha: 0.16),
              child: Icon(
                Icons.movie_outlined,
                size: 30,
                color: scheme.primary,
              ),
            ),
          if (message.videoLoading)
            const Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else
            Center(
              child: Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.46),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.play_arrow_rounded,
                  color: Colors.white,
                  size: 26,
                ),
              ),
            ),
          if (message.videoDuration > 0)
            Positioned(
              right: 6,
              bottom: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.58),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  formatDuration(message.videoDuration),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
        ],
      );
    } else {
      final ready =
          message.photoPath.isNotEmpty && File(message.photoPath).existsSync();
      media = ready
          ? Image.file(
              File(message.photoPath),
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => ColoredBox(
                color: scheme.primary.withValues(alpha: 0.14),
                child: Icon(
                  Icons.image_outlined,
                  size: 30,
                  color: scheme.primary,
                ),
              ),
            )
          : ColoredBox(
              color: scheme.primary.withValues(alpha: 0.14),
              child: Center(
                child: message.photoLoading
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        Icons.image_outlined,
                        size: 30,
                        color: scheme.primary,
                      ),
              ),
            );
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (message.isPhoto) {
          if (message.photoPath.isNotEmpty &&
              File(message.photoPath).existsSync()) {
            openPhotoPreview(context, message.photoPath);
          } else {
            message.photoError = null;
            unawaited(widget.account.downloadPhoto(message));
          }
        } else if (message.isVideo) {
          unawaited(_playVideoMessage(message));
        }
      },
      onLongPressStart: (details) {
        unawaited(TouchFeedback.heavy());
        _longPressGlobal = details.globalPosition;
      },
      onLongPressEnd: (_) {
        final pos = _longPressGlobal;
        _longPressGlobal = null;
        if (pos != null) _showMessageMenu(message, globalPosition: pos);
      },
      onLongPressCancel: () => _longPressGlobal = null,
      child: ClipRRect(borderRadius: BorderRadius.circular(10), child: media),
    );
  }

  Widget _buildBubble(TgMessage m) {
    final chat = widget.account.chats[widget.chatId];
    final showSender = chat?.isGroup == true && !m.isOutgoing;
    TgMessage? replied;
    if (m.replyToMessageId > 0) {
      for (final item in widget.account.messagesOf(widget.chatId)) {
        if (item.id == m.replyToMessageId) {
          replied = item;
          break;
        }
      }
    }
    final repliedName = replied != null
        ? widget.account.senderNameOf(replied)
        : (m.replyToMessageId > 0 ? widget.account.replyOriginNameOf(m) : '');
    final bubble = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPressStart: (details) {
        unawaited(TouchFeedback.heavy());
        _longPressGlobal = details.globalPosition;
      },
      onLongPressEnd: (_) {
        final pos = _longPressGlobal;
        _longPressGlobal = null;
        if (pos != null) _showMessageMenu(m, globalPosition: pos);
      },
      onLongPressCancel: () => _longPressGlobal = null,
      onSecondaryTapDown: (details) => _showMessageMenu(
        m,
        globalPosition: details.globalPosition,
        alignToPointer: true,
      ),
      child: _MessageBubble(
        key: ValueKey(m.id),
        message: m,
        state: widget.state,
        targetLangLabel: '目标语言',
        showSender: showSender,
        senderName: showSender ? widget.account.senderNameOf(m) : '',
        senderAvatarPath: showSender ? widget.account.senderAvatarOf(m) : '',
        replyPreview: m.replyToMessageId > 0 ? m.replyPreviewFor(replied) : '',
        replyAuthor: repliedName,
        onReplyTap: m.replyToMessageId > 0
            ? () => unawaited(
                _jumpToMessageId(m.replyToMessageId, towardOlder: true),
              )
            : null,
        onMenu: (ctx) => _showMessageMenu(m, anchorContext: ctx),
        onOpenContact: () => _openContact(m),
        onInlineButton: (button, key) => _tapInlineButton(m, button, key),
        busyInlineKeys: _inlineButtonBusy,
        translationOnly: widget.state.translationDisplay == 'translation',
        translationRevealedOriginal: _revealedTranslationOriginal.contains(
          m.id,
        ),
        onToggleTranslationOriginal: () {
          setState(() {
            if (!_revealedTranslationOriginal.remove(m.id)) {
              _revealedTranslationOriginal.add(m.id);
            }
          });
        },
        onTranslate: () => _translate(m),
        onReveal: () => setState(() => m.revealed = true),
        onRetryPhoto: () {
          m.photoError = null;
          widget.account.downloadPhoto(m);
        },
        onDownloadDocument: () {
          m.docError = null;
          widget.account.downloadDocument(m);
        },
        onDownloadVoice: () {
          m.voiceError = null;
          widget.account.downloadVoice(m);
        },
        onPlayVoice: () => _playVoiceMessage(m),
        onRecognizeSpeech: () {
          m.speechRecognitionError = '';
          widget.account.recognizeSpeech(m);
        },
        onDownloadAudio: () {
          m.audioError = null;
          widget.account.downloadAudio(m);
        },
        onPlayAudio: () => _playAudioMessage(m),
        onDownloadVideo: () => _playVideoMessage(m),
        onRetrySticker: () {
          m.stickerError = null;
          widget.account.downloadSticker(m);
        },
        onReaction: (emoji) => _toggleReaction(m, emoji),
        onVotePoll: (values) =>
            widget.account.votePoll(widget.chatId, m.id, values),
        onRefreshPoll: () =>
            widget.account.refreshPollResults(widget.chatId, m.id),
        onStopPoll: () => widget.account.stopPoll(widget.chatId, m.id),
      ),
    );
    return _wrapSelection([m], bubble);
  }

  Future<void> _playAudioMessage(TgMessage m) async {
    final chatTitle = widget.account.chats[widget.chatId]?.title ?? '';
    final track = audioPlaybackTrack(
      widget.account,
      m,
      extraSubtitle: chatTitle,
    );
    unawaited(MediaPlayerController.instance.openQueue([track]));
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const MediaPlayerPage()));
  }

  Future<void> _playVoiceMessage(TgMessage m) async {
    final chatTitle = widget.account.chats[widget.chatId]?.title ?? '';
    final track = voicePlaybackTrack(
      widget.account,
      m,
      extraSubtitle: chatTitle,
    );
    unawaited(MediaPlayerController.instance.openQueue([track]));
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const MediaPlayerPage()));
  }

  Future<void> _playVideoMessage(TgMessage m) async {
    m.videoError = null;
    final target = await widget.account.prepareVideoPlayback(m);
    if (!mounted) return;
    if (target != null && target.isNotEmpty) {
      openVideoWithSystem(target);
    } else if (m.videoError != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('视频加载失败：${m.videoError}')));
    }
  }

  Future<void> _openContact(TgMessage message) async {
    final contact = message.contact;
    if (contact == null) return;
    final chatId = await widget.account.openContactChat(contact);
    if (!mounted) return;
    if (chatId == null) {
      _toast(widget.account.lastError ?? '无法打开该联系人');
      return;
    }
    if (chatId != widget.chatId) {
      widget.onOpenChat?.call(chatId);
    }
  }

  Future<String?> _promptCallbackPassword() async {
    final ctrl = TextEditingController();
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('输入两步验证密码'),
        content: TextField(
          controller: ctrl,
          obscureText: true,
          autofocus: true,
          decoration: const InputDecoration(hintText: '两步验证密码'),
          onSubmitted: (v) => Navigator.of(ctx).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return value;
  }

  Future<void> _tapInlineButton(
    TgMessage message,
    TgInlineButton button,
    String key,
  ) async {
    if (_inlineButtonBusy.contains(key)) return;
    switch (button.kind) {
      case TgInlineButtonKind.url:
        await openLinkUrl(button.url, hashtagChatId: message.chatId);
        return;
      case TgInlineButtonKind.copyText:
        await Clipboard.setData(ClipboardData(text: button.copyText));
        _toast('已复制');
        return;
      case TgInlineButtonKind.user:
        setState(() => _inlineButtonBusy.add(key));
        try {
          final chatId = await widget.account.openUserChatById(button.userId);
          if (!mounted) return;
          if (chatId == null) {
            _toast(widget.account.lastError ?? '无法打开该用户');
          } else if (chatId != widget.chatId) {
            widget.onOpenChat?.call(chatId);
          }
        } finally {
          if (mounted) setState(() => _inlineButtonBusy.remove(key));
        }
        return;
      case TgInlineButtonKind.callback:
      case TgInlineButtonKind.callbackWithPassword:
      case TgInlineButtonKind.callbackGame:
        var password = '';
        if (button.kind == TgInlineButtonKind.callbackWithPassword) {
          final entered = await _promptCallbackPassword();
          if (!mounted || entered == null) return;
          password = entered;
        }
        final buttonLabel = button.text.length > 40
            ? button.text.substring(0, 40)
            : button.text;
        widget.state.core.log(
          'inline tap chat=${message.chatId} msg=${message.id} '
          'kind=${button.kind.name} label=$buttonLabel data_len=${button.data.length}',
        );
        setState(() => _inlineButtonBusy.add(key));
        try {
          final answer = await widget.account.answerCallbackQuery(
            message,
            button,
            password: password,
          );
          if (!mounted) return;
          final url = answer.url.trim();
          final text = answer.text.trim();
          widget.state.core.log(
            'inline answer chat=${message.chatId} msg=${message.id} '
            'text_len=${text.length} alert=${answer.showAlert} url_len=${url.length}',
          );
          if (url.isNotEmpty) {
            await openLinkUrl(url, hashtagChatId: message.chatId);
            if (!mounted) return;
          }
          if (text.isNotEmpty && shouldShowCallbackAnswerToast(text)) {
            if (answer.showAlert) {
              await showDialog<void>(
                context: context,
                builder: (ctx) => AlertDialog(
                  content: Text(text),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: const Text('知道了'),
                    ),
                  ],
                ),
              );
            } else {
              _toast(text);
            }
          }
        } catch (e, st) {
          widget.state.core.log(
            'inline button error chat=${message.chatId} msg=${message.id}: $e',
          );
          widget.state.core.log('inline button stack: $st');
          if (mounted) _toast('按钮操作失败：${_errorText(e)}');
        } finally {
          if (mounted) setState(() => _inlineButtonBusy.remove(key));
        }
        return;
      case TgInlineButtonKind.switchInline:
      case TgInlineButtonKind.disabled:
      case TgInlineButtonKind.unsupported:
        _toast('暂不支持该按钮');
        return;
    }
  }

  Widget _wrapSelection(List<TgMessage> messages, Widget bubble) {
    if (!_selectionMode || messages.isEmpty) return bubble;
    final scheme = Theme.of(context).colorScheme;
    final selected = messages.every((m) => _selectedIds.contains(m.id));
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _toggleSelectionGroup(messages),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Icon(
              selected
                  ? Icons.check_circle_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 23,
              color: selected ? scheme.primary : scheme.onSurfaceVariant,
            ),
          ),
          Expanded(child: AbsorbPointer(child: bubble)),
        ],
      ),
    );
  }

  void _toggleSelectionGroup(List<TgMessage> messages) {
    setState(() {
      final allSelected = messages.every((m) => _selectedIds.contains(m.id));
      for (final message in messages) {
        if (allSelected) {
          _selectedIds.remove(message.id);
        } else {
          _selectedIds.add(message.id);
        }
      }
    });
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  String _errorText(Object e) => e.toString().replaceFirst('Exception: ', '');

  /// 输入框内容变化时同步草稿；编辑已有消息期间不覆盖原草稿。
  void _onInputChanged() {
    if (!mounted || _editTarget != null) return;
    final text = _inputCtrl.text;
    if (widget.account.draftForChat(widget.chatId) == text) return;
    widget.account.setDraft(widget.chatId, text);
  }

  void _restoreDraftText() {
    final draft = widget.account.draftForChat(widget.chatId);
    _inputCtrl.text = draft;
    _inputCtrl.selection = TextSelection.collapsed(offset: draft.length);
  }

  void _startReply(TgMessage m) {
    if (_editTarget != null) _restoreDraftText();
    setState(() {
      _editTarget = null;
      _replyTarget = m;
    });
    _inputFocus.requestFocus();
  }

  void _startEdit(TgMessage m) {
    setState(() {
      _replyTarget = null;
      _editTarget = m;
    });
    _inputCtrl.text = m.text;
    _inputCtrl.selection = TextSelection.collapsed(
      offset: _inputCtrl.text.length,
    );
    _inputFocus.requestFocus();
  }

  void _clearComposerMode() {
    setState(() {
      _replyTarget = null;
      _editTarget = null;
    });
  }

  void _cancelComposerMode() {
    if (_editTarget != null) _restoreDraftText();
    _clearComposerMode();
  }

  Future<void> _copyMessage(TgMessage m) async {
    await Clipboard.setData(ClipboardData(text: m.actionPreview));
    _toast('已复制全文');
  }

  Future<_DeleteScope?> _askDeleteScope({
    required int count,
    required bool canDeleteForEveryone,
  }) {
    return showDialog<_DeleteScope>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除消息'),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(count == 1 ? '选择这条消息的删除范围。' : '选择所选 $count 条消息的删除范围。'),
              const SizedBox(height: 10),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.phone_android_rounded),
                title: const Text('仅删除本地'),
                subtitle: const Text('只从当前设备移除，其他成员仍可看到'),
                onTap: () => Navigator.of(ctx).pop(_DeleteScope.local),
              ),
              if (canDeleteForEveryone)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.delete_forever_rounded,
                    color: Theme.of(ctx).colorScheme.error,
                  ),
                  title: const Text('对所有人删除'),
                  subtitle: const Text('将从所有成员的聊天中撤回'),
                  onTap: () => Navigator.of(ctx).pop(_DeleteScope.everyone),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDelete(TgMessage m) async {
    final scope = await _askDeleteScope(
      count: 1,
      canDeleteForEveryone: m.isOutgoing,
    );
    if (scope == null || !mounted) return;
    try {
      await widget.account.deleteMessage(
        widget.chatId,
        m.id,
        revoke: scope == _DeleteScope.everyone,
      );
      if (_replyTarget?.id == m.id || _editTarget?.id == m.id) {
        if (_editTarget?.id == m.id) _restoreDraftText();
        _clearComposerMode();
      }
    } catch (e) {
      _toast('删除失败：${_errorText(e)}');
    }
  }

  Future<void> _pickForwardTarget(TgMessage m) async {
    final targets = buildForwardTargets(widget.account);
    if (targets.isEmpty) {
      _toast('没有可转发的会话');
      return;
    }
    final picked = await showForwardTargetPicker(context, widget.account);
    if (picked == null || !mounted) return;
    try {
      await widget.account.forwardMessage(
        fromChatId: widget.chatId,
        messageId: m.id,
        toChatId: picked,
      );
      final name = picked == widget.account.savedMessagesChatId
          ? '收藏夹'
          : widget.account.chats[picked]?.title ?? '目标会话';
      _toast('已转发至 $name');
    } catch (e) {
      _toast('转发失败：${_errorText(e)}');
    }
  }

  Future<void> _togglePin(TgMessage m) async {
    try {
      await widget.account.pinMessage(widget.chatId, m.id, pin: !m.isPinned);
      _toast(m.isPinned ? '已置顶' : '已取消置顶');
    } catch (e) {
      _toast('置顶失败：${_errorText(e)}');
    }
  }

  Future<void> _showTextSelectionDialog(TgMessage m) async {
    final text = m.translatableText.trim();
    if (text.isEmpty) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('选择文字'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460, maxHeight: 380),
          child: SingleChildScrollView(
            child: SelectableText(
              text,
              style: const TextStyle(fontSize: 15, height: 1.5),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: text));
              if (ctx.mounted) Navigator.of(ctx).pop();
              if (mounted) _toast('已复制全文');
            },
            child: const Text('复制全文'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('完成'),
          ),
        ],
      ),
    );
  }

  Future<void> _openChatSearch() async {
    final chat = widget.account.chats[widget.chatId];
    final picked = await Navigator.of(context).push<TgMessage>(
      MaterialPageRoute(
        builder: (_) => ChatSearchPage(
          account: widget.account,
          chatId: widget.chatId,
          chatTitle: chat?.title ?? '',
        ),
      ),
    );
    if (picked == null || !mounted) return;
    await _jumpToMessageId(picked.id);
  }

  Future<void> _openChatInfo() async {
    final left = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) =>
            ChatInfoPage(account: widget.account, chatId: widget.chatId),
      ),
    );
    if (!mounted) return;
    if (left == true) {
      final close = widget.onLeftChat ?? widget.onBack;
      if (close != null) {
        close();
      } else if (Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    }
  }

  Widget _buildJoinBar(TgChat chat) {
    final scheme = Theme.of(context).colorScheme;
    final label = chat.isChannel ? '加入频道' : '加入群组';
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      decoration: BoxDecoration(
        color: scheme.surface,
        border: Border(
          top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.45)),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: chatContentMaxWidth),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _joiningChat ? null : () => _joinCurrentChat(chat),
                icon: _joiningChat
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.group_add_rounded, size: 20),
                label: Text(_joiningChat ? '正在加入' : label),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(44),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildReadOnlyChannelBar() {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(
        color: scheme.surface,
        border: Border(
          top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.45)),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.campaign_outlined,
              size: 18,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Text(
              '已加入频道 · 仅管理员可发言',
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _joinCurrentChat(TgChat chat) async {
    if (_joiningChat) return;
    setState(() => _joiningChat = true);
    final ok = await widget.account.joinChatById(chat.id);
    if (!mounted) return;
    setState(() => _joiningChat = false);
    if (!ok) {
      _toast(widget.account.lastError ?? '加入失败');
      return;
    }
    final updated = widget.account.chats[chat.id];
    if (updated != null && updated.isChannel && !updated.canPost) {
      _toast('已加入频道，仅管理员可发言');
    } else {
      _toast(chat.isChannel ? '已加入频道' : '已加入群组');
    }
  }

  Future<void> _jumpToMessageId(int targetId, {bool? towardOlder}) async {
    if (targetId <= 0) return;
    final exists = widget.account
        .messagesOf(widget.chatId)
        .any((m) => m.id == targetId);
    if (!exists) {
      await widget.account.openChatAtMessage(widget.chatId, targetId);
    }
    if (!mounted) return;
    final found = widget.account
        .messagesOf(widget.chatId)
        .any((m) => m.id == targetId);
    if (!found) {
      _toast('原消息不存在或已删除');
      return;
    }
    final token = ++_focusSeekToken;
    setState(() {
      _focusMessageId = targetId;
      _focusScrolled = false;
      _selectedIds.clear();
    });
    unawaited(_seekFocusMessage(targetId, token, towardOlder: towardOlder));
  }

  Future<void> _seekFocusMessage(int id, int token, {bool? towardOlder}) async {
    for (var attempt = 0; attempt < 48; attempt++) {
      if (!mounted || token != _focusSeekToken || _focusMessageId != id) {
        return;
      }
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || token != _focusSeekToken || _focusMessageId != id) {
        return;
      }
      final targetContext = _focusKey.currentContext;
      if (targetContext != null) {
        if (_focusScrolled) return;
        _focusScrolled = true;
        await Scrollable.ensureVisible(
          targetContext,
          alignment: 0.42,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
        if (mounted && token == _focusSeekToken && _focusMessageId == id) {
          setState(() => _focusMessageId = null);
        }
        return;
      }
      if (!_scrollCtrl.hasClients || !_reverseList) continue;
      final position = _scrollCtrl.position;
      if (position.maxScrollExtent <= 0) continue;
      final messages = widget.account.messagesOf(widget.chatId);
      final index = messages.indexWhere((m) => m.id == id);
      if (index < 0) return;
      final bool older;
      if (towardOlder != null) {
        older = towardOlder;
      } else {
        final progress = (position.pixels / position.maxScrollExtent).clamp(
          0.0,
          1.0,
        );
        final estimatedIndex = (1 - progress) * (messages.length - 1);
        older = index < estimatedIndex;
      }
      final delta = position.viewportDimension * 0.8;
      final next = older
          ? (position.pixels + delta).clamp(0.0, position.maxScrollExtent)
          : (position.pixels - delta).clamp(0.0, position.maxScrollExtent);
      if ((next - position.pixels).abs() < 1) break;
      _scrollCtrl.jumpTo(next);
    }
    if (mounted && token == _focusSeekToken && _focusMessageId == id) {
      setState(() => _focusMessageId = null);
      _toast('未找到原消息，可能已超出已加载的历史记录');
    }
  }

  Widget _buildSelectionToolbar(ColorScheme scheme) {
    return Row(
      children: [
        IconButton(
          onPressed: _exitSelection,
          tooltip: '退出多选',
          icon: const Icon(Icons.close_rounded),
        ),
        Expanded(
          child: Text(
            '已选择 ${_selectedIds.length} 条',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
        ),
        IconButton(
          onPressed: _copySelected,
          tooltip: '复制所选',
          icon: const Icon(Icons.copy_rounded),
        ),
        IconButton(
          onPressed: _forwardSelected,
          tooltip: '转发所选',
          icon: const Icon(Icons.forward_rounded),
        ),
        IconButton(
          onPressed: _deleteSelected,
          tooltip: '删除所选',
          icon: Icon(Icons.delete_outline_rounded, color: scheme.error),
        ),
      ],
    );
  }

  void _enterSelection(TgMessage message) {
    FocusScope.of(context).unfocus();
    setState(() => _selectedIds.add(message.id));
  }

  void _exitSelection() {
    if (_selectedIds.isEmpty) return;
    setState(() => _selectedIds.clear());
  }

  List<int> _selectedMessageIdsInOrder() => widget.account
      .messagesOf(widget.chatId)
      .where((m) => _selectedIds.contains(m.id))
      .map((m) => m.id)
      .toList();

  Future<void> _copySelected() async {
    final text = selectedMessagesCopyText(
      widget.account.messagesOf(widget.chatId),
      _selectedIds,
    );
    if (text.trim().isEmpty) {
      _toast('所选消息没有可复制的文字');
      return;
    }
    final count = _selectedMessageIdsInOrder().length;
    await Clipboard.setData(ClipboardData(text: text));
    _toast('已复制 $count 条消息');
  }

  Future<void> _forwardSelected() async {
    final ids = _selectedMessageIdsInOrder();
    if (ids.isEmpty) return;
    final targets = buildForwardTargets(widget.account);
    if (targets.isEmpty) {
      _toast('没有可转发的会话');
      return;
    }
    final picked = await showForwardTargetPicker(context, widget.account);
    if (picked == null || !mounted) return;
    try {
      await widget.account.forwardMessages(
        fromChatId: widget.chatId,
        messageIds: ids,
        toChatId: picked,
      );
      if (!mounted) return;
      final name = picked == widget.account.savedMessagesChatId
          ? '收藏夹'
          : widget.account.chats[picked]?.title ?? '目标会话';
      setState(() => _selectedIds.clear());
      _toast('已转发 ${ids.length} 条消息至 $name');
    } catch (e) {
      _toast('转发失败：${_errorText(e)}');
    }
  }

  Future<void> _deleteSelected() async {
    final ids = _selectedMessageIdsInOrder();
    if (ids.isEmpty) return;
    final selected = widget.account
        .messagesOf(widget.chatId)
        .where((m) => ids.contains(m.id))
        .toList();
    final canEveryone =
        selected.isNotEmpty && selected.every((m) => m.isOutgoing);
    final scope = await _askDeleteScope(
      count: ids.length,
      canDeleteForEveryone: canEveryone,
    );
    if (scope == null || !mounted) return;
    try {
      await widget.account.deleteMessages(
        widget.chatId,
        ids,
        revoke: scope == _DeleteScope.everyone,
      );
      if (!mounted) return;
      if (_editTarget != null && ids.contains(_editTarget!.id)) {
        _restoreDraftText();
      }
      setState(() {
        _selectedIds.clear();
        if (_replyTarget != null && ids.contains(_replyTarget!.id)) {
          _replyTarget = null;
        }
        if (_editTarget != null && ids.contains(_editTarget!.id)) {
          _editTarget = null;
        }
      });
      _toast(
        scope == _DeleteScope.everyone
            ? '已删除 ${ids.length} 条消息'
            : '已从本地删除 ${ids.length} 条消息',
      );
    } catch (e) {
      _toast('删除失败：${_errorText(e)}');
    }
  }

  Future<void> _showMessageMenu(
    TgMessage m, {
    Offset? globalPosition,
    BuildContext? anchorContext,
    bool alignToPointer = false,
  }) async {
    if (_messageMenuOpen) return;
    _messageMenuOpen = true;
    // 弹出菜单前收起输入法，避免键盘和菜单一起出现。
    FocusScope.of(context).unfocus();
    final overlayState = Overlay.of(context);
    final overlayBox = overlayState.context.findRenderObject() as RenderBox?;
    final overlaySize = overlayBox?.size ?? MediaQuery.sizeOf(context);
    Offset? anchor;
    Rect? anchorRect;
    if (anchorContext != null) {
      final box = anchorContext.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize) {
        final topLeft = box.localToGlobal(Offset.zero);
        final overlayTopLeft = overlayBox?.globalToLocal(topLeft) ?? topLeft;
        anchorRect = overlayTopLeft & box.size;
      }
    } else if (globalPosition != null) {
      anchor = overlayBox?.globalToLocal(globalPosition) ?? globalPosition;
    }
    final messageText = m.translatableText.trim();
    final entries = <MessageActionItem>[
      const MessageActionItem(
        value: 'copy',
        label: '复制全文',
        icon: Icons.copy_rounded,
      ),
      if (messageText.isNotEmpty)
        const MessageActionItem(
          value: 'select',
          label: '选择文字',
          icon: Icons.text_fields_rounded,
        ),
      const MessageActionItem(
        value: 'reply',
        label: '回复',
        icon: Icons.reply_rounded,
      ),
      const MessageActionItem(
        value: 'react',
        label: '表情回应',
        icon: Icons.add_reaction_outlined,
      ),
      if (m.canEditText)
        const MessageActionItem(
          value: 'edit',
          label: '编辑',
          icon: Icons.edit_rounded,
        ),
      const MessageActionItem(
        value: 'forward',
        label: '转发',
        icon: Icons.forward_rounded,
      ),
      MessageActionItem(
        value: 'pin',
        label: m.isPinned ? '取消置顶' : '置顶',
        icon: m.isPinned ? Icons.push_pin_outlined : Icons.push_pin_rounded,
      ),
      const MessageActionItem(
        value: 'multi',
        label: '多选',
        icon: Icons.checklist_rounded,
      ),
      const MessageActionItem(
        value: 'delete',
        label: '删除',
        icon: Icons.delete_outline_rounded,
        destructive: true,
      ),
    ];
    String? action;
    try {
      action = await showMessageActionMenu(
        context: context,
        overlaySize: overlaySize,
        position: placeMessageMenu(
          overlaySize: overlaySize,
          anchor: anchor,
          anchorRect: anchorRect,
          itemCount: entries.length,
          alignToPointer: alignToPointer,
        ),
        items: entries,
      );
    } finally {
      _messageMenuOpen = false;
    }
    if (action == null || !mounted) return;
    switch (action) {
      case 'copy':
        await _copyMessage(m);
        break;
      case 'select':
        await _showTextSelectionDialog(m);
        break;
      case 'reply':
        _startReply(m);
        break;
      case 'react':
        await _showReactionPicker(m);
        break;
      case 'edit':
        _startEdit(m);
        break;
      case 'forward':
        await _pickForwardTarget(m);
        break;
      case 'pin':
        await _togglePin(m);
        break;
      case 'multi':
        _enterSelection(m);
        break;
      case 'delete':
        await _confirmDelete(m);
        break;
    }
  }

  static const List<String> _quickReactions = [
    '👍',
    '❤️',
    '🔥',
    '🥰',
    '👏',
    '😁',
    '🤔',
    '🤯',
    '😱',
    '🎉',
    '🤩',
    '🙏',
    '👎',
    '👌',
    '🤣',
    '🥱',
  ];

  Future<void> _showReactionPicker(TgMessage m) async {
    final chosen = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        final scheme = Theme.of(sheetContext).colorScheme;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 12),
                  child: Text(
                    '表情回应',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 10,
                  children: [
                    for (final emoji in _quickReactions)
                      InkWell(
                        onTap: () => Navigator.of(sheetContext).pop(emoji),
                        borderRadius: BorderRadius.circular(22),
                        child: Container(
                          width: 44,
                          height: 44,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: m.hasChosenReaction(emoji)
                                ? scheme.primaryContainer
                                : scheme.surfaceContainerHigh,
                            border: m.hasChosenReaction(emoji)
                                ? Border.all(color: scheme.primary, width: 1.4)
                                : null,
                          ),
                          child: Text(
                            emoji,
                            style: const TextStyle(fontSize: 22),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
    if (chosen == null || !mounted) return;
    await _toggleReaction(m, chosen);
  }

  Future<void> _toggleReaction(TgMessage m, String emoji) async {
    try {
      await widget.account.toggleReaction(widget.chatId, m.id, emoji);
    } catch (e) {
      if (mounted) _toast('表情回应失败：${_errorText(e)}');
    }
  }

  Future<void> _send({String? translatedText}) async {
    final original = _inputCtrl.text;
    final source = (translatedText ?? original).trim();
    if (source.isEmpty || _sending || _sendingMedia) return;
    final editing = _editTarget;
    final replying = _replyTarget;
    setState(() => _sending = true);
    if (translatedText == null) _inputCtrl.clear();
    var toSend = source;
    try {
      // 发送前翻译：先把输入内容翻成设定的发送语言，再发送译文。
      if (translatedText == null && widget.state.translateBeforeSend) {
        try {
          final out = await widget.state.translate(
            toSend,
            targetLang: widget.state.outgoingLang,
          );
          if (out.trim().isNotEmpty) toSend = out.trim();
        } catch (e) {
          if (mounted) {
            _inputCtrl.text = original;
            _inputCtrl.selection = TextSelection.collapsed(
              offset: _inputCtrl.text.length,
            );
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  '翻译失败，未发送：${e.toString().replaceFirst('Exception: ', '')}',
                ),
              ),
            );
          }
          return;
        }
      }
      if (editing != null) {
        await widget.account.editText(widget.chatId, editing.id, toSend);
        if (mounted) _restoreDraftText();
      } else {
        await widget.account.sendText(
          widget.chatId,
          toSend,
          replyToMessageId: replying?.id,
        );
      }
      if (mounted) {
        setState(() {
          _editTarget = null;
          _replyTarget = null;
        });
      }
    } catch (e) {
      if (mounted) {
        _inputCtrl.text = original;
        _inputCtrl.selection = TextSelection.collapsed(
          offset: _inputCtrl.text.length,
        );
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${editing != null ? '编辑' : '发送'}失败：${e.toString().replaceFirst('Exception: ', '')}',
            ),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _sending = false);
        _inputFocus.requestFocus();
      }
    }
  }

  Future<void> _pickAndSendMedia(LocalMediaKind kind) async {
    if (_sending || _sendingMedia) return;
    _inputFocus.unfocus();
    List<PickedLocalFile> files = const [];
    try {
      if (kind == LocalMediaKind.photo || kind == LocalMediaKind.video) {
        files = await pickLocalFiles(kind: pickerKindForMedia(kind));
      } else {
        final one = await pickLocalFile(kind: pickerKindForMedia(kind));
        if (one != null) files = [one];
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '无法选择文件：${e.toString().replaceFirst('Exception: ', '')}',
            ),
          ),
        );
      }
      return;
    }
    if (files.isEmpty || !mounted) return;
    if (files.length == 1) {
      await _sendPickedMedia(files.first, kind);
      return;
    }
    var picked = files;
    if (picked.length > 10) {
      picked = picked.take(10).toList(growable: false);
      _toast('一次最多发送 10 项，已选取前 10 项');
    }
    await _sendPickedAlbum(picked, kind);
  }

  Future<void> _sendPickedAlbum(
    List<PickedLocalFile> files,
    LocalMediaKind kind,
  ) async {
    if (files.length < 2) return;
    final replying = _replyTarget;
    final label = kind == LocalMediaKind.video ? '视频' : '图片';
    final original = _inputCtrl.text;
    final caption = original.trim();
    setState(() => _sendingMedia = true);
    if (caption.isNotEmpty) _inputCtrl.clear();
    try {
      await widget.account.sendLocalAlbum(
        widget.chatId,
        files,
        kind: kind,
        caption: caption,
        replyToMessageId: replying?.id,
      );
      if (mounted) {
        setState(() => _replyTarget = null);
        _scrollToBottom(animate: true);
      }
    } catch (e) {
      if (mounted) {
        if (caption.isNotEmpty) {
          _inputCtrl.text = original;
          _inputCtrl.selection = TextSelection.collapsed(
            offset: _inputCtrl.text.length,
          );
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '发送$label相册失败：${e.toString().replaceFirst('Exception: ', '')}',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _sendingMedia = false);
    }
  }

  Future<void> _createPoll() async {
    if (_sending || _sendingMedia) return;
    _inputFocus.unfocus();
    final draft = await showPollComposer(context);
    if (draft == null || !mounted) return;
    final replying = _replyTarget;
    setState(() => _sendingMedia = true);
    try {
      await widget.account.sendPoll(
        widget.chatId,
        question: draft.question,
        options: draft.options,
        anonymous: draft.anonymous,
        allowsMultipleAnswers: draft.allowsMultipleAnswers,
        quiz: draft.quiz,
        correctOptionIndex: draft.correctOptionIndex,
        replyToMessageId: replying?.id,
      );
      if (mounted) {
        setState(() => _replyTarget = null);
        _scrollToBottom(animate: true);
      }
    } catch (e) {
      _toast('创建投票失败：${_errorText(e)}');
    } finally {
      if (mounted) setState(() => _sendingMedia = false);
    }
  }

  Future<void> _openAttachmentMenu() async {
    if (_sending || _sendingMedia) return;
    // 打开附件菜单前先释放输入框焦点，否则 Android 在底部弹窗返回时会
    // 把输入法焦点还给输入框，自动弹出键盘。
    _inputFocus.unfocus();
    FocusManager.instance.primaryFocus?.unfocus();
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        final scheme = Theme.of(sheetContext).colorScheme;
        const items = <(String, IconData, String)>[
          ('photo', Icons.image_outlined, '图片'),
          ('video', Icons.videocam_outlined, '视频'),
          ('voice', Icons.mic_none_rounded, '语音'),
          ('file', Icons.attach_file_rounded, '文件'),
          ('contact', Icons.contact_page_outlined, '联系人'),
          ('poll', Icons.poll_outlined, '投票'),
          ('sticker', Icons.emoji_emotions_outlined, '贴纸'),
          ('gif', Icons.gif_box_outlined, 'GIF'),
          ('scheduled', Icons.upcoming_outlined, '定时消息'),
        ];
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: 6, bottom: 10),
                  child: Text(
                    '发送',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                GridView.count(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  crossAxisCount: 3,
                  childAspectRatio: 1.35,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  children: [
                    for (final item in items)
                      Material(
                        color: scheme.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(16),
                        child: InkWell(
                          key: ValueKey('chat-attach-${item.$1}'),
                          borderRadius: BorderRadius.circular(16),
                          onTap: TouchFeedback.onTap(
                            () => Navigator.of(sheetContext).pop(item.$1),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(item.$2, size: 24, color: scheme.primary),
                              const SizedBox(height: 6),
                              Text(
                                item.$3,
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
    if (!mounted) return;
    if (action == null) {
      _inputFocus.unfocus();
      return;
    }
    _handleAttachmentAction(action);
  }

  void _handleAttachmentAction(String action) {
    if (action == 'contact') {
      unawaited(_pickAndSendContact());
    } else if (action == 'voice') {
      unawaited(_pickAndSendVoice());
    } else if (action == 'poll') {
      unawaited(_createPoll());
    } else if (action == 'sticker') {
      unawaited(_pickAndSendSticker());
    } else if (action == 'gif') {
      unawaited(_pickAndSendGif());
    } else if (action == 'scheduled') {
      unawaited(_showScheduledMessages());
    } else {
      unawaited(_pickAndSendMedia(localMediaKindFromAction(action)));
    }
  }

  Future<void> _pickAndSendSticker() async {
    if (_sending || _sendingMedia) return;
    _inputFocus.unfocus();
    final sticker = await showStickerPicker(context, widget.account);
    if (sticker == null || !mounted) return;
    final replying = _replyTarget;
    setState(() => _sendingMedia = true);
    try {
      await widget.account.sendSticker(
        widget.chatId,
        sticker,
        replyToMessageId: replying?.id,
      );
      if (mounted) {
        setState(() => _replyTarget = null);
        _scrollToBottom(animate: true);
      }
    } catch (e) {
      _toast('发送贴纸失败：${_errorText(e)}');
    } finally {
      if (mounted) setState(() => _sendingMedia = false);
    }
  }

  Future<void> _pickAndSendGif() async {
    if (_sending || _sendingMedia) return;
    _inputFocus.unfocus();
    final picked = await showGifPicker(
      context,
      widget.account,
      chatId: widget.chatId,
    );
    if (picked == null || !mounted) return;
    final replying = _replyTarget;
    setState(() => _sendingMedia = true);
    try {
      final ok = await widget.account.sendGif(
        widget.chatId,
        picked.queryId,
        picked.gif.id,
        replyToMessageId: replying?.id,
      );
      if (!mounted) return;
      if (ok) {
        setState(() => _replyTarget = null);
        _scrollToBottom(animate: true);
      } else {
        _toast('发送 GIF 失败：${widget.account.lastError ?? '未知错误'}');
      }
    } catch (e) {
      _toast('发送 GIF 失败：${_errorText(e)}');
    } finally {
      if (mounted) setState(() => _sendingMedia = false);
    }
  }

  Future<DateTime?> _pickScheduleTime() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '定时发送',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.schedule_rounded),
                title: const Text('1 小时后'),
                onTap: () => Navigator.of(sheetContext).pop('1h'),
              ),
              ListTile(
                leading: const Icon(Icons.schedule_rounded),
                title: const Text('3 小时后'),
                onTap: () => Navigator.of(sheetContext).pop('3h'),
              ),
              ListTile(
                leading: const Icon(Icons.wb_sunny_outlined),
                title: const Text('明天 09:00'),
                onTap: () => Navigator.of(sheetContext).pop('tomorrow9'),
              ),
              ListTile(
                leading: const Icon(Icons.nightlight_outlined),
                title: const Text('明天 20:00'),
                onTap: () => Navigator.of(sheetContext).pop('tomorrow20'),
              ),
              ListTile(
                leading: const Icon(Icons.event_outlined),
                title: const Text('选择日期与时间…'),
                onTap: () => Navigator.of(sheetContext).pop('custom'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || picked == null) return null;
    final now = DateTime.now();
    if (picked == '1h') return now.add(const Duration(hours: 1));
    if (picked == '3h') return now.add(const Duration(hours: 3));
    if (picked == 'tomorrow9') {
      final d = DateTime(
        now.year,
        now.month,
        now.day,
      ).add(const Duration(days: 1));
      return DateTime(d.year, d.month, d.day, 9);
    }
    if (picked == 'tomorrow20') {
      final d = DateTime(
        now.year,
        now.month,
        now.day,
      ).add(const Duration(days: 1));
      return DateTime(d.year, d.month, d.day, 20);
    }
    final initial = now.add(const Duration(hours: 1));
    final date = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(const Duration(days: 365)),
    );
    if (date == null || !mounted) return null;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (time == null) return null;
    return DateTime(date.year, date.month, date.day, time.hour, time.minute);
  }

  String _scheduleLabel(DateTime dt) {
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '${dt.month}月${dt.day}日 $hh:$mm';
  }

  Future<void> _scheduleCurrentDraft() async {
    if (_sending || _sendingMedia) return;
    if (_editTarget != null) {
      _toast('编辑消息不支持定时发送');
      return;
    }
    final text = _inputCtrl.text.trim();
    if (text.isEmpty) {
      _toast('先在输入框写好要定时发送的文字');
      return;
    }
    _inputFocus.unfocus();
    final scheduled = await _pickScheduleTime();
    if (!mounted || scheduled == null) return;
    if (!scheduled.isAfter(DateTime.now())) {
      _toast('定时发送时间必须晚于当前时间');
      return;
    }
    final replying = _replyTarget;
    setState(() => _sending = true);
    try {
      await widget.account.scheduleMessage(
        widget.chatId,
        text,
        scheduled.millisecondsSinceEpoch ~/ 1000,
        replyToMessageId: replying?.id,
      );
      if (!mounted) return;
      _inputCtrl.clear();
      widget.account.setDraft(widget.chatId, '');
      setState(() => _replyTarget = null);
      _toast('已定时发送 · ${_scheduleLabel(scheduled)}');
    } catch (e) {
      _toast('定时发送失败：${_errorText(e)}');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _showScheduledMessages() async {
    if (_sending || _sendingMedia) return;
    _inputFocus.unfocus();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => FractionallySizedBox(
        heightFactor: 0.6,
        child: _ScheduledMessagesSheet(
          account: widget.account,
          chatId: widget.chatId,
        ),
      ),
    );
  }

  Future<void> _pickAndSendVoice() async {
    if (_sending || _sendingMedia) return;
    _inputFocus.unfocus();
    PickedLocalFile? file;
    if (VoiceRecorder.isRecordingSupported) {
      file = await showVoiceRecordSheet(context);
    } else {
      try {
        file = await pickLocalFile(kind: 'audio');
      } catch (e) {
        if (mounted) {
          _toast('无法选择音频：${_errorText(e)}');
        }
        return;
      }
      if (file != null && file.durationSeconds <= 0) {
        file = PickedLocalFile(
          path: file.path,
          name: file.name,
          size: file.size,
          mime: file.mime,
          durationSeconds: 1,
        );
      }
    }
    if (file == null || !mounted) return;
    await _sendPickedMedia(file, LocalMediaKind.voice);
  }

  Future<void> _sendPickedMedia(
    PickedLocalFile file,
    LocalMediaKind kind,
  ) async {
    final replying = _replyTarget;
    final label = localMediaKindLabel(kind);
    final original = _inputCtrl.text;
    final caption = original.trim();
    setState(() => _sendingMedia = true);
    if (caption.isNotEmpty) _inputCtrl.clear();
    try {
      await widget.account.sendLocalMedia(
        widget.chatId,
        file,
        kind: kind,
        caption: caption,
        replyToMessageId: replying?.id,
      );
      if (mounted) {
        setState(() => _replyTarget = null);
        _scrollToBottom(animate: true);
      }
    } catch (e) {
      if (mounted) {
        if (caption.isNotEmpty) {
          _inputCtrl.text = original;
          _inputCtrl.selection = TextSelection.collapsed(
            offset: _inputCtrl.text.length,
          );
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '发送$label失败：${e.toString().replaceFirst('Exception: ', '')}',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _sendingMedia = false);
    }
  }

  Future<void> _pickAndSendContact() async {
    if (_sending || _sendingMedia) return;
    _inputFocus.unfocus();
    await widget.account.loadContacts(
      force: widget.account.contactChatIds.isEmpty,
    );
    if (!mounted) return;
    final ids =
        widget.account.contactChatIds
            .where((id) => widget.account.chats.containsKey(id))
            .toList()
          ..sort(
            (a, b) => widget.account.chats[a]!.title.toLowerCase().compareTo(
              widget.account.chats[b]!.title.toLowerCase(),
            ),
          );
    if (ids.isEmpty) {
      _toast('没有可发送的联系人');
      return;
    }
    final picked = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) {
        var query = '';
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final q = query.toLowerCase();
            final filtered = ids.where((id) {
              if (q.isEmpty) return true;
              final title = widget.account.chats[id]!.title.toLowerCase();
              final phone = (widget.account.contactPhones[id] ?? '')
                  .toLowerCase();
              final username = (widget.account.contactUsernames[id] ?? '')
                  .toLowerCase();
              return title.contains(q) ||
                  phone.contains(q) ||
                  username.contains(q);
            }).toList();
            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.62,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                      child: Row(
                        children: [
                          const Icon(Icons.contact_page_outlined, size: 20),
                          const SizedBox(width: 8),
                          Text(
                            '发送联系人',
                            style: Theme.of(context).textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: TextField(
                        onChanged: (value) =>
                            setSheetState(() => query = value.trim()),
                        decoration: const InputDecoration(
                          prefixIcon: Icon(Icons.search_rounded, size: 20),
                          hintText: '搜索联系人姓名 · 手机号 · 用户名',
                          isDense: true,
                        ),
                      ),
                    ),
                    Flexible(
                      child: filtered.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.symmetric(vertical: 32),
                              child: Text(
                                '未找到匹配联系人',
                                style: TextStyle(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                              ),
                            )
                          : ListView.builder(
                              shrinkWrap: true,
                              itemCount: filtered.length,
                              itemBuilder: (context, index) {
                                final id = filtered[index];
                                final chat = widget.account.chats[id]!;
                                final phone =
                                    (widget.account.contactPhones[id] ?? '')
                                        .trim();
                                final username =
                                    (widget.account.contactUsernames[id] ?? '')
                                        .trim();
                                final hasPhone = phone.isNotEmpty;
                                final subtitle = hasPhone
                                    ? phone
                                    : username.isNotEmpty
                                    ? '@$username · 将发送主页链接'
                                    : '未公开手机号 · 将发送用户链接';
                                return ListTile(
                                  leading: CircleAvatarName(
                                    name: chat.title,
                                    size: 38,
                                  ),
                                  title: Text(
                                    chat.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: Text(subtitle),
                                  trailing: Icon(
                                    hasPhone
                                        ? Icons.send_rounded
                                        : Icons.link_rounded,
                                    size: 18,
                                  ),
                                  onTap: () =>
                                      Navigator.of(sheetContext).pop(id),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    if (picked == null || !mounted) return;
    final replying = _replyTarget;
    setState(() => _sendingMedia = true);
    try {
      await widget.account.sendContactByChatId(
        widget.chatId,
        picked,
        replyToMessageId: replying?.id,
      );
      if (mounted) {
        setState(() => _replyTarget = null);
        unawaited(_scrollToBottom(animate: true));
      }
    } catch (e) {
      if (mounted) {
        _toast('发送联系人失败：${e.toString().replaceFirst('Exception: ', '')}');
      }
    } finally {
      if (mounted) setState(() => _sendingMedia = false);
    }
  }

  Future<void> _translateDraft() async {
    final text = _inputCtrl.text.trim();
    if (text.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('先输入要翻译的内容')));
      return;
    }
    FocusScope.of(context).unfocus();
    final outcome = await showDialog<_DraftTranslateOutcome>(
      context: context,
      builder: (_) => _DraftTranslateDialog(state: widget.state, text: text),
    );
    if (!mounted || outcome == null) return;
    if (outcome.action == _DraftAction.replace) {
      _inputCtrl.text = outcome.text;
      _inputCtrl.selection = TextSelection.collapsed(
        offset: _inputCtrl.text.length,
      );
      _inputFocus.requestFocus();
      return;
    }
    _inputCtrl.clear();
    await _send(translatedText: outcome.text);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final chat = widget.account.chats[widget.chatId];
    final messages = widget.account.messagesOf(widget.chatId);
    final displayItems = groupMessagesByAlbum(messages);
    final media = MediaQuery.sizeOf(context);
    final compactLandscape = media.width > media.height && media.height < 520;
    if (chat == null) {
      return Center(
        child: Text(
          '会话不存在或已删除',
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
      );
    }
    if (chat.photoFileId > 0 &&
        chat.photoPath.isEmpty &&
        !chat.photoRequested) {
      unawaited(widget.account.downloadAvatar(chat));
    }
    final hasScrollClients = _scrollCtrl.hasClients;
    final previousPixels = hasScrollClients
        ? _scrollCtrl.position.pixels
        : null;
    final previousMaxExtent = hasScrollClients
        ? _scrollCtrl.position.maxScrollExtent
        : null;
    final wasNearBottom = _isNearBottom();
    final displayIndexById = <int, int>{
      for (var index = 0; index < displayItems.length; index++)
        displayItems[index].id: index,
    };
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _afterFrame(messages, wasNearBottom, previousPixels, previousMaxExtent);
      }
    });

    return Column(
      children: [
        Container(
          height: compactLandscape ? 54 : 68,
          padding: EdgeInsets.fromLTRB(
            widget.onBack != null ? 4 : (compactLandscape ? 12 : 20),
            0,
            compactLandscape ? 12 : 20,
            0,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: chatContentMaxWidth),
              child: _selectionMode
                  ? _buildSelectionToolbar(scheme)
                  : Row(
                      children: [
                        if (widget.onBack != null)
                          IconButton(
                            onPressed: widget.onBack,
                            tooltip: '返回会话列表',
                            icon: const Icon(Icons.arrow_back_rounded),
                          ),
                        CircleAvatarName(
                          name: chat.title,
                          size: compactLandscape ? 32 : 40,
                          imagePath: chat.photoPath,
                        ),
                        SizedBox(width: compactLandscape ? 8 : 12),
                        Expanded(
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: TouchFeedback.onTap(_openChatInfo),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          chat.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: compactLandscape
                                                ? 15
                                                : 16,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          chat.isChannel
                                              ? '频道'
                                              : chat.isGroup
                                              ? '群组'
                                              : '私聊',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: scheme.onSurfaceVariant,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        IconButton(
                          onPressed: TouchFeedback.onTap(_openChatInfo),
                          tooltip: '会话资料',
                          icon: const Icon(Icons.info_outline_rounded),
                        ),
                        IconButton(
                          onPressed: _openChatSearch,
                          tooltip: '搜索消息',
                          icon: const Icon(Icons.search_rounded),
                        ),
                        if (widget.state.autoTranslate)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: scheme.secondaryContainer,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.translate_rounded,
                                  size: 14,
                                  color: scheme.onSecondaryContainer,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  '自动翻译',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: scheme.onSecondaryContainer,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
            ),
          ),
        ),
        const Divider(),
        Expanded(
          child: LayoutBuilder(
            builder: (context, bodyConstraints) {
              final contentWidth =
                  bodyConstraints.maxWidth > chatContentMaxWidth
                  ? chatContentMaxWidth
                  : bodyConstraints.maxWidth;
              final sideInset = (bodyConstraints.maxWidth - contentWidth) / 2;
              return Stack(
                children: [
                  Positioned.fill(
                    child: Center(
                      child: SizedBox(
                        width: contentWidth,
                        height: bodyConstraints.maxHeight,
                        child: messages.isEmpty
                            ? Center(
                                child: _openingChat
                                    ? const SizedBox(
                                        width: 22,
                                        height: 22,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            '暂无消息，发一条打个招呼吧',
                                            style: TextStyle(
                                              fontSize: 14,
                                              color: scheme.onSurfaceVariant,
                                            ),
                                          ),
                                          if ((widget.account.lastError ?? '')
                                              .trim()
                                              .isNotEmpty)
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                top: 8,
                                              ),
                                              child: Text(
                                                widget.account.lastError!
                                                    .trim(),
                                                textAlign: TextAlign.center,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color: scheme.error,
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                              )
                            : _reverseList
                            ? ListView.builder(
                                controller: _scrollCtrl,
                                reverse: true,
                                padding: const EdgeInsets.fromLTRB(
                                  20,
                                  14,
                                  20,
                                  14,
                                ),
                                itemCount: displayItems.length,
                                findChildIndexCallback: (key) {
                                  if (key is! ValueKey<int>) return null;
                                  final dataIndex = displayIndexById[key.value];
                                  if (dataIndex == null) return null;
                                  return chatReverseItemIndex(
                                    displayItems.length,
                                    dataIndex,
                                  );
                                },
                                itemBuilder: (context, i) {
                                  final item =
                                      displayItems[chatReverseItemIndex(
                                        displayItems.length,
                                        i,
                                      )];
                                  final focused =
                                      _focusMessageId != null &&
                                      item.containsId(_focusMessageId!);
                                  return KeyedSubtree(
                                    key: ValueKey<int>(item.id),
                                    child: Container(
                                      key: focused ? _focusKey : null,
                                      decoration: focused
                                          ? BoxDecoration(
                                              color: scheme.secondaryContainer
                                                  .withValues(alpha: 0.3),
                                              borderRadius:
                                                  BorderRadius.circular(14),
                                            )
                                          : null,
                                      child: _buildDisplayItem(item),
                                    ),
                                  );
                                },
                              )
                            : SingleChildScrollView(
                                controller: _scrollCtrl,
                                padding: const EdgeInsets.fromLTRB(
                                  20,
                                  14,
                                  20,
                                  14,
                                ),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    for (final item in displayItems)
                                      Container(
                                        key:
                                            _focusMessageId != null &&
                                                item.containsId(
                                                  _focusMessageId!,
                                                )
                                            ? _focusKey
                                            : null,
                                        decoration:
                                            _focusMessageId != null &&
                                                item.containsId(
                                                  _focusMessageId!,
                                                )
                                            ? BoxDecoration(
                                                color: scheme.secondaryContainer
                                                    .withValues(alpha: 0.3),
                                                borderRadius:
                                                    BorderRadius.circular(14),
                                              )
                                            : null,
                                        child: _buildDisplayItem(item),
                                      ),
                                  ],
                                ),
                              ),
                      ),
                    ),
                  ),
                  if (_showJumpToLatest)
                    Positioned(
                      right: sideInset + 16,
                      bottom: 12,
                      child: Material(
                        color: scheme.primaryContainer,
                        elevation: 3,
                        shadowColor: scheme.shadow.withValues(alpha: 0.3),
                        borderRadius: BorderRadius.circular(22),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(22),
                          onTap: _jumpToLatest,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(12, 8, 14, 8),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.keyboard_double_arrow_down_rounded,
                                  size: 18,
                                  color: scheme.onPrimaryContainer,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  _hasNewBelow ? '有新消息 · 回到底部' : '回到底部',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: scheme.onPrimaryContainer,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
        if (!_selectionMode &&
            (chat.isChannel || chat.isGroup) &&
            !chat.isMember)
          _buildJoinBar(chat)
        else if (!_selectionMode && chat.isChannel && !chat.canPost)
          _buildReadOnlyChannelBar()
        else if (!_selectionMode)
          Container(
            padding: compactLandscape
                ? const EdgeInsets.fromLTRB(12, 6, 12, 8)
                : const EdgeInsets.fromLTRB(16, 12, 16, 14),
            decoration: BoxDecoration(
              color: scheme.surface,
              border: Border(
                top: BorderSide(
                  color: scheme.outlineVariant.withValues(alpha: 0.45),
                ),
              ),
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: chatContentMaxWidth,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_editTarget != null || _replyTarget != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainerHigh,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                _editTarget != null
                                    ? Icons.edit_rounded
                                    : Icons.reply_rounded,
                                size: 18,
                                color: scheme.primary,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      _editTarget != null
                                          ? '编辑消息'
                                          : '回复 ${_replyTarget!.isOutgoing ? '我' : (widget.account.senderNameOf(_replyTarget!).trim().isEmpty ? '消息' : widget.account.senderNameOf(_replyTarget!))}',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: scheme.primary,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      (_editTarget ?? _replyTarget!)
                                          .actionPreview,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                tooltip: '取消',
                                onPressed: _cancelComposerMode,
                                icon: const Icon(Icons.close_rounded, size: 18),
                                visualDensity: VisualDensity.compact,
                              ),
                            ],
                          ),
                        ),
                      ),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        if (_editTarget == null)
                          IconButton(
                            key: const ValueKey('chat-attach-button'),
                            tooltip: '发送图片 · 视频 · 文件等',
                            onPressed: (_sending || _sendingMedia)
                                ? null
                                : _openAttachmentMenu,
                            icon: _sendingMedia
                                ? const SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.add_rounded, size: 24),
                          ),
                        Expanded(
                          child: TextField(
                            controller: _inputCtrl,
                            focusNode: _inputFocus,
                            enabled: !_sendingMedia,
                            minLines: 1,
                            maxLines: 4,
                            textInputAction: TextInputAction.send,
                            onSubmitted: (_) => _send(),
                            decoration: InputDecoration(
                              hintText: _editTarget != null ? '编辑消息…' : '输入消息…',
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 18,
                                vertical: 13,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        IconButton(
                          tooltip: '翻译输入内容',
                          onPressed: (_sending || _sendingMedia)
                              ? null
                              : _translateDraft,
                          icon: const Icon(Icons.translate_rounded, size: 20),
                        ),
                        const SizedBox(width: 2),
                        Tooltip(
                          message: widget.state.translateBeforeSend
                              ? '翻译为${TranslatorLabels.labelOf(widget.state.outgoingLang)}后发送'
                              : (_editTarget != null ? '保存' : '发送 · 长按定时发送'),
                          child: FilledButton(
                            onPressed: (_sending || _sendingMedia)
                                ? null
                                : _send,
                            onLongPress:
                                (_sending ||
                                    _sendingMedia ||
                                    _editTarget != null)
                                ? null
                                : () => unawaited(_scheduleCurrentDraft()),
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(52, 48),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                              ),
                            ),
                            child: _sending
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : Icon(
                                    _editTarget != null
                                        ? Icons.check_rounded
                                        : Icons.send_rounded,
                                    size: 20,
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 消息下方机器人内联键盘：每行等宽按钮，支持 URL · 回调 · 复制 · 用户等类型。
class _InlineKeyboardView extends StatelessWidget {
  const _InlineKeyboardView({
    required this.message,
    required this.busyKeys,
    required this.onTap,
  });

  final TgMessage message;
  final Set<String> busyKeys;
  final void Function(TgInlineButton button, String key) onTap;

  Widget _button(
    BuildContext context,
    TgInlineButton button,
    int row,
    int col,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final key = '${message.id}:$row:$col';
    final busy = busyKeys.contains(key);
    final enabled = button.isInteractive && !busy;
    final fg = enabled
        ? scheme.primary
        : scheme.onSurfaceVariant.withValues(alpha: 0.55);
    Widget? leading;
    if (busy) {
      leading = SizedBox(
        width: 14,
        height: 14,
        child: CircularProgressIndicator(strokeWidth: 2, color: fg),
      );
    } else if (button.kind == TgInlineButtonKind.copyText) {
      leading = Icon(Icons.copy_rounded, size: 14, color: fg);
    } else if (button.kind == TgInlineButtonKind.user) {
      leading = Icon(Icons.person_outline_rounded, size: 15, color: fg);
    }
    final trailing = button.opensUrl
        ? Icon(
            Icons.open_in_new_rounded,
            size: 14,
            color: scheme.primary.withValues(alpha: 0.82),
          )
        : null;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: ValueKey('inline-button-${message.id}-$row-$col'),
        borderRadius: BorderRadius.circular(10),
        onTap: enabled ? TouchFeedback.onTap(() => onTap(button, key)) : null,
        child: Ink(
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest.withValues(
              alpha: button.isInteractive ? 0.92 : 0.48,
            ),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: 0.34),
            ),
          ),
          child: SizedBox(
            height: 40,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (leading != null) ...[leading, const SizedBox(width: 5)],
                  Flexible(
                    child: Text(
                      button.text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: fg,
                      ),
                    ),
                  ),
                  if (trailing != null) ...[const SizedBox(width: 4), trailing],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = message.inlineKeyboard;
    if (rows.isEmpty) return const SizedBox.shrink();
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 420),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var r = 0; r < rows.length; r++)
            Padding(
              padding: EdgeInsets.only(top: r == 0 ? 4 : 5),
              child: Row(
                children: [
                  for (var c = 0; c < rows[r].length; c++) ...[
                    if (c > 0) const SizedBox(width: 5),
                    Expanded(child: _button(context, rows[r][c], r, c)),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({
    super.key,
    required this.message,
    required this.state,
    required this.targetLangLabel,
    this.showSender = false,
    this.senderName = '',
    this.senderAvatarPath = '',
    this.replyPreview = '',
    this.replyAuthor = '',
    this.onReplyTap,
    this.onMenu,
    this.onOpenContact,
    this.onInlineButton,
    this.busyInlineKeys = const <String>{},
    this.translationOnly = false,
    this.translationRevealedOriginal = false,
    this.onToggleTranslationOriginal,
    required this.onTranslate,
    required this.onReveal,
    required this.onRetryPhoto,
    required this.onDownloadDocument,
    required this.onDownloadVoice,
    required this.onPlayVoice,
    required this.onRecognizeSpeech,
    required this.onDownloadAudio,
    required this.onPlayAudio,
    required this.onDownloadVideo,
    required this.onRetrySticker,
    this.onReaction,
    this.onVotePoll,
    this.onRefreshPoll,
    this.onStopPoll,
  });

  final TgMessage message;
  final AppState state;
  final String targetLangLabel;
  final bool showSender;
  final String senderName;
  final String senderAvatarPath;
  final String replyPreview;
  final String replyAuthor;
  final VoidCallback? onReplyTap;
  final void Function(BuildContext)? onMenu;
  final VoidCallback? onOpenContact;
  final void Function(TgInlineButton button, String key)? onInlineButton;
  final Set<String> busyInlineKeys;
  final bool translationOnly;
  final bool translationRevealedOriginal;
  final VoidCallback? onToggleTranslationOriginal;
  final VoidCallback onTranslate;
  final VoidCallback onReveal;
  final VoidCallback onRetryPhoto;
  final VoidCallback onDownloadDocument;
  final VoidCallback onDownloadVoice;
  final VoidCallback onPlayVoice;
  final VoidCallback onRecognizeSpeech;
  final VoidCallback onDownloadAudio;
  final VoidCallback onPlayAudio;
  final VoidCallback onDownloadVideo;
  final VoidCallback onRetrySticker;
  final void Function(String emoji)? onReaction;
  final Future<void> Function(List<String> optionValues)? onVotePoll;
  final Future<void> Function()? onRefreshPoll;
  final Future<void> Function()? onStopPoll;

  Widget _locationView(BuildContext context, Color fg) {
    final scheme = Theme.of(context).colorScheme;
    final isVenue = message.isVenue;
    final title = isVenue
        ? (message.venueTitle.trim().isEmpty ? '地点' : message.venueTitle.trim())
        : '位置';
    final address = isVenue ? message.venueAddress.trim() : '';
    final hasCoords = message.latitude != 0 || message.longitude != 0;
    final coords = hasCoords
        ? '${message.latitude.toStringAsFixed(5)}, ${message.longitude.toStringAsFixed(5)}'
        : '';
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 230, maxWidth: 300),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: scheme.primary.withValues(alpha: 0.22)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  radius: 18,
                  backgroundColor: scheme.primary.withValues(alpha: 0.16),
                  child: Icon(
                    isVenue ? Icons.place_rounded : Icons.my_location_rounded,
                    size: 19,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontSize: 14.5,
                          height: 1.3,
                          fontWeight: FontWeight.w700,
                          color: fg,
                        ),
                      ),
                      if (address.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          address,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.35,
                            color: fg.withValues(alpha: 0.78),
                          ),
                        ),
                      ],
                      if (coords.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          coords,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: fg.withValues(alpha: 0.62),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (hasCoords)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => unawaited(
                  openExternalUrl(
                    'https://maps.google.com/?q=${message.latitude},${message.longitude}',
                  ),
                ),
                icon: const Icon(Icons.map_outlined, size: 16),
                label: const Text('在地图中打开'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 消息下方的表情回应胶囊；点一下与长按菜单里的选择保持一致（再点一次取消）。
  Widget _reactionBar(BuildContext context) {
    final list = List<TgReaction>.from(message.reactions)
      ..sort((a, b) => b.count.compareTo(a.count));
    if (list.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 2),
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final r in list)
            InkWell(
              onTap: onReaction == null ? null : () => onReaction!(r.emoji),
              borderRadius: BorderRadius.circular(12),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: r.chosen
                      ? scheme.primaryContainer
                      : scheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: r.chosen
                        ? scheme.primary
                        : scheme.outlineVariant.withValues(alpha: 0.45),
                    width: r.chosen ? 1.2 : 0.7,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      r.emoji,
                      style: const TextStyle(fontSize: 13, height: 1.1),
                    ),
                    if (r.count > 1) ...[
                      const SizedBox(width: 3),
                      Text(
                        '${r.count}',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: r.chosen
                              ? scheme.onPrimaryContainer
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  static String _formatBytes(int bytes) {
    if (bytes <= 0) return '';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  static bool _bodyMentionsWebPage(TgMessage m) {
    final body = m.translatableText;
    if (body.isEmpty || !m.hasWebPage) return false;
    final url = m.webPageUrl.trim();
    final label = m.webPageLabel.trim();
    return (url.isNotEmpty && body.contains(url)) ||
        (label.isNotEmpty && body.contains(label));
  }

  Widget _replyQuote(BuildContext context, Color fg) {
    if (replyPreview.trim().isEmpty) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: fg.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onReplyTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 3,
                  height: 30,
                  decoration: BoxDecoration(
                    color: fg.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (replyAuthor.trim().isNotEmpty)
                        Text(
                          replyAuthor,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: fg.withValues(alpha: 0.85),
                          ),
                        ),
                      Text(
                        replyPreview,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: fg.withValues(alpha: 0.72),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 群聊收到的消息在气泡左侧显示发言人头像与昵称。
  Widget _withSender(BuildContext context, Widget bubble) {
    if (!showSender || message.isOutgoing) {
      return Align(
        alignment: message.isOutgoing
            ? Alignment.centerRight
            : Alignment.centerLeft,
        child: bubble,
      );
    }
    final scheme = Theme.of(context).colorScheme;
    final name = senderName.trim();
    return Align(
      alignment: Alignment.centerLeft,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: CircleAvatarName(
              name: name.isEmpty ? '群' : name,
              size: 30,
              imagePath: senderAvatarPath,
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (name.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 4, bottom: 3),
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: scheme.primary,
                      ),
                    ),
                  ),
                bubble,
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _documentView(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = message.isOutgoing
        ? scheme.onPrimaryContainer
        : scheme.onSurface;
    final downloaded =
        message.docPath.isNotEmpty && File(message.docPath).existsSync();
    final name = message.docName.trim().isEmpty
        ? '未命名文件'
        : message.docName.trim();
    final size = _formatBytes(message.docSize);
    final String status;
    if (message.docLoading) {
      status = '正在下载…';
    } else if (message.docError != null) {
      status = '下载失败：${message.docError}';
    } else if (downloaded) {
      status = size.isEmpty ? '已下载到本地' : '$size · 已下载到本地';
    } else {
      status = size.isEmpty ? '文件' : size;
    }
    return Container(
      constraints: const BoxConstraints(minWidth: 220, maxWidth: 320),
      padding: const EdgeInsets.fromLTRB(10, 10, 8, 10),
      decoration: BoxDecoration(
        color: fg.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: fg.withValues(alpha: 0.12)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              Icons.insert_drive_file_outlined,
              size: 22,
              color: scheme.primary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: fg,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  status,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: message.docError != null
                        ? scheme.error
                        : fg.withValues(alpha: 0.66),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (message.docLoading)
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else if (downloaded)
            TextButton(
              onPressed: () => openWithSystem(message.docPath),
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: const Text(
                '打开',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
            )
          else
            TextButton(
              onPressed: onDownloadDocument,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: Text(
                message.docError == null ? '下载' : '重试',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _stickerView(BuildContext context) {
    if (message.stickerPath.isNotEmpty) {
      final file = File(message.stickerPath);
      if (file.existsSync()) {
        return GestureDetector(
          onTap: () => openPhotoPreview(context, message.stickerPath),
          child: Image.file(
            file,
            width: 120,
            height: 120,
            fit: BoxFit.contain,
            errorBuilder: (context, error, stack) =>
                _stickerPlaceholder(context, '贴纸加载失败', onRetry: onRetrySticker),
          ),
        );
      }
    }
    if (message.stickerError != null) {
      return _stickerPlaceholder(
        context,
        '贴纸下载失败：${message.stickerError}',
        onRetry: onRetrySticker,
      );
    }
    return _stickerPlaceholder(context, '', loading: true);
  }

  Widget _stickerPlaceholder(
    BuildContext context,
    String label, {
    bool loading = false,
    VoidCallback? onRetry,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 120,
      height: 120,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (loading)
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2.2),
            )
          else
            Icon(
              Icons.emoji_emotions_outlined,
              size: 26,
              color: scheme.onSurfaceVariant,
            ),
          if (label.isNotEmpty) ...[
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                label,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
          if (onRetry != null)
            TextButton(
              onPressed: onRetry,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 26),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: const Text('重试', style: TextStyle(fontSize: 11.5)),
            ),
        ],
      ),
    );
  }

  Widget _voiceView(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = message.isOutgoing
        ? scheme.onPrimaryContainer
        : scheme.onSurface;
    final downloaded =
        message.voicePath.isNotEmpty && File(message.voicePath).existsSync();
    final dur = formatDuration(message.voiceDuration);
    final size = _formatBytes(message.voiceSize);
    final String status;
    if (message.voiceLoading) {
      status = '正在下载语音…';
    } else if (message.voiceError != null) {
      status = '下载失败：${message.voiceError}';
    } else if (downloaded) {
      status = size.isEmpty ? '已下载 · 应用内播放' : '$size · 已下载 · 应用内播放';
    } else {
      status = size.isEmpty ? '点击下载后播放' : '$size · 点击下载后播放';
    }
    return Container(
      constraints: const BoxConstraints(minWidth: 220, maxWidth: 320),
      padding: const EdgeInsets.fromLTRB(10, 10, 8, 10),
      decoration: BoxDecoration(
        color: fg.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: fg.withValues(alpha: 0.12)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.16),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.graphic_eq_rounded,
                  size: 20,
                  color: scheme.primary,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '语音消息 · $dur',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: fg,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      status,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: message.voiceError != null
                            ? scheme.error
                            : fg.withValues(alpha: 0.66),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (message.voiceLoading)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else if (downloaded)
                TextButton(
                  onPressed: onPlayVoice,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: const Text(
                    '播放',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                )
              else
                TextButton(
                  onPressed: onDownloadVoice,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: Text(
                    message.voiceError == null ? '下载' : '重试',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
          ),
          _voiceSpeechView(context, fg, scheme),
        ],
      ),
    );
  }

  Widget _voiceSpeechView(BuildContext context, Color fg, ColorScheme scheme) {
    final speech = message.speechRecognitionText.trim();
    final pending = message.speechRecognitionPending;
    final error = message.speechRecognitionError.trim();
    if (speech.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(9, 7, 9, 7),
              decoration: BoxDecoration(
                color: fg.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                speech,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.35,
                  color: fg.withValues(alpha: 0.9),
                ),
              ),
            ),
            if (pending) ...[
              const SizedBox(height: 4),
              Text(
                '正在转文字…',
                style: TextStyle(
                  fontSize: 10.5,
                  color: fg.withValues(alpha: 0.6),
                ),
              ),
            ],
          ],
        ),
      );
    }
    if (pending) {
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(
                strokeWidth: 1.8,
                color: fg.withValues(alpha: 0.65),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              '正在转文字…',
              style: TextStyle(
                fontSize: 11.5,
                color: fg.withValues(alpha: 0.66),
              ),
            ),
          ],
        ),
      );
    }
    if (error.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                error,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: scheme.error),
              ),
            ),
            TextButton(
              onPressed: onRecognizeSpeech,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 28),
                padding: const EdgeInsets.symmetric(horizontal: 6),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text(
                '重试',
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      );
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton(
        onPressed: onRecognizeSpeech,
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 28),
          padding: const EdgeInsets.symmetric(horizontal: 0, vertical: 2),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: Text(
          '转文字',
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: fg.withValues(alpha: 0.78),
          ),
        ),
      ),
    );
  }

  Widget _audioView(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = message.isOutgoing
        ? scheme.onPrimaryContainer
        : scheme.onSurface;
    final downloaded =
        message.audioPath.isNotEmpty && File(message.audioPath).existsSync();
    final dur = formatDuration(message.audioDuration);
    final size = _formatBytes(message.audioSize);
    final meta = [
      if (dur.isNotEmpty) dur,
      if (size.isNotEmpty) size,
    ].join(' · ');
    final performer = message.audioPerformer.trim();
    final String status;
    if (message.audioLoading) {
      status = '正在下载音频…';
    } else if (message.audioError != null) {
      status = '下载失败：${message.audioError}';
    } else if (downloaded) {
      status = meta.isEmpty ? '已下载 · 应用内播放' : '$meta · 已下载 · 应用内播放';
    } else {
      status = meta.isEmpty ? '点击下载后播放' : '$meta · 点击下载后播放';
    }
    return Container(
      constraints: const BoxConstraints(minWidth: 240, maxWidth: 340),
      padding: const EdgeInsets.fromLTRB(10, 10, 8, 10),
      decoration: BoxDecoration(
        color: fg.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: fg.withValues(alpha: 0.12)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.16),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.music_note_rounded,
              size: 21,
              color: scheme.primary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  message.audioLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: fg,
                  ),
                ),
                if (performer.isNotEmpty) ...[
                  const SizedBox(height: 1),
                  Text(
                    performer,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: fg.withValues(alpha: 0.78),
                    ),
                  ),
                ],
                const SizedBox(height: 2),
                Text(
                  status,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: message.audioError != null
                        ? scheme.error
                        : fg.withValues(alpha: 0.66),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (message.audioLoading)
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else if (downloaded)
            TextButton(
              onPressed: onPlayAudio,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: const Text(
                '播放',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
            )
          else
            TextButton(
              onPressed: onDownloadAudio,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: Text(
                message.audioError == null ? '下载' : '重试',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _videoView(BuildContext context) {
    final account = state.account;
    if (account == null) return const SizedBox.shrink();
    if (message.videoThumbFileId != 0 &&
        message.videoThumbPath.isEmpty &&
        !message.videoThumbRequested) {
      unawaited(account.downloadVideoThumb(message));
    }
    return ValueListenableBuilder<int>(
      valueListenable: account.videoProgressTick,
      builder: (context, _, _) => _videoCard(context),
    );
  }

  Widget _videoCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = message.isOutgoing
        ? scheme.onPrimaryContainer
        : scheme.onSurface;
    final downloaded =
        message.videoPath.isNotEmpty && File(message.videoPath).existsSync();
    final thumbReady = message.videoThumbPath.isNotEmpty;
    final name = message.videoName.trim().isEmpty
        ? '视频'
        : message.videoName.trim();
    final dur = formatDuration(message.videoDuration);
    final size = _formatBytes(message.videoSize);
    final meta = [dur, if (size.isNotEmpty) size].join(' · ');
    final total = message.videoTotalBytes > 0
        ? message.videoTotalBytes
        : message.videoSize;
    final got = message.videoDownloadedBytes;
    final fraction = total > 0 ? (got / total).clamp(0.0, 1.0) : null;
    final percent = fraction == null ? null : (fraction * 100).round();
    final String status;
    if (downloaded) {
      status = '$meta · 已缓存到本地';
    } else if (message.videoError != null) {
      status = '加载失败：${message.videoError}';
    } else if (message.videoLoading) {
      if (percent != null && got > 0) {
        status = '$meta · 边下边播 · 已缓冲 $percent%';
      } else {
        status = '$meta · 正在缓冲视频…';
      }
    } else {
      status = '$meta · 点击在线播放';
    }
    void onTapCard() {
      if (downloaded) {
        openVideoWithSystem(message.videoPath);
      } else {
        onDownloadVideo();
      }
    }

    final buttonLabel = downloaded
        ? '播放'
        : message.videoLoading
        ? '继续播放'
        : message.videoError != null
        ? '重试'
        : '在线播放';

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTapCard,
        child: Container(
          constraints: const BoxConstraints(minWidth: 240, maxWidth: 340),
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
          decoration: BoxDecoration(
            color: fg.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: fg.withValues(alpha: 0.12)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 92,
                  height: 64,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (thumbReady)
                        Image.file(
                          File(message.videoThumbPath),
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                          errorBuilder: (_, __, ___) => ColoredBox(
                            color: scheme.primary.withValues(alpha: 0.16),
                            child: Icon(
                              Icons.movie_outlined,
                              size: 26,
                              color: scheme.primary,
                            ),
                          ),
                        )
                      else
                        ColoredBox(
                          color: scheme.primary.withValues(alpha: 0.16),
                          child: Icon(
                            Icons.movie_outlined,
                            size: 26,
                            color: scheme.primary,
                          ),
                        ),
                      const Center(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: Colors.black45,
                            shape: BoxShape.circle,
                          ),
                          child: Padding(
                            padding: EdgeInsets.all(6),
                            child: Icon(
                              Icons.play_arrow_rounded,
                              size: 22,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: fg,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      status,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: message.videoError != null
                            ? scheme.error
                            : fg.withValues(alpha: 0.66),
                      ),
                    ),
                    if (message.videoLoading && !downloaded) ...[
                      const SizedBox(height: 5),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        child: LinearProgressIndicator(
                          value: got > 0 ? fraction : null,
                          minHeight: 3,
                          backgroundColor: fg.withValues(alpha: 0.14),
                          color: scheme.primary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 6),
              TextButton(
                onPressed: downloaded
                    ? () => openVideoWithSystem(message.videoPath)
                    : onDownloadVideo,
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: Text(
                  buttonLabel,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _photoView(BuildContext context) {
    if (message.photoPath.isNotEmpty) {
      final file = File(message.photoPath);
      if (file.existsSync()) {
        return MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: () => openPhotoPreview(context, message.photoPath),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: 320,
                  maxHeight: 260,
                ),
                child: Image.file(
                  file,
                  width: 320,
                  fit: BoxFit.cover,
                  errorBuilder: (context, error, stack) => _photoPlaceholder(
                    context,
                    Icons.broken_image_outlined,
                    '图片加载失败',
                  ),
                ),
              ),
            ),
          ),
        );
      }
    }
    if (message.photoError != null) {
      return _photoPlaceholder(
        context,
        Icons.broken_image_outlined,
        '图片下载失败：${message.photoError}',
        onRetry: onRetryPhoto,
      );
    }
    return _photoLoadingPlaceholder(context);
  }

  Widget _photoLoadingPlaceholder(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 300,
      height: 170,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
      ),
      alignment: Alignment.center,
      child: const SizedBox(
        width: 24,
        height: 24,
        child: CircularProgressIndicator(strokeWidth: 2.4),
      ),
    );
  }

  Widget _photoPlaceholder(
    BuildContext context,
    IconData icon,
    String label, {
    VoidCallback? onRetry,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 300,
      height: 170,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 28, color: scheme.onSurfaceVariant),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ),
          if (onRetry != null)
            TextButton(
              onPressed: onRetry,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 30),
                padding: const EdgeInsets.symmetric(horizontal: 12),
              ),
              child: const Text('重试', style: TextStyle(fontSize: 12)),
            ),
        ],
      ),
    );
  }

  /// 当前是否只展示译文（隐藏原文与译文之间的分隔展示）。
  bool get _hideOriginal =>
      translationOnly &&
      message.translation != null &&
      !translationRevealedOriginal;

  Widget _translatedMainText(BuildContext context, TextStyle style) {
    final scheme = Theme.of(context).colorScheme;
    final fg = message.isOutgoing
        ? scheme.onPrimaryContainer
        : scheme.onSurface;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Icon(
            Icons.translate_rounded,
            size: 14,
            color: fg.withValues(alpha: 0.62),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: LinkifiedText(
            message.translation ?? '',
            links: message.translationLinks,
            style: style,
            chatId: message.chatId,
          ),
        ),
      ],
    );
  }

  Widget _captionBody(
    BuildContext context,
    String caption,
    List<TextLink> links,
  ) {
    final style = TextStyle(
      fontSize: 15,
      height: 1.42,
      color: message.isOutgoing
          ? Theme.of(context).colorScheme.onPrimaryContainer
          : Theme.of(context).colorScheme.onSurface,
    );
    if (_hideOriginal) {
      return _translatedMainText(context, style);
    }
    return LinkifiedText(
      caption,
      links: links,
      style: style,
      chatId: message.chatId,
    );
  }

  Widget _contactView(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = message.isOutgoing
        ? scheme.onPrimaryContainer
        : scheme.onSurface;
    final contact = message.contact ?? const TgContact();
    final label = contact.displayLabel;
    final title = label.isEmpty ? '联系人' : label;
    final phone = contact.phoneNumber.trim();
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: ValueKey('contact-card-open-${message.id}'),
        borderRadius: BorderRadius.circular(10),
        onTap: onOpenContact,
        child: Container(
          constraints: const BoxConstraints(minWidth: 230, maxWidth: 340),
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
          decoration: BoxDecoration(
            color: fg.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: fg.withValues(alpha: 0.12)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircleAvatarName(name: title, size: 42),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: fg,
                      ),
                    ),
                    if (phone.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        phone,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: fg.withValues(alpha: 0.76),
                        ),
                      ),
                    ],
                    const SizedBox(height: 2),
                    Text(
                      '联系人名片 · 点击发消息',
                      style: TextStyle(
                        fontSize: 11,
                        color: fg.withValues(alpha: 0.58),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: fg.withValues(alpha: 0.55),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final blocked = state.isBlocked(message.text) && !message.revealed;
    final outgoing = message.isOutgoing;
    final fg = outgoing ? scheme.onPrimaryContainer : scheme.onSurface;

    if (blocked) {
      return _withSender(
        context,
        Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: 0.5),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.shield_outlined,
                size: 16,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Text(
                '已按广告过滤规则隐藏',
                style: TextStyle(
                  fontSize: 12.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              TextButton(
                onPressed: onReveal,
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('显示', style: TextStyle(fontSize: 12.5)),
              ),
            ],
          ),
        ),
      );
    }

    if (message.isSticker) {
      return _withSender(
        context,
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            crossAxisAlignment: outgoing
                ? CrossAxisAlignment.end
                : CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _replyQuote(context, fg),
              Tooltip(
                message: message.stickerEmoji.isEmpty
                    ? '贴纸'
                    : '贴纸 ${message.stickerEmoji}',
                child: _stickerView(context),
              ),
              const SizedBox(height: 2),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (message.isPinned)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Icon(
                        Icons.push_pin_rounded,
                        size: 11,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                      ),
                    ),
                  Text(
                    formatTimeHm(message.date),
                    style: TextStyle(
                      fontSize: 10.5,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                    ),
                  ),
                  if (onMenu != null)
                    Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: Builder(
                        builder: (btnContext) => InkWell(
                          enableFeedback: false,
                          onTap: TouchFeedback.onTap(() => onMenu!(btnContext)),
                          borderRadius: BorderRadius.circular(6),
                          child: Padding(
                            padding: const EdgeInsets.all(2),
                            child: Icon(
                              Icons.more_horiz_rounded,
                              size: 15,
                              color: scheme.onSurfaceVariant.withValues(
                                alpha: 0.8,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              _reactionBar(context),
            ],
          ),
        ),
      );
    }

    return _withSender(
      context,
      Column(
        crossAxisAlignment: outgoing
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: Container(
              margin: const EdgeInsets.symmetric(vertical: 4),
              padding: const EdgeInsets.fromLTRB(14, 10, 12, 8),
              decoration: BoxDecoration(
                color: outgoing
                    ? scheme.primaryContainer
                    : scheme.surfaceContainerHigh,
                borderRadius: BorderRadius.only(
                  topLeft: const Radius.circular(16),
                  topRight: const Radius.circular(16),
                  bottomLeft: Radius.circular(outgoing ? 16 : 4),
                  bottomRight: Radius.circular(outgoing ? 4 : 16),
                ),
                border: outgoing
                    ? null
                    : Border.all(
                        color: scheme.outlineVariant.withValues(alpha: 0.35),
                      ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _replyQuote(context, fg),
                  if (message.poll != null) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 4, 4, 2),
                      child: PollMessageView(
                        poll: message.poll!,
                        foreground: fg,
                        onVote: (values) async {
                          await onVotePoll?.call(values);
                        },
                        onRefresh: onRefreshPoll,
                        onStop: message.isOutgoing ? onStopPoll : null,
                      ),
                    ),
                  ] else if (message.isAnyLocation) ...[
                    Padding(
                      padding: const EdgeInsets.all(4),
                      child: _locationView(context, fg),
                    ),
                  ] else if (message.isPhoto) ...[
                    _photoView(context),
                    if (message.caption.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      _captionBody(
                        context,
                        message.caption,
                        message.captionLinks,
                      ),
                    ],
                  ] else if (message.isDocument) ...[
                    _documentView(context),
                    if (message.caption.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      _captionBody(
                        context,
                        message.caption,
                        message.captionLinks,
                      ),
                    ],
                  ] else if (message.isVoice) ...[
                    _voiceView(context),
                    if (message.caption.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      _captionBody(
                        context,
                        message.caption,
                        message.captionLinks,
                      ),
                    ],
                  ] else if (message.isAudio) ...[
                    _audioView(context),
                    if (message.caption.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      _captionBody(
                        context,
                        message.caption,
                        message.captionLinks,
                      ),
                    ],
                  ] else if (message.isVideo) ...[
                    _videoView(context),
                    if (message.caption.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      _captionBody(
                        context,
                        message.caption,
                        message.captionLinks,
                      ),
                    ],
                  ] else if (message.isContact) ...[
                    _contactView(context),
                  ] else
                    _hideOriginal
                        ? _translatedMainText(
                            context,
                            TextStyle(fontSize: 15, height: 1.42, color: fg),
                          )
                        : LinkifiedText(
                            message.text,
                            links: message.textLinks,
                            style: TextStyle(
                              fontSize: 15,
                              height: 1.42,
                              color: fg,
                            ),
                            chatId: message.chatId,
                          ),
                  if (message.hasWebPage && !_bodyMentionsWebPage(message)) ...[
                    const SizedBox(height: 8),
                    WebPageLinkCard(
                      message: message,
                      foreground: fg,
                      onTranslate: message.webPageUrl.trim().contains('://')
                          ? () {
                              Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => WebTranslatePage(
                                    state: state,
                                    initialUrl: message.webPageUrl,
                                  ),
                                ),
                              );
                            }
                          : null,
                    ),
                  ],
                  if (message.translation != null && !_hideOriginal) ...[
                    const SizedBox(height: 8),
                    Container(height: 1, color: fg.withValues(alpha: 0.14)),
                    const SizedBox(height: 8),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Icon(
                            Icons.translate_rounded,
                            size: 14,
                            color: fg.withValues(alpha: 0.65),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: LinkifiedText(
                            message.translation!,
                            links: message.translationLinks,
                            style: TextStyle(
                              fontSize: 14,
                              height: 1.42,
                              color: fg.withValues(alpha: 0.88),
                            ),
                            chatId: message.chatId,
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (message.translationError != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        '翻译失败：${message.translationError}',
                        style: TextStyle(fontSize: 12, color: scheme.error),
                      ),
                    ),
                  if (message.failed)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        '发送失败',
                        style: TextStyle(fontSize: 12, color: scheme.error),
                      ),
                    ),
                  const SizedBox(height: 4),
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 2,
                    runSpacing: 2,
                    children: [
                      if (message.translatableText.isNotEmpty)
                        if (message.translationLoading)
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SizedBox(
                                  width: 11,
                                  height: 11,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 1.6,
                                    color: fg.withValues(alpha: 0.7),
                                  ),
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  '翻译中…',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: fg.withValues(alpha: 0.7),
                                  ),
                                ),
                              ],
                            ),
                          )
                        else if (message.translation == null)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: Tooltip(
                              message:
                                  '翻译为${TranslatorLabels.labelOf(state.targetLang)}',
                              child: InkWell(
                                onTap: onTranslate,
                                borderRadius: BorderRadius.circular(6),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                    vertical: 2,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.translate_rounded,
                                        size: 13,
                                        color: fg.withValues(alpha: 0.72),
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        '翻译',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w600,
                                          color: fg.withValues(alpha: 0.72),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          )
                        else
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: InkWell(
                              onTap: onTranslate,
                              borderRadius: BorderRadius.circular(6),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 2,
                                ),
                                child: Text(
                                  '重新翻译',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: fg.withValues(alpha: 0.6),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      if (translationOnly &&
                          message.translation != null &&
                          onToggleTranslationOriginal != null)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: InkWell(
                            onTap: onToggleTranslationOriginal,
                            borderRadius: BorderRadius.circular(6),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 2,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    translationRevealedOriginal
                                        ? Icons.visibility_off_rounded
                                        : Icons.visibility_rounded,
                                    size: 13,
                                    color: fg.withValues(alpha: 0.72),
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    translationRevealedOriginal
                                        ? '隐藏原文'
                                        : '显示原文',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: fg.withValues(alpha: 0.72),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      if (message.isPinned)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: Tooltip(
                            message: '已置顶',
                            child: Icon(
                              Icons.push_pin_rounded,
                              size: 12,
                              color: fg.withValues(alpha: 0.62),
                            ),
                          ),
                        ),
                      if (message.isEdited)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: Text(
                            '已编辑',
                            style: TextStyle(
                              fontSize: 10.5,
                              color: fg.withValues(alpha: 0.6),
                            ),
                          ),
                        ),
                      Text(
                        formatTimeHm(message.date),
                        style: TextStyle(
                          fontSize: 11,
                          color: fg.withValues(alpha: 0.62),
                        ),
                      ),
                      if (onMenu != null)
                        Padding(
                          padding: const EdgeInsets.only(left: 4),
                          child: Tooltip(
                            message: '消息操作',
                            child: Builder(
                              builder: (btnContext) => InkWell(
                                enableFeedback: false,
                                onTap: TouchFeedback.onTap(
                                  () => onMenu!(btnContext),
                                ),
                                borderRadius: BorderRadius.circular(6),
                                child: Padding(
                                  padding: const EdgeInsets.all(2),
                                  child: Icon(
                                    Icons.more_horiz_rounded,
                                    size: 16,
                                    color: fg.withValues(alpha: 0.62),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          _reactionBar(context),
          if (message.hasInlineKeyboard && onInlineButton != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: _InlineKeyboardView(
                message: message,
                busyKeys: busyInlineKeys,
                onTap: onInlineButton!,
              ),
            ),
        ],
      ),
    );
  }
}

enum _DraftAction { replace, send }

class _DraftTranslateOutcome {
  const _DraftTranslateOutcome(this.text, this.action);
  final String text;
  final _DraftAction action;
}

/// 发送前翻译预览：可切换目标语言、替换输入框或直接发送译文。
class _DraftTranslateDialog extends StatefulWidget {
  const _DraftTranslateDialog({required this.state, required this.text});

  final AppState state;
  final String text;

  @override
  State<_DraftTranslateDialog> createState() => _DraftTranslateDialogState();
}

class _DraftTranslateDialogState extends State<_DraftTranslateDialog> {
  late String _lang;
  bool _loading = false;
  String? _result;
  String? _error;

  @override
  void initState() {
    super.initState();
    _lang = Translator.languages.containsKey(widget.state.outgoingLang)
        ? widget.state.outgoingLang
        : 'en';
    WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  Future<void> _run() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
      _result = null;
    });
    try {
      final out = await widget.state.translate(widget.text, targetLang: _lang);
      if (!mounted) return;
      setState(() {
        _result = out;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _pickLang() async {
    final picked = await showLanguagePicker(
      context,
      selected: _lang,
      title: '翻译为',
    );
    if (!mounted || picked == null || picked == _lang) return;
    setState(() => _lang = picked);
    // 记住本次选择，后续自动发送沿用
    widget.state.setSetting('outgoing_lang', picked);
    await _run();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final canUse = !_loading && _error == null && (_result ?? '').isNotEmpty;
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.translate_rounded, size: 20),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      '翻译后发送',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Material(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(14),
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: _loading ? null : _pickLang,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '翻译为',
                            style: TextStyle(
                              fontSize: 13.5,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        Text(
                          TranslatorLabels.labelOf(_lang),
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 20,
                          color: scheme.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Container(
                constraints: const BoxConstraints(maxHeight: 360),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: scheme.outlineVariant.withValues(alpha: 0.5),
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      widget.text,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.4,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 10),
                      child: Icon(Icons.arrow_downward_rounded, size: 16),
                    ),
                    if (_loading)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: const [
                            SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            SizedBox(width: 8),
                            Text('翻译中…', style: TextStyle(fontSize: 13)),
                          ],
                        ),
                      )
                    else if (_error != null)
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _error!,
                            style: TextStyle(fontSize: 13, color: scheme.error),
                          ),
                          const SizedBox(height: 8),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: OutlinedButton(
                              onPressed: _run,
                              child: const Text('重试'),
                            ),
                          ),
                        ],
                      )
                    else
                      Flexible(
                        child: SingleChildScrollView(
                          child: SelectableText(
                            _result ?? '',
                            style: const TextStyle(
                              fontSize: 14.5,
                              height: 1.45,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('取消'),
                  ),
                  OutlinedButton(
                    onPressed: canUse
                        ? () => Navigator.of(context).pop(
                            _DraftTranslateOutcome(
                              _result!,
                              _DraftAction.replace,
                            ),
                          )
                        : null,
                    child: const Text('替换输入'),
                  ),
                  FilledButton(
                    onPressed: canUse
                        ? () => Navigator.of(context).pop(
                            _DraftTranslateOutcome(_result!, _DraftAction.send),
                          )
                        : null,
                    child: const Text('翻译并发送'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ScheduledMessagesSheet extends StatefulWidget {
  const _ScheduledMessagesSheet({required this.account, required this.chatId});

  final TdAccount account;
  final int chatId;

  @override
  State<_ScheduledMessagesSheet> createState() =>
      _ScheduledMessagesSheetState();
}

class _ScheduledMessagesSheetState extends State<_ScheduledMessagesSheet> {
  List<TgMessage> _items = const <TgMessage>[];
  bool _loading = true;
  String? _error;
  final Set<int> _cancelling = <int>{};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final list = await widget.account.scheduledMessages(widget.chatId);
      if (!mounted) return;
      setState(() {
        _items = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _cancel(TgMessage m) async {
    if (_cancelling.contains(m.id)) return;
    unawaited(TouchFeedback.heavy());
    setState(() => _cancelling.add(m.id));
    try {
      await widget.account.deleteScheduledMessage(widget.chatId, m.id);
      if (!mounted) return;
      setState(() {
        _items = _items.where((x) => x.id != m.id).toList(growable: false);
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已取消定时消息')));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '取消定时消息失败：${e.toString().replaceFirst('Exception: ', '')}',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _cancelling.remove(m.id));
    }
  }

  String _whenLabel(int unixSeconds) {
    if (unixSeconds <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(unixSeconds * 1000);
    return '${d.year}年${d.month}月${d.day}日 ${formatTimeHm(unixSeconds)}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 6, 6),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '定时消息',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '到点由 Telegram 发送，当前仅支持文字消息',
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '刷新',
                  onPressed: _loading ? null : _load,
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                ),
              ],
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
          width: 22,
          height: 22,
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
              Icon(Icons.cloud_off_rounded, size: 36, color: scheme.error),
              const SizedBox(height: 10),
              Text(
                '读取定时消息失败：$_error',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 12),
              FilledButton.tonal(onPressed: _load, child: const Text('重试')),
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
                Icons.schedule_send_outlined,
                size: 40,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 10),
              Text(
                '没有待发送的定时消息',
                style: TextStyle(fontSize: 14, color: scheme.onSurface),
              ),
              const SizedBox(height: 6),
              Text(
                '在输入框写好文字后，点附件菜单里的「定时发送」',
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
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      itemCount: _items.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final m = _items[index];
        final busy = _cancelling.contains(m.id);
        return Container(
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(14),
          ),
          padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
          child: Row(
            children: [
              Icon(Icons.schedule_rounded, size: 20, color: scheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      m.text.trim().isEmpty ? '[非文字消息]' : m.text.trim(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13.5, color: scheme.onSurface),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      _whenLabel(m.date),
                      style: TextStyle(
                        fontSize: 11.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '取消定时消息',
                onPressed: busy ? null : () => _cancel(m),
                icon: busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.close_rounded, size: 19),
              ),
            ],
          ),
        );
      },
    );
  }
}
