import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_state.dart';
import '../core/link_text.dart';
import '../core/models.dart';
import '../core/td_account.dart';
import '../core/translator.dart';
import 'language_picker.dart';
import 'link_preview_card.dart';
import 'linkified_text.dart';
import 'photo_preview_page.dart';
import 'translator_labels.dart';
import 'widgets.dart';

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
  });

  final AppState state;
  final TdAccount account;
  final int chatId;

  /// 从 t.me 链接进入时定位并高亮到指定消息。
  final int? focusMessageId;

  /// 窄屏（Android 手机）下从会话页返回会话列表；桌面两栏模式为空。
  final VoidCallback? onBack;

  @override
  State<ChatView> createState() => _ChatViewState();
}

class _ChatViewState extends State<ChatView> {
  final TextEditingController _inputCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  final FocusNode _inputFocus = FocusNode();
  final GlobalKey _focusKey = GlobalKey();
  final Set<int> _autoTried = {};
  final Set<int> _revealedTranslationOriginal = {};
  int _lastCount = -1;
  bool _focusScrolled = false;
  bool _sending = false;

  /// 记住每个会话离开前的滚动位置，站内链接跳转后返回能回到原来的消息页面。
  static final Map<int, double> _scrollMemory = <int, double>{};
  double? _pendingRestoreOffset;

  @override
  void initState() {
    super.initState();
    final focus = widget.focusMessageId;
    if (focus == null || focus <= 0) {
      _pendingRestoreOffset = _scrollMemory[widget.chatId];
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (focus != null && focus > 0) {
        widget.account.openChatAtMessage(widget.chatId, focus);
      } else {
        widget.account.openChat(widget.chatId);
      }
    });
  }

  @override
  void dispose() {
    if (_scrollCtrl.hasClients) {
      _scrollMemory[widget.chatId] = _scrollCtrl.offset;
    }
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  void _scrollToBottom({bool animate = false}) {
    if (!_scrollCtrl.hasClients) return;
    final target = _scrollCtrl.position.maxScrollExtent;
    if (animate) {
      _scrollCtrl.animateTo(
        target,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
      );
    } else {
      _scrollCtrl.jumpTo(target);
    }
  }

  void _afterFrame(List<TgMessage> messages) {
    if (_lastCount != messages.length) {
      final grew = _lastCount >= 0 && messages.length > _lastCount;
      _lastCount = messages.length;
      if (grew && widget.focusMessageId == null) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _scrollToBottom(animate: true),
        );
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
    if (widget.focusMessageId != null && !_focusScrolled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _focusScrolled) return;
        final targetContext = _focusKey.currentContext;
        if (targetContext == null) return;
        _focusScrolled = true;
        Scrollable.ensureVisible(
          targetContext,
          alignment: 0.45,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      });
    }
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
      if (m.isVideo && m.videoThumbFileId > 0 && m.videoThumbPath.isEmpty) {
        unawaited(widget.account.downloadVideoThumb(m));
      }
    }
    if (widget.state.autoTranslate) {
      var started = 0;
      for (final m in messages) {
        if (started >= 2) break;
        if (m.isOutgoing || m.translatableText.isEmpty) continue;
        if (m.translation != null || m.translationLoading) continue;
        if (_autoTried.contains(m.id)) continue;
        if (widget.state.isBlocked(m.text)) continue;
        _autoTried.add(m.id);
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

  Widget _buildBubble(TgMessage m) {
    final chat = widget.account.chats[widget.chatId];
    final showSender = chat?.isGroup == true && !m.isOutgoing;
    return _MessageBubble(
      key: ValueKey(m.id),
      message: m,
      state: widget.state,
      targetLangLabel: '目标语言',
      showSender: showSender,
      senderName: showSender ? widget.account.senderNameOf(m) : '',
      senderAvatarPath: showSender ? widget.account.senderAvatarOf(m) : '',
      translationOnly: widget.state.translationDisplay == 'translation',
      translationRevealedOriginal: _revealedTranslationOriginal.contains(m.id),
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
      onDownloadVideo: () async {
        m.videoError = null;
        final target = await widget.account.prepareVideoPlayback(m);
        if (!mounted) return;
        if (target != null && target.isNotEmpty) {
          openVideoWithSystem(target);
        } else if (m.videoError != null) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('视频加载失败：${m.videoError}')));
        }
      },
      onRetrySticker: () {
        m.stickerError = null;
        widget.account.downloadSticker(m);
      },
    );
  }

  Future<void> _send({String? translatedText}) async {
    final original = _inputCtrl.text;
    final source = (translatedText ?? original).trim();
    if (source.isEmpty || _sending) return;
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
      await widget.account.sendText(widget.chatId, toSend);
    } catch (e) {
      if (mounted) {
        _inputCtrl.text = original;
        _inputCtrl.selection = TextSelection.collapsed(
          offset: _inputCtrl.text.length,
        );
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '发送失败：${e.toString().replaceFirst('Exception: ', '')}',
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
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _afterFrame(messages);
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
          child: Row(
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
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      chat.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: compactLandscape ? 15 : 16,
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
        const Divider(),
        Expanded(
          child: messages.isEmpty
              ? Center(
                  child: Text(
                    '暂无消息，发一条打个招呼吧',
                    style: TextStyle(
                      fontSize: 14,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                )
              : widget.focusMessageId == null
              ? ListView.builder(
                  controller: _scrollCtrl,
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
                  itemCount: messages.length,
                  itemBuilder: (context, i) => _buildBubble(messages[i]),
                )
              : SingleChildScrollView(
                  controller: _scrollCtrl,
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final m in messages)
                        Container(
                          key: m.id == widget.focusMessageId ? _focusKey : null,
                          decoration: m.id == widget.focusMessageId
                              ? BoxDecoration(
                                  color: scheme.secondaryContainer.withValues(
                                    alpha: 0.3,
                                  ),
                                  borderRadius: BorderRadius.circular(14),
                                )
                              : null,
                          child: _buildBubble(m),
                        ),
                    ],
                  ),
                ),
        ),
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
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: _inputCtrl,
                  focusNode: _inputFocus,
                  minLines: 1,
                  maxLines: 4,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _send(),
                  decoration: const InputDecoration(
                    hintText: '输入消息…',
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 13,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: '翻译输入内容',
                onPressed: _sending ? null : _translateDraft,
                icon: const Icon(Icons.translate_rounded, size: 20),
              ),
              const SizedBox(width: 2),
              Tooltip(
                message: widget.state.translateBeforeSend
                    ? '翻译为${TranslatorLabels.labelOf(widget.state.outgoingLang)}后发送'
                    : '发送',
                child: FilledButton(
                  onPressed: _sending ? null : _send,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(52, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                  ),
                  child: _sending
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.send_rounded, size: 20),
                ),
              ),
            ],
          ),
        ),
      ],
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
    this.translationOnly = false,
    this.translationRevealedOriginal = false,
    this.onToggleTranslationOriginal,
    required this.onTranslate,
    required this.onReveal,
    required this.onRetryPhoto,
    required this.onDownloadDocument,
    required this.onDownloadVoice,
    required this.onDownloadVideo,
    required this.onRetrySticker,
  });

  final TgMessage message;
  final AppState state;
  final String targetLangLabel;
  final bool showSender;
  final String senderName;
  final String senderAvatarPath;
  final bool translationOnly;
  final bool translationRevealedOriginal;
  final VoidCallback? onToggleTranslationOriginal;
  final VoidCallback onTranslate;
  final VoidCallback onReveal;
  final VoidCallback onRetryPhoto;
  final VoidCallback onDownloadDocument;
  final VoidCallback onDownloadVoice;
  final VoidCallback onDownloadVideo;
  final VoidCallback onRetrySticker;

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

  void _openExternal(String path) {
    openWithSystem(path);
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
      status = size.isEmpty ? '已下载 · 用系统播放器打开' : '$size · 已下载 · 用系统播放器打开';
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
      child: Row(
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
              onPressed: () => _openExternal(message.voicePath),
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
    );
  }

  Widget _videoView(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = message.isOutgoing
        ? scheme.onPrimaryContainer
        : scheme.onSurface;
    final downloaded =
        message.videoPath.isNotEmpty && File(message.videoPath).existsSync();
    final thumbReady =
        message.videoThumbPath.isNotEmpty &&
        File(message.videoThumbPath).existsSync();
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
    final streaming = Platform.isAndroid;
    final String status;
    if (downloaded) {
      status = '$meta · 已缓存到本地';
    } else if (message.videoError != null) {
      status = '加载失败：${message.videoError}';
    } else if (message.videoLoading) {
      if (percent != null && got > 0) {
        status = streaming
            ? '$meta · 边下边播 · 已缓冲 $percent%'
            : '$meta · 正在下载 $percent%';
      } else {
        status = streaming ? '$meta · 正在缓冲视频…' : '$meta · 正在下载视频…';
      }
    } else {
      status = '$meta · ${streaming ? '点击在线播放' : '点击播放并下载'}';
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
        ? (streaming ? '继续播放' : '下载中…')
        : message.videoError != null
        ? '重试'
        : (streaming ? '在线播放' : '下载');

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
                onPressed: message.videoLoading && !streaming
                    ? null
                    : downloaded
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
    return _photoPlaceholder(
      context,
      Icons.image_outlined,
      '正在下载图片…',
      loading: true,
    );
  }

  Widget _photoPlaceholder(
    BuildContext context,
    IconData icon,
    String label, {
    bool loading = false,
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
          if (loading)
            const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2.4),
            )
          else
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
              Tooltip(
                message: message.stickerEmoji.isEmpty
                    ? '贴纸'
                    : '贴纸 ${message.stickerEmoji}',
                child: _stickerView(context),
              ),
              const SizedBox(height: 2),
              Text(
                formatTimeHm(message.date),
                style: TextStyle(
                  fontSize: 10.5,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return _withSender(
      context,
      ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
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
              if (message.isPhoto) ...[
                _photoView(context),
                if (message.caption.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  _captionBody(context, message.caption, message.captionLinks),
                ],
              ] else if (message.isDocument) ...[
                _documentView(context),
                if (message.caption.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  _captionBody(context, message.caption, message.captionLinks),
                ],
              ] else if (message.isVoice) ...[
                _voiceView(context),
                if (message.caption.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  _captionBody(context, message.caption, message.captionLinks),
                ],
              ] else if (message.isVideo) ...[
                _videoView(context),
                if (message.caption.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  _captionBody(context, message.caption, message.captionLinks),
                ],
              ] else
                _hideOriginal
                    ? _translatedMainText(
                        context,
                        TextStyle(fontSize: 15, height: 1.42, color: fg),
                      )
                    : LinkifiedText(
                        message.text,
                        links: message.textLinks,
                        style: TextStyle(fontSize: 15, height: 1.42, color: fg),
                        chatId: message.chatId,
                      ),
              if (message.hasWebPage && !_bodyMentionsWebPage(message)) ...[
                const SizedBox(height: 8),
                WebPageLinkCard(message: message, foreground: fg),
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
                                translationRevealedOriginal ? '隐藏原文' : '显示原文',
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
                  Text(
                    formatTimeHm(message.date),
                    style: TextStyle(
                      fontSize: 11,
                      color: fg.withValues(alpha: 0.62),
                    ),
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
