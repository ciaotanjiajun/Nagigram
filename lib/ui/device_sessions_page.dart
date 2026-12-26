import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/app_version.dart';
import '../core/device_identity.dart';
import '../core/qr_scanner.dart';
import '../core/td_account.dart';

class DeviceSessionsPage extends StatefulWidget {
  const DeviceSessionsPage({
    super.key,
    required this.state,
    required this.account,
    this.autoScan = false,
  });

  final AppState state;
  final TdAccount account;
  final bool autoScan;

  @override
  State<DeviceSessionsPage> createState() => _DeviceSessionsPageState();
}

class _DeviceSessionsPageState extends State<DeviceSessionsPage> {
  bool _loading = true;
  bool _linking = false;
  String? _error;
  List<Map<String, dynamic>> _sessions = const [];
  ClientIdentity? _identity;
  bool _autoScanDone = false;

  @override
  void initState() {
    super.initState();
    _loadIdentity();
    _loadSessions();
    if (widget.autoScan) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _autoScanDone) return;
        _autoScanDone = true;
        _linkDesktop();
      });
    }
  }

  Future<void> _loadIdentity() async {
    final identity = await DeviceIdentity.load();
    if (!mounted) return;
    setState(() => _identity = identity);
  }

  Future<void> _loadSessions() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (widget.account.demo) {
        if (mounted) {
          setState(() {
            _sessions = [
              {
                'id': 0,
                'is_current': true,
                'device_model': '演示设备',
                'platform': 'demo',
                'system_version': 'Demo',
                'application_name': 'Nagigram',
                'application_version': AppVersion.full,
                'location': '本地演示',
                'ip_address': '127.0.0.1',
                'last_active_date': DateTime.now().millisecondsSinceEpoch ~/ 1000,
              }
            ];
            _loading = false;
          });
        }
        return;
      }
      final res = await widget.account.invoke('getActiveSessions', null, const Duration(seconds: 20));
      final raw = res['sessions'];
      final list = <Map<String, dynamic>>[];
      if (raw is List) {
        for (final item in raw) {
          if (item is Map) list.add(Map<String, dynamic>.from(item));
        }
      }
      if (!mounted) return;
      setState(() {
        _sessions = list;
        _loading = false;
        _error = res['@type'] == 'error' ? (res['message']?.toString() ?? '读取设备列表失败') : null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _clean(e);
      });
    }
  }

  String _clean(Object e) {
    var s = e.toString();
    if (s.startsWith('Exception: ')) s = s.substring('Exception: '.length);
    return s;
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<String?> _askLink() async {
    final ctrl = TextEditingController();
    final link = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('关联桌面设备'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              QrScanner.cameraSupported
                  ? '将桌面端 Telegram 的登录二维码对准摄像头，或直接粘贴二维码里的链接。'
                  : '当前系统不调用摄像头扫码。请在桌面端 Telegram 打开「设置 → 设备 → 关联桌面设备」显示二维码，用手机扫描后复制二维码链接粘贴到这里。',
              style: const TextStyle(fontSize: 13, height: 1.5),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: !QrScanner.cameraSupported,
              decoration: const InputDecoration(
                labelText: '二维码链接',
                hintText: 'tg://login?token=...',
                prefixIcon: Icon(Icons.link_rounded),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('关联'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return link;
  }

  Future<void> _linkDesktop({bool manual = false}) async {
    if (_linking) return;
    String? link;
    if (QrScanner.cameraSupported && !manual) {
      link = await QrScanner.scan();
      if (!mounted || link == null) return;
    } else {
      link = await _askLink();
    }
    if (link == null || link.trim().isEmpty || !mounted) return;
    var normalized = link.trim();
    if (!normalized.startsWith('tg://') && !normalized.startsWith('https://t.me/login')) {
      _snack('这不是有效的 Telegram 登录二维码链接');
      return;
    }
    setState(() => _linking = true);
    try {
      await widget.account.invokeChecked(
        'confirmQrCodeAuthentication',
        {'link': normalized},
        const Duration(seconds: 25),
      );
      if (!mounted) return;
      _snack('已确认关联桌面设备');
      await _loadSessions();
    } catch (e) {
      if (mounted) _snack('关联失败：${_clean(e)}');
    } finally {
      if (mounted) setState(() => _linking = false);
    }
  }

  Future<void> _terminateSession(Map<String, dynamic> session) async {
    final id = _asInt(session['id']);
    if (id == 0) return;
    final name = _deviceTitle(session);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出该设备'),
        content: Text('确定让「$name」退出登录吗？该设备上的 Telegram 会话会立即失效。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('退出登录')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await widget.account.invokeChecked('terminateSession', {'session_id': id}, const Duration(seconds: 20));
      _snack('已退出该设备');
      await _loadSessions();
    } catch (e) {
      _snack('操作失败：${_clean(e)}');
    }
  }

  Future<void> _terminateOthers() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出其他所有设备'),
        content: const Text('除当前设备外，账号在其他设备上的登录会话都会立即失效。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('全部退出')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await widget.account.invokeChecked('terminateAllOtherSessions', null, const Duration(seconds: 20));
      _snack('已退出其他所有设备');
      await _loadSessions();
    } catch (e) {
      _snack('操作失败：${_clean(e)}');
    }
  }

  int _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value) ?? 0;
    // TDLib int64 可能被 Rust 序列化为字符串或数字
    return 0;
  }

  String _deviceTitle(Map<String, dynamic> s) {
    if (s['is_current'] == true) {
      final id = _identity;
      if (id != null && id.deviceModel.isNotEmpty) return id.deviceModel;
    }
    final model = (s['device_model'] ?? '').toString().trim();
    if (model.isNotEmpty) return model;
    final platform = (s['platform'] ?? '').toString().trim();
    if (platform.isNotEmpty) return platform;
    final app = (s['application_name'] ?? '').toString().trim();
    return app.isNotEmpty ? app : '未知设备';
  }

  String _deviceSubtitle(Map<String, dynamic> s) {
    final current = s['is_current'] == true;
    final id = _identity;
    final appFallback = current && id != null ? 'Nagigram ${id.applicationVersion}' : '';
    final appName = (s['application_name'] ?? '').toString().trim();
    final appVersion = (s['application_version'] ?? '').toString().trim();
    final shownApp = current && appFallback.isNotEmpty ? appFallback : [appName, appVersion].where((e) => e.isNotEmpty).join(' ');
    final system = current && id != null && id.systemVersion.isNotEmpty
        ? id.systemVersion
        : [(s['platform'] ?? '').toString().trim(), (s['system_version'] ?? '').toString().trim()].where((e) => e.isNotEmpty).join(' ');
    return [shownApp, system].where((e) => e.isNotEmpty).join(' · ');
  }

  String _deviceMeta(Map<String, dynamic> s) {
    final parts = <String>[];
    final location = (s['location'] ?? '').toString().trim();
    final country = (s['country'] ?? '').toString().trim();
    final region = (s['region'] ?? '').toString().trim();
    if (location.isNotEmpty) {
      parts.add(location);
    } else if (country.isNotEmpty) {
      parts.add([country, region].where((e) => e.isNotEmpty).join(' '));
    }
    final ip = (s['ip_address'] ?? s['ip'] ?? '').toString().trim();
    if (ip.isNotEmpty) parts.add(ip);
    final last = _asInt(s['last_active_date']);
    if (last > 0) parts.add(_relativeTime(last));
    return parts.isEmpty ? '活跃时间未知' : parts.join(' · ');
  }

  String _relativeTime(int ts) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final diff = now - ts;
    if (diff <= 60) return '刚才';
    if (diff < 3600) return '${diff ~/ 60} 分钟前';
    if (diff < 86400) return '${diff ~/ 3600} 小时前';
    if (diff < 86400 * 30) return '${diff ~/ 86400} 天前';
    final d = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  String _connectLabel(String s) {
    switch (s) {
      case 'connectionStateReady':
        return '在线';
      case 'connectionStateConnecting':
        return '连接中';
      case 'connectionStateUpdating':
        return '同步中';
      case 'connectionStateWaitingForNetwork':
        return '等待网络';
      case 'connectionStateConnectingToProxy':
        return '连接代理中';
      default:
        return '离线';
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final acc = widget.account;
    final current = _sessions.where((s) => s['is_current'] == true).firstOrNull;
    final others = _sessions.where((s) => s['is_current'] != true).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('设备管理')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: RefreshIndicator(
            onRefresh: _loadSessions,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
              children: [
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.45)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              color: scheme.secondaryContainer,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(Icons.smartphone_rounded, color: scheme.onSecondaryContainer),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text('此设备', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Colors.grey)),
                                const SizedBox(height: 2),
                                Text(
                                  _identity?.deviceModel ?? '当前设备',
                                  style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  [
                                    'Nagigram ${AppVersion.full}',
                                    _identity?.systemVersion ?? '',
                                    _connectLabel(acc.connectionState),
                                  ].where((e) => e.isNotEmpty).join(' · '),
                                  style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      FilledButton.tonalIcon(
                        onPressed: _linking ? null : () => _linkDesktop(),
                        icon: _linking
                            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.qr_code_scanner_rounded, size: 19),
                        label: Text(QrScanner.cameraSupported ? '扫码关联桌面设备' : '粘贴链接关联桌面设备'),
                      ),
                      if (QrScanner.cameraSupported)
                        TextButton(
                          onPressed: _linking ? null : () => _linkDesktop(manual: true),
                          child: const Text('无法扫码 · 粘贴二维码链接'),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    const Expanded(
                      child: Text('活跃会话', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
                    ),
                    IconButton(
                      tooltip: '刷新',
                      onPressed: _loading ? null : _loadSessions,
                      icon: _loading
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.refresh_rounded, size: 20),
                    ),
                  ],
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text('读取会话失败：$_error', style: TextStyle(fontSize: 13, color: scheme.error)),
                  ),
                if (_loading && _sessions.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 28),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (_sessions.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: Text(
                      _error == null ? '暂无活跃会话' : '无法获取活跃会话',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
                    ),
                  )
                else ...[
                  if (current != null) _sessionCard(context, current, current: true),
                  for (final s in others) _sessionCard(context, s, current: false),
                  if (others.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: _terminateOthers,
                      style: OutlinedButton.styleFrom(foregroundColor: scheme.error),
                      icon: const Icon(Icons.logout_rounded, size: 18),
                      label: const Text('退出其他所有设备'),
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _sessionCard(BuildContext context, Map<String, dynamic> s, {required bool current}) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: current ? 0.75 : 0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(
              current ? Icons.phone_android_rounded : Icons.devices_other_rounded,
              size: 22,
              color: current ? scheme.primary : scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        _deviceTitle(s),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                      ),
                    ),
                    if (current) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: scheme.secondaryContainer,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '当前设备',
                          style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: scheme.onSecondaryContainer),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  _deviceSubtitle(s),
                  style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 4),
                Text(
                  _deviceMeta(s),
                  style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant.withValues(alpha: 0.8)),
                ),
              ],
            ),
          ),
          if (!current)
            TextButton(
              onPressed: () => _terminateSession(s),
              style: TextButton.styleFrom(foregroundColor: scheme.error, minimumSize: const Size(0, 34)),
              child: const Text('退出', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
            ),
        ],
      ),
    );
  }
}