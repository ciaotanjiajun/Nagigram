import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/app_version.dart';
import '../core/device_identity.dart';
import '../core/qr_scanner.dart';
import '../core/td_account.dart';
import '../core/update_checker.dart';
import 'touch_feedback.dart';

class DeviceSessionsPage extends StatefulWidget {
  const DeviceSessionsPage({
    super.key,
    required this.state,
    required this.account,
  });

  final AppState state;
  final TdAccount account;

  @override
  State<DeviceSessionsPage> createState() => _DeviceSessionsPageState();
}

class _DeviceSessionsPageState extends State<DeviceSessionsPage> {
  bool _loading = true;
  bool _linking = false;
  bool _savingTtl = false;
  String? _error;
  List<Map<String, dynamic>> _sessions = const [];
  ClientIdentity? _identity;
  int _inactiveTtlDays = 180;

  @override
  void initState() {
    super.initState();
    _loadIdentity();
    _loadSessions();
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
                'device_model': _identity?.deviceModel ?? '演示设备',
                'platform': 'demo',
                'system_version': _identity?.systemVersion ?? 'Demo',
                'application_name': 'Nagigram',
                'application_version': AppVersion.full,
                'location': '本地演示',
                'ip_address': '127.0.0.1',
                'last_active_date':
                    DateTime.now().millisecondsSinceEpoch ~/ 1000,
              },
            ];
            _inactiveTtlDays = 180;
            _loading = false;
          });
        }
        return;
      }
      final res = await widget.account.invoke(
        'getActiveSessions',
        null,
        const Duration(seconds: 20),
      );
      final raw = res['sessions'];
      final list = <Map<String, dynamic>>[];
      if (raw is List) {
        for (final item in raw) {
          if (item is Map) list.add(Map<String, dynamic>.from(item));
        }
      }
      final ttl = _asInt(res['inactive_session_ttl_days']);
      if (!mounted) return;
      setState(() {
        _sessions = list;
        if (ttl > 0) _inactiveTtlDays = ttl;
        _loading = false;
        _error = res['@type'] == 'error'
            ? (res['message']?.toString() ?? '读取设备列表失败')
            : null;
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
                  : '请在桌面端 Telegram 打开「设置 → 设备 → 关联桌面设备」显示二维码，用手机扫描后复制二维码链接粘贴到这里。',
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
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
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
    if (!normalized.startsWith('tg://') &&
        !normalized.startsWith('https://t.me/login')) {
      _snack('这不是有效的 Telegram 登录二维码链接');
      return;
    }
    setState(() => _linking = true);
    try {
      await widget.account.invokeChecked('confirmQrCodeAuthentication', {
        'link': normalized,
      }, const Duration(seconds: 25));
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
    final app = _deviceAppLine(session);
    final meta = _deviceMeta(session);
    final detail = [
      if (app.isNotEmpty) app,
      if (meta.isNotEmpty) meta,
    ].join('\n');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出该设备'),
        content: Text(
          '确定让「$name」退出登录吗？\n${detail.isEmpty ? '' : '$detail\n'}该设备上的 Telegram 会话会立即失效。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('退出登录'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await widget.account.invokeChecked('terminateSession', {
        'session_id': id,
      }, const Duration(seconds: 20));
      _snack('已退出该设备');
      await _loadSessions();
    } catch (e) {
      _snack('操作失败：${_clean(e)}');
    }
  }

  Future<void> _terminateOthers() async {
    final count = _sessions.where((s) => s['is_current'] != true).length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('注销所有其它设备上的会话'),
        content: Text(
          count > 0
              ? '除当前设备外，账号在其他 $count 台设备上的登录会话都会立即失效。'
              : '当前没有其他活跃会话；确认后也会注销账号在其他设备上的全部登录状态。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('全部注销'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await widget.account.invokeChecked(
        'terminateAllOtherSessions',
        null,
        const Duration(seconds: 20),
      );
      _snack('已注销其他所有设备上的会话');
      await _loadSessions();
    } catch (e) {
      _snack('操作失败：${_clean(e)}');
    }
  }

  String _ttlLabel(int days) {
    if (days == 365) return '1 年';
    if (days == 180) return '6 个月';
    if (days == 90) return '3 个月';
    if (days == 30) return '1 个月';
    return '$days 天';
  }

  Future<void> _pickInactiveTtl() async {
    final options = <int>{30, 90, 180, 365, _inactiveTtlDays}.toList()..sort();
    final scheme = Theme.of(context).colorScheme;
    final picked = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 2, 20, 10),
              child: Text(
                '若我不上线，自动终止旧会话',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
            ),
            for (final days in options)
              ListTile(
                title: Text(_ttlLabel(days)),
                trailing: days == _inactiveTtlDays
                    ? Icon(Icons.check_rounded, color: scheme.primary)
                    : null,
                onTap: () => Navigator.pop(ctx, days),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked == null || picked == _inactiveTtlDays || !mounted) return;
    await _saveInactiveTtl(picked);
  }

  Future<void> _saveInactiveTtl(int days) async {
    if (_savingTtl) return;
    setState(() => _savingTtl = true);
    try {
      await widget.account.invokeChecked('setInactiveSessionTtl', {
        'inactive_session_ttl_days': days,
      }, const Duration(seconds: 20));
      if (!mounted) return;
      setState(() => _inactiveTtlDays = days);
      _snack('已设置为 ${_ttlLabel(days)} 后自动终止旧会话');
    } catch (e) {
      _snack('设置失败：${_clean(e)}');
    } finally {
      if (mounted) setState(() => _savingTtl = false);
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

  String _displayAppName(String raw) {
    final name = raw.trim();
    if (name.isEmpty) return '';
    if (name == 'tdlibexample' || name.toLowerCase() == 'nagigram') {
      return 'Nagigram';
    }
    return name;
  }

  String _displayAppVersion(String raw) {
    return raw.trim().replaceFirst(RegExp(r',\s*TDLib\s+[^,]+$'), '').trim();
  }

  String _deviceAppLine(Map<String, dynamic> s) {
    final current = s['is_current'] == true;
    final id = _identity;
    if (current && id != null && id.applicationVersion.isNotEmpty) {
      return 'Nagigram ${id.applicationVersion}';
    }
    final appName = _displayAppName(
      (s['application_name'] ?? '').toString().trim(),
    );
    final appVersion = _displayAppVersion(
      (s['application_version'] ?? '').toString().trim(),
    );
    return [appName, appVersion].where((e) => e.isNotEmpty).join(' ');
  }

  String _deviceSubtitle(Map<String, dynamic> s) {
    final current = s['is_current'] == true;
    final id = _identity;
    final appLine = _deviceAppLine(s);
    final system = current && id != null && id.systemVersion.isNotEmpty
        ? id.systemVersion
        : [
            (s['platform'] ?? '').toString().trim(),
            (s['system_version'] ?? '').toString().trim(),
          ].where((e) => e.isNotEmpty).join(' ');
    return [appLine, system].where((e) => e.isNotEmpty).join(' · ');
  }

  String _sessionLocation(Map<String, dynamic>? s) {
    if (s == null) return '';
    final location = (s['location'] ?? '').toString().trim();
    if (location.isNotEmpty) return location;
    final country = (s['country'] ?? '').toString().trim();
    final region = (s['region'] ?? '').toString().trim();
    return [country, region].where((e) => e.isNotEmpty).join(' ');
  }

  String _deviceMeta(Map<String, dynamic> s) {
    final parts = <String>[];
    final location = _sessionLocation(s);
    if (location.isNotEmpty) {
      parts.add(location);
    } else {
      final ip = (s['ip_address'] ?? s['ip'] ?? '').toString().trim();
      if (ip.isNotEmpty) parts.add(ip);
    }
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

  IconData _deviceIcon(Map<String, dynamic>? s) {
    final raw = [
      (s?['platform'] ?? '').toString(),
      (s?['device_type'] ?? '').toString(),
    ].join(' ').toLowerCase();
    if (raw.contains('android') ||
        raw.contains('ios') ||
        raw.contains('iphone') ||
        raw.contains('mobile')) {
      return Icons.phone_android_rounded;
    }
    if (raw.contains('windows') ||
        raw.contains('linux') ||
        raw.contains('mac') ||
        raw.contains('desktop')) {
      return Icons.computer_rounded;
    }
    return Icons.devices_other_rounded;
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
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
              children: [
                _connectCard(context),
                const SizedBox(height: 18),
                const Padding(
                  padding: EdgeInsets.fromLTRB(4, 0, 4, 8),
                  child: Text(
                    '此设备',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                  ),
                ),
                _currentDeviceCard(context, current),
                const Padding(
                  padding: EdgeInsets.fromLTRB(6, 6, 6, 0),
                  child: Text(
                    '登出除此设备外的所有设备。',
                    style: TextStyle(fontSize: 12.5),
                  ),
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '活跃会话',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '刷新',
                      onPressed: _loading ? null : _loadSessions,
                      icon: _loading
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh_rounded, size: 20),
                    ),
                  ],
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      '读取会话失败：$_error',
                      style: TextStyle(fontSize: 13, color: scheme.error),
                    ),
                  ),
                if (_loading && _sessions.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 26),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (others.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 18),
                    child: Text(
                      _error == null ? '暂无其他活跃会话' : '无法获取活跃会话',
                      style: TextStyle(
                        fontSize: 13,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  )
                else
                  for (final s in others) _sessionCard(context, s),
                const SizedBox(height: 14),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Nagigram 可在 Windows、Android 和 Linux 上使用。',
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      TextButton(
                        onPressed: () => openExternalUrl(updateRepo),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          minimumSize: const Size(0, 32),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text(
                          '项目主页',
                          style: TextStyle(fontSize: 12.5),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                const Padding(
                  padding: EdgeInsets.fromLTRB(4, 0, 4, 8),
                  child: Text(
                    '自动终止旧会话',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
                  ),
                ),
                _inactiveTtlCard(context),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _connectCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Icon(Icons.laptop_mac_rounded, size: 52, color: scheme.primary),
          const SizedBox(height: 10),
          const Text(
            '扫描二维码以连接 Telegram Desktop 或 Telegram Web',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 14),
          SizedBox(
            height: 46,
            child: FilledButton.icon(
              onPressed: _linking ? null : () => _linkDesktop(),
              icon: _linking
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.qr_code_scanner_rounded, size: 19),
              label: const Text('关联桌面设备'),
            ),
          ),
          if (QrScanner.cameraSupported)
            TextButton(
              onPressed: _linking ? null : () => _linkDesktop(manual: true),
              child: const Text('无法扫码 · 粘贴二维码链接'),
            ),
        ],
      ),
    );
  }

  Widget _currentDeviceCard(
    BuildContext context,
    Map<String, dynamic>? session,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final id = _identity;
    final title = id?.deviceModel.isNotEmpty == true
        ? id!.deviceModel
        : session != null
        ? _deviceTitle(session)
        : '当前设备';
    final appLine = [
      'Nagigram ${AppVersion.full}',
      if (id != null && id.systemVersion.isNotEmpty) id.systemVersion,
    ].join(' · ');
    final location = _sessionLocation(session);
    final status = _connectLabel(widget.account.connectionState);
    final meta = [if (location.isNotEmpty) location, status].join(' · ');
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: scheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    _deviceIcon(session),
                    color: scheme.onSecondaryContainer,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        appLine,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        meta,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Divider(
            height: 1,
            color: scheme.outlineVariant.withValues(alpha: 0.3),
          ),
          Material(
            color: Colors.transparent,
            child: InkWell(
              key: const ValueKey('terminate-all-other-sessions'),
              borderRadius: const BorderRadius.vertical(
                bottom: Radius.circular(16),
              ),
              onTap: TouchFeedback.onTap(_terminateOthers),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
                child: Row(
                  children: [
                    Icon(Icons.logout_rounded, size: 20, color: scheme.error),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '注销所有其它设备上的会话',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: scheme.error,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _inactiveTtlCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        key: const ValueKey('inactive-session-ttl'),
        borderRadius: BorderRadius.circular(14),
        onTap: _savingTtl ? null : _pickInactiveTtl,
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 15, 10, 15),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: 0.4),
            ),
          ),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  '若我不上线',
                  style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                ),
              ),
              if (_savingTtl)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                Text(
                  _ttlLabel(_inactiveTtlDays),
                  style: TextStyle(
                    fontSize: 13.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              const SizedBox(width: 2),
              Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sessionCard(BuildContext context, Map<String, dynamic> s) {
    final scheme = Theme.of(context).colorScheme;
    final subtitle = _deviceSubtitle(s);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: TouchFeedback.onTap(() => _terminateSession(s)),
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 13, 12, 13),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: scheme.outlineVariant.withValues(alpha: 0.4),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    _deviceIcon(s),
                    size: 22,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _deviceTitle(s),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      if (subtitle.isNotEmpty)
                        Text(
                          subtitle,
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      const SizedBox(height: 2),
                      Text(
                        _deviceMeta(s),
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
    );
  }
}
