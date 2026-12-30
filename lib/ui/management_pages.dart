import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/fcm_bridge.dart';
import '../core/media_player.dart';
import '../core/message_playback.dart';
import '../core/models.dart';
import '../core/storage_stats.dart';
import '../core/td_account.dart';
import 'chat_view.dart' show openVideoWithSystem, openWithSystem;
import 'media_player_page.dart';
import 'settings_widgets.dart';
import 'touch_feedback.dart';

String _formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024)
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

String _sizeOfFile(String path) {
  if (path.isEmpty) return '';
  try {
    final f = File(path);
    if (!f.existsSync()) return '';
    return _formatBytes(f.lengthSync());
  } catch (_) {
    return '';
  }
}

String _mediaName(TgMessage m, String kind) {
  if (kind == 'video') {
    final name = m.videoName.trim();
    if (name.isNotEmpty) return name;
    final cap = m.caption.trim();
    return cap.isNotEmpty ? cap : '未命名视频';
  }
  if (kind == 'doc') {
    final name = m.docName.trim();
    return name.isNotEmpty ? name : '未命名文件';
  }
  if (kind == 'audio') {
    final performer = m.audioPerformer.trim();
    return performer.isEmpty ? m.audioLabel : '${m.audioLabel} · $performer';
  }
  return '语音消息';
}

class _DownloadItem {
  _DownloadItem({required this.message, required this.kind});

  final TgMessage message;
  final String kind;

  String get name => _mediaName(message, kind);
  String path(TdAccount acc) => acc.localPathOf(message, kind);
  bool busy(TdAccount acc) => acc.isDownloadingKind(message, kind);
  bool get done {
    final p = message.kindPath(kind);
    return p.isNotEmpty && File(p).existsSync();
  }

  int get total {
    if (kind == 'video') {
      return message.videoTotalBytes > 0
          ? message.videoTotalBytes
          : message.videoSize;
    }
    if (kind == 'doc') return message.docSize;
    return message.voiceDuration > 0 ? 0 : 0;
  }

  int get got {
    if (kind == 'video') return message.videoDownloadedBytes;
    return 0;
  }
}

extension on TgMessage {
  String kindPath(String kind) {
    switch (kind) {
      case 'video':
        return videoPath;
      case 'doc':
        return docPath;
      case 'voice':
        return voicePath;
      case 'audio':
        return audioPath;
      default:
        return '';
    }
  }
}

/// 下载管理：展示当前会话缓存里正在下载与已下载完成的视频、文件、语音，
/// 支持打开、单个删除以及一键清空本地媒体缓存。
class DownloadManagerPage extends StatefulWidget {
  const DownloadManagerPage({
    super.key,
    required this.state,
    required this.account,
  });

  final AppState state;
  final TdAccount account;

  @override
  State<DownloadManagerPage> createState() => _DownloadManagerPageState();
}

class _DownloadManagerPageState extends State<DownloadManagerPage> {
  bool _clearing = false;

  List<_DownloadItem> _buildItems() {
    final acc = widget.account;
    final items = <_DownloadItem>[];
    for (final m in acc.allCachedMessages) {
      if (m.isVideo ||
          m.videoPath.isNotEmpty ||
          m.videoLoading ||
          m.videoError != null) {
        items.add(_DownloadItem(message: m, kind: 'video'));
      }
      if (m.isDocument ||
          m.docPath.isNotEmpty ||
          m.docLoading ||
          m.docError != null) {
        items.add(_DownloadItem(message: m, kind: 'doc'));
      }
      if (m.isVoice ||
          m.voicePath.isNotEmpty ||
          m.voiceLoading ||
          m.voiceError != null) {
        items.add(_DownloadItem(message: m, kind: 'voice'));
      }
      if (m.isAudio ||
          m.audioPath.isNotEmpty ||
          m.audioLoading ||
          m.audioError != null) {
        items.add(_DownloadItem(message: m, kind: 'audio'));
      }
    }
    return items;
  }

  Future<void> _open(_DownloadItem item) async {
    final path = item.path(widget.account);
    if (path.isEmpty || !File(path).existsSync()) return;
    if (item.kind == 'video') {
      openVideoWithSystem(path);
      return;
    }
    if (item.kind == 'audio' || item.kind == 'voice') {
      final track = item.kind == 'voice'
          ? voicePlaybackTrack(
              widget.account,
              item.message,
              extraSubtitle: '下载管理',
            )
          : audioPlaybackTrack(
              widget.account,
              item.message,
              extraSubtitle: '下载管理',
            );
      unawaited(MediaPlayerController.instance.openQueue([track]));
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const MediaPlayerPage()),
      );
      return;
    }
    openWithSystem(path);
  }

  Future<void> _delete(_DownloadItem item) async {
    final freed = await widget.account.deleteLocalMedia(
      item.message,
      item.kind,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '已删除 ${item.name}${freed > 0 ? ' · 释放 ${_formatBytes(freed)}' : ''}',
        ),
      ),
    );
  }

  Future<void> _clearAll() async {
    if (_clearing) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空本地媒体缓存'),
        content: const Text('将删除已下载的视频、文件、语音和音频文件，聊天记录不受影响。再次打开时需要重新下载。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _clearing = true);
    final freed = await widget.account.clearAllLocalMedia();
    if (!mounted) return;
    setState(() => _clearing = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已清空本地媒体缓存 · 释放 ${_formatBytes(freed)}')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: widget.account,
      builder: (context, _) {
        final items = _buildItems();
        final active = items
            .where(
              (it) =>
                  it.busy(widget.account) ||
                  (!it.done && it.message.kindError(it.kind) == null),
            )
            .toList();
        final done = items.where((it) => it.done).toList();
        final failed = items
            .where((it) => !it.busy(widget.account) && !it.done)
            .toList();
        final totalDone = done.fold<int>(
          0,
          (sum, it) => sum + _fileSize(it.path(widget.account)),
        );
        return Scaffold(
          appBar: AppBar(
            title: const Text('下载管理'),
            actions: [
              IconButton(
                tooltip: '清空本地媒体缓存',
                onPressed: _clearing ? null : _clearAll,
                icon: const Icon(Icons.delete_sweep_outlined),
              ),
            ],
          ),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                children: [
                  SettingsGroupCard(
                    title: '本地媒体概览',
                    children: [
                      SettingsRow(
                        icon: Icons.download_done_rounded,
                        title: '已下载完成',
                        trailingText:
                            '${done.length} 个 · ${_formatBytes(totalDone)}',
                      ),
                      SettingsRow(
                        icon: Icons.downloading_rounded,
                        title: '正在下载',
                        trailingText: '${active.length} 个',
                      ),
                      SettingsRow(
                        icon: Icons.error_outline_rounded,
                        title: '下载失败或未完成',
                        trailingText: '${failed.length} 个',
                      ),
                    ],
                  ),
                  if (items.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 48),
                      child: Column(
                        children: [
                          Icon(
                            Icons.download_outlined,
                            size: 44,
                            color: scheme.outline,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            '暂无下载记录',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: scheme.onSurface,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '在会话或网盘里点击视频、文件下载后会显示在这里',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 14,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (active.isNotEmpty)
                    SettingsGroupCard(
                      title: '正在下载 · ${active.length}',
                      children: [for (final it in active) _tile(it, scheme)],
                    ),
                  if (failed.isNotEmpty)
                    SettingsGroupCard(
                      title: '失败或未完成 · ${failed.length}',
                      children: [for (final it in failed) _tile(it, scheme)],
                    ),
                  if (done.isNotEmpty)
                    SettingsGroupCard(
                      title: '已下载完成 · ${done.length}',
                      children: [for (final it in done) _tile(it, scheme)],
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  int _fileSize(String path) {
    if (path.isEmpty) return 0;
    try {
      final f = File(path);
      return f.existsSync() ? f.lengthSync() : 0;
    } catch (_) {
      return 0;
    }
  }

  Widget _tile(_DownloadItem item, ColorScheme scheme) {
    final acc = widget.account;
    final busy = item.busy(acc);
    final path = item.path(acc);
    final done = path.isNotEmpty && File(path).existsSync();
    final total = item.total;
    final got = item.got;
    final progress = total > 0 && got > 0
        ? (got / total).clamp(0.0, 1.0)
        : null;
    final icon = item.kind == 'video'
        ? Icons.movie_outlined
        : item.kind == 'doc'
        ? Icons.insert_drive_file_outlined
        : item.kind == 'audio'
        ? Icons.music_note_rounded
        : Icons.mic_none_rounded;
    final err = item.message.kindError(item.kind);
    final subtitle = done
        ? '已下载 · ${_sizeOfFile(path)}'
        : err != null
        ? '失败：$err'
        : busy
        ? progress != null
              ? '正在下载 ${(progress * 100).round()}%${total > 0 ? ' · ${_formatBytes(total)}' : ''}'
              : '正在下载…'
        : '未下载';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: Row(
        children: [
          SettingsIconBox(icon),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    color: err != null ? scheme.error : scheme.onSurfaceVariant,
                  ),
                ),
                if (busy)
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 3,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (done) ...[
            IconButton(
              tooltip: '打开',
              onPressed: () => _open(item),
              icon: Icon(
                Icons.open_in_new_rounded,
                size: 19,
                color: scheme.primary,
              ),
            ),
            IconButton(
              tooltip: '删除本地文件',
              onPressed: () => _delete(item),
              icon: Icon(
                Icons.delete_outline_rounded,
                size: 19,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

extension on TgMessage {
  String? kindError(String kind) {
    switch (kind) {
      case 'video':
        return videoError;
      case 'doc':
        return docError;
      case 'voice':
        return voiceError;
      case 'audio':
        return audioError;
      default:
        return null;
    }
  }
}

class _StorageScan {
  _StorageScan({
    required this.totalBytes,
    required this.topDirs,
    required this.videoBytes,
    required this.docBytes,
    required this.voiceBytes,
    required this.audioBytes,
    required this.imageBytes,
  });

  final int totalBytes;
  final List<MapEntry<String, int>> topDirs;
  final int videoBytes;
  final int docBytes;
  final int voiceBytes;
  final int audioBytes;
  final int imageBytes;
}

/// 存储空间管理：统计应用数据目录与已下载媒体占用，支持清理本地媒体缓存。
class StorageManagerPage extends StatefulWidget {
  const StorageManagerPage({
    super.key,
    required this.state,
    required this.account,
  });

  final AppState state;
  final TdAccount account;

  @override
  State<StorageManagerPage> createState() => _StorageManagerPageState();
}

class _StorageManagerPageState extends State<StorageManagerPage> {
  bool _scanning = true;
  bool _clearing = false;
  _StorageScan? _scan;

  @override
  void initState() {
    super.initState();
    _scanNow();
  }

  Future<_StorageScan> _performScan() async {
    final root = widget.state.dataDir;
    var total = 0;
    final dirSizes = <String, int>{};
    try {
      final dir = Directory(root);
      if (await dir.exists()) {
        await for (final entity in dir.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is! File) continue;
          try {
            final len = await entity.length();
            total += len;
            final key = topLevelDirName(root, entity.path);
            dirSizes[key] = (dirSizes[key] ?? 0) + len;
          } catch (_) {}
        }
      }
    } catch (_) {}
    final media = await widget.account.loadMediaStorageStats();
    final dirs = dirSizes.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return _StorageScan(
      totalBytes: total,
      topDirs: dirs.take(8).toList(),
      videoBytes: media.videoBytes,
      docBytes: media.docBytes,
      voiceBytes: media.voiceBytes,
      audioBytes: media.audioBytes,
      imageBytes: media.imageBytes,
    );
  }

  Future<void> _scanNow() async {
    setState(() => _scanning = true);
    final result = await _performScan();
    if (!mounted) return;
    setState(() {
      _scan = result;
      _scanning = false;
    });
  }

  Future<void> _clearMedia() async {
    if (_clearing) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清理本地媒体缓存'),
        content: const Text('将删除已下载的视频、文件、语音和音频文件，聊天记录和账号登录状态不受影响。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清理'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _clearing = true);
    final freed = await widget.account.clearAllLocalMedia();
    if (!mounted) return;
    setState(() => _clearing = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已清理本地媒体缓存 · 释放 ${_formatBytes(freed)}')),
    );
    await _scanNow();
  }

  @override
  Widget build(BuildContext context) {
    final scan = _scan;
    return Scaffold(
      appBar: AppBar(
        title: const Text('存储空间管理'),
        actions: [
          IconButton(
            tooltip: '重新扫描',
            onPressed: _scanning ? null : _scanNow,
            icon: _scanning
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              SettingsGroupCard(
                title: '应用数据',
                children: [
                  SettingsRow(
                    icon: Icons.storage_rounded,
                    title: '数据目录占用',
                    trailingText: _scanning
                        ? '正在扫描…'
                        : _formatBytes(scan?.totalBytes ?? 0),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 4, 8, 10),
                    child: SelectableText(
                      widget.state.dataDir,
                      style: const TextStyle(fontSize: 14, height: 1.4),
                    ),
                  ),
                ],
              ),
              SettingsGroupCard(
                title: '已下载媒体',
                children: [
                  SettingsRow(
                    icon: Icons.movie_outlined,
                    title: '视频',
                    trailingText: _formatBytes(scan?.videoBytes ?? 0),
                  ),
                  SettingsRow(
                    icon: Icons.insert_drive_file_outlined,
                    title: '文件',
                    trailingText: _formatBytes(scan?.docBytes ?? 0),
                  ),
                  SettingsRow(
                    icon: Icons.mic_none_rounded,
                    title: '语音',
                    trailingText: _formatBytes(scan?.voiceBytes ?? 0),
                  ),
                  SettingsRow(
                    icon: Icons.music_note_rounded,
                    title: '音频',
                    trailingText: _formatBytes(scan?.audioBytes ?? 0),
                  ),
                  SettingsRow(
                    icon: Icons.image_outlined,
                    title: '图片、贴纸与缩略图',
                    trailingText: _formatBytes(scan?.imageBytes ?? 0),
                  ),
                  SettingsRow(
                    icon: Icons.cleaning_services_rounded,
                    title: '清理本地媒体缓存',
                    trailing: _clearing
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : null,
                    showChevron: !_clearing,
                    enabled: !_clearing,
                    onTap: _clearMedia,
                  ),
                ],
              ),
              if (!_scanning && scan != null && scan.topDirs.isNotEmpty)
                SettingsGroupCard(
                  title: '数据目录明细',
                  children: [
                    for (final entry in scan.topDirs)
                      SettingsRow(
                        icon: _dirIcon(entry.key),
                        title: entry.key,
                        trailingText: _formatBytes(entry.value),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  IconData _dirIcon(String name) {
    final lower = name.toLowerCase();
    if (lower.contains('td') || lower.contains('db') || lower.endsWith('.db')) {
      return Icons.storage_rounded;
    }
    if (lower.contains('download') || lower.contains('file'))
      return Icons.folder_outlined;
    if (lower.contains('demo')) return Icons.collections_outlined;
    if (lower.contains('log')) return Icons.article_outlined;
    return Icons.folder_open_rounded;
  }
}

/// 通知管理：保存消息通知偏好，并在 Android 上接入 FCM 推送注册与通知权限。
class NotificationSettingsPage extends StatefulWidget {
  const NotificationSettingsPage({
    super.key,
    required this.state,
    this.account,
  });

  final AppState state;
  final TdAccount? account;

  @override
  State<NotificationSettingsPage> createState() =>
      _NotificationSettingsPageState();
}

class _NotificationSettingsPageState extends State<NotificationSettingsPage> {
  FcmStatus _fcm = FcmStatus.unsupported;
  bool _fcmSyncing = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refreshFcm());
  }

  Future<void> _refreshFcm() async {
    if (!Platform.isAndroid) return;
    await FcmBridge.instance.setNotificationsEnabled(
      widget.state.notificationsEnabled,
    );
    var status = await FcmBridge.instance.refreshStatus();
    if (mounted) setState(() => _fcm = status);
    if (widget.state.notificationsEnabled &&
        status.configured &&
        status.permissionGranted) {
      final token = await FcmBridge.instance.fetchToken();
      if (token != null) {
        await widget.account?.registerPushToken(token);
      }
      status = await FcmBridge.instance.refreshStatus();
      if (mounted) setState(() => _fcm = status);
    }
  }

  Future<void> _syncFcm({bool requestPermission = false}) async {
    if (!Platform.isAndroid || _fcmSyncing) return;
    setState(() => _fcmSyncing = true);
    try {
      await FcmBridge.instance.setNotificationsEnabled(
        widget.state.notificationsEnabled,
      );
      var status = await FcmBridge.instance.refreshStatus();
      if (!status.configured) {
        if (mounted) setState(() => _fcm = status);
        return;
      }
      if (widget.state.notificationsEnabled &&
          (requestPermission || !status.permissionGranted)) {
        await FcmBridge.instance.requestPermission();
        status = await FcmBridge.instance.refreshStatus();
      }
      if (status.configured &&
          status.permissionGranted &&
          widget.state.notificationsEnabled) {
        final token = await FcmBridge.instance.fetchToken();
        if (token != null) {
          await widget.account?.registerPushToken(token);
        }
      }
      status = await FcmBridge.instance.refreshStatus();
      if (mounted) setState(() => _fcm = status);
    } finally {
      if (mounted) setState(() => _fcmSyncing = false);
    }
  }

  void _showFcmHint(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _showImportFcmDialog() async {
    final ctrl = TextEditingController();
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('导入 Firebase 配置'),
        content: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '在 Firebase 控制台为 Android 应用 im.rinagi.telegram_client 下载 google-services.json，把完整 JSON 粘贴到下面。还需在 my.telegram.org 为当前 api_id 上传 Firebase 服务账号密钥，Telegram 才会下发 FCM 推送。',
                style: TextStyle(fontSize: 13, height: 1.45),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                minLines: 5,
                maxLines: 9,
                style: const TextStyle(fontSize: 12),
                decoration: const InputDecoration(
                  hintText: '{ "project_info": ... }',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('导入'),
          ),
        ],
      ),
    );
    if (accepted != true) {
      ctrl.dispose();
      return;
    }
    final json = ctrl.text.trim();
    ctrl.dispose();
    final ok = await FcmBridge.instance.importGoogleServices(json);
    if (!mounted) return;
    if (!ok) {
      _showFcmHint('配置无效：请确认粘贴的是完整 google-services.json，且包含包名 im.rinagi.telegram_client');
      return;
    }
    await _syncFcm(requestPermission: true);
    if (!mounted) return;
    _showFcmHint('Firebase 配置已导入，正在注册推送令牌');
  }

  String _fcmStatusLabel(bool enabled) {
    if (!_fcm.supported) return '仅 Android';
    if (!_fcm.configured) return '等待 Firebase 配置';
    if (!enabled) return '已关闭';
    if (!_fcm.permissionGranted) return '需要通知权限';
    final err = widget.account?.pushRegistrationError;
    if (err != null && err.trim().isNotEmpty) return '注册失败 · 点按重试';
    if (_fcmSyncing) return '正在同步…';
    return '已连接';
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final listenable = widget.account == null
        ? state
        : Listenable.merge([state, widget.account!]);
    return AnimatedBuilder(
      animation: listenable,
      builder: (context, _) {
        final enabled = state.notificationsEnabled;
        return Scaffold(
          appBar: AppBar(title: const Text('通知管理')),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                children: [
                  if (Platform.isWindows || Platform.isLinux)
                    SettingsGroupCard(
                      title: '桌面端',
                      children: [
                        SettingsRow(
                          icon: Icons.minimize_rounded,
                          title: '关闭窗口后驻留托盘',
                          subtitle: Platform.isWindows
                              ? '关闭主窗口后继续在后台接收消息，可从托盘恢复或退出'
                              : '桌面环境提供系统托盘时生效，可从托盘恢复或退出',
                          trailing: Switch(
                            value: state.desktopCloseToTray,
                            onChanged: TouchFeedback.onChanged(
                              (v) => state.setDesktopCloseToTray(v),
                            ),
                          ),
                        ),
                      ],
                    ),
                  if (Platform.isAndroid)
                    SettingsGroupCard(
                      title: 'FCM 离线推送',
                      children: [
                        SettingsRow(
                          icon: _fcm.ready
                              ? Icons.cloud_done_rounded
                              : Icons.cloud_outlined,
                          title: 'FCM 推送',
                          trailingText: _fcmStatusLabel(enabled),
                          showChevron: true,
                          onTap: () {
                            if (!_fcm.configured) {
                              unawaited(_showImportFcmDialog());
                              return;
                            }
                            unawaited(_syncFcm(requestPermission: true));
                          },
                        ),
                      ],
                    ),
                  SettingsGroupCard(
                    title: '消息通知',
                    children: [
                      SettingsRow(
                        icon: Icons.notifications_rounded,
                        title: '接收消息通知',
                        trailing: Switch(
                          value: enabled,
                          onChanged: TouchFeedback.onChanged((v) async {
                            state.setBoolSetting('notifications_enabled', v);
                            await FcmBridge.instance.setNotificationsEnabled(v);
                            if (!mounted) return;
                            if (v) {
                              unawaited(_syncFcm(requestPermission: true));
                            } else {
                              final next = await FcmBridge.instance
                                  .refreshStatus();
                              if (mounted) setState(() => _fcm = next);
                            }
                          }),
                        ),
                      ),
                    ],
                  ),
                  SettingsGroupCard(
                    title: '通知类型',
                    children: [
                      SettingsRow(
                        icon: Icons.person_rounded,
                        title: '私聊',
                        trailing: Switch(
                          value: enabled && state.notifyPrivate,
                          onChanged: enabled
                              ? TouchFeedback.onChanged(
                                  (v) =>
                                      state.setBoolSetting('notify_private', v),
                                )
                              : null,
                        ),
                      ),
                      SettingsRow(
                        icon: Icons.groups_rounded,
                        title: '群组',
                        trailing: Switch(
                          value: enabled && state.notifyGroups,
                          onChanged: enabled
                              ? TouchFeedback.onChanged(
                                  (v) =>
                                      state.setBoolSetting('notify_groups', v),
                                )
                              : null,
                        ),
                      ),
                      SettingsRow(
                        icon: Icons.campaign_rounded,
                        title: '频道',
                        trailing: Switch(
                          value: enabled && state.notifyChannels,
                          onChanged: enabled
                              ? TouchFeedback.onChanged(
                                  (v) => state.setBoolSetting(
                                    'notify_channels',
                                    v,
                                  ),
                                )
                              : null,
                        ),
                      ),
                    ],
                  ),
                  SettingsGroupCard(
                    title: '提醒方式',
                    children: [
                      SettingsRow(
                        icon: Icons.preview_rounded,
                        title: '显示消息预览',
                        trailing: Switch(
                          value: enabled && state.notifyPreview,
                          onChanged: enabled
                              ? TouchFeedback.onChanged(
                                  (v) =>
                                      state.setBoolSetting('notify_preview', v),
                                )
                              : null,
                        ),
                      ),
                      SettingsRow(
                        icon: Icons.volume_up_rounded,
                        title: '提示音',
                        trailing: Switch(
                          value: enabled && state.notifySound,
                          onChanged: enabled
                              ? TouchFeedback.onChanged(
                                  (v) =>
                                      state.setBoolSetting('notify_sound', v),
                                )
                              : null,
                        ),
                      ),
                      SettingsRow(
                        icon: Icons.vibration_rounded,
                        title: '震动',
                        trailing: Switch(
                          value: enabled && state.notifyVibrate,
                          onChanged: enabled
                              ? TouchFeedback.onChanged(
                                  (v) =>
                                      state.setBoolSetting('notify_vibrate', v),
                                )
                              : null,
                        ),
                      ),
                    ],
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

/// 自动删除消息：读写 TDLib 的「新会话默认自动删除时间」，现有会话保持不变。
class AutoDeleteSettingsPage extends StatefulWidget {
  const AutoDeleteSettingsPage({
    super.key,
    required this.state,
    required this.account,
  });

  final AppState state;
  final TdAccount account;

  @override
  State<AutoDeleteSettingsPage> createState() => _AutoDeleteSettingsPageState();
}

class _AutoDeleteSettingsPageState extends State<AutoDeleteSettingsPage> {
  static const _options = <(int, String)>[
    (0, '关闭'),
    (86400, '1 天'),
    (7 * 86400, '7 天'),
    (30 * 86400, '30 天'),
    (90 * 86400, '90 天'),
    (180 * 86400, '180 天'),
    (365 * 86400, '365 天'),
  ];

  bool _loading = true;
  bool _saving = false;
  int _seconds = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final seconds = await widget.account.fetchDefaultAutoDeleteSeconds();
      if (!mounted) return;
      setState(() {
        _seconds = seconds.clamp(0, 365 * 86400);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _seconds =
            int.tryParse(widget.state.config['auto_delete_seconds'] ?? '0') ??
            0;
        _loading = false;
      });
    }
  }

  Future<void> _select(int seconds) async {
    if (_saving || seconds == _seconds) return;
    setState(() => _saving = true);
    try {
      await widget.account.setDefaultAutoDeleteSeconds(seconds);
      widget.state.setSetting('auto_delete_seconds', '$seconds');
      if (!mounted) return;
      setState(() {
        _seconds = seconds;
        _saving = false;
        _error = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            seconds == 0
                ? '已关闭新会话默认自动删除'
                : '新会话默认 ${seconds ~/ 86400} 天后自动删除消息',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('设置失败：$_error')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('自动删除消息')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              SettingsGroupCard(
                title: '新会话默认自动删除时间',
                children: [
                  if (_loading)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 28),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else
                    for (final option in _options)
                      SettingsRow(
                        icon: option.$1 == 0
                            ? Icons.timer_off_outlined
                            : Icons.timer_outlined,
                        title: option.$2,
                        trailing: _seconds == option.$1
                            ? Icon(
                                Icons.check_circle_rounded,
                                size: 20,
                                color: scheme.primary,
                              )
                            : const SizedBox(width: 20, height: 20),
                        enabled: !_saving,
                        onTap: () => _select(option.$1),
                      ),
                ],
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 10),
                  child: Text(
                    '读取或同步失败：$_error',
                    style: TextStyle(fontSize: 14, color: scheme.error),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
