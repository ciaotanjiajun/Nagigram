import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_state.dart';
import '../core/profile_models.dart';
import '../core/td_account.dart';
import 'app_lock_page.dart';
import 'blocked_users_page.dart';
import 'management_pages.dart';
import 'privacy_page.dart';
import 'settings_widgets.dart';
import 'touch_feedback.dart';
import 'two_factor_page.dart';

/// 统一的「隐私与安全」页：对标官方 Telegram 的隐私设置分组与安全入口。
class PrivacySecurityPage extends StatefulWidget {
  const PrivacySecurityPage({
    super.key,
    required this.state,
    required this.account,
  });

  final AppState state;
  final TdAccount account;

  @override
  State<PrivacySecurityPage> createState() => _PrivacySecurityPageState();
}

class _PrivacySecurityPageState extends State<PrivacySecurityPage> {
  bool _loading = true;
  TgPasswordState? _password;
  List<TgPasskey> _passkeys = const [];
  int _blockedCount = 0;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onState);
    _load();
  }

  @override
  void dispose() {
    widget.state.removeListener(_onState);
    super.dispose();
  }

  void _onState() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    final account = widget.account;
    final results = await Future.wait<dynamic>([
      account.fetchPasswordState(),
      account.fetchPasskeys(),
      account.fetchBlockedUsers(limit: 100),
    ]);
    if (!mounted) return;
    setState(() {
      _password = results[0] as TgPasswordState?;
      _passkeys = results[1] as List<TgPasskey>;
      _blockedCount = (results[2] as List<TgBlockedUser>).length;
      _loading = false;
    });
  }

  Future<void> _open(Widget page) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
    if (!mounted) return;
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final account = widget.account;
    final scheme = Theme.of(context).colorScheme;
    final password = _password;
    return Scaffold(
      appBar: AppBar(title: const Text('隐私与安全')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              SettingsGroupCard(
                children: [
                  SettingsRow(
                    icon: Icons.shield_rounded,
                    title: '隐私检测',
                    subtitle: '检查哪些隐私设置对外公开',
                    showChevron: true,
                    onTap: () => _open(PrivacyPage(state: state, account: account)),
                  ),
                  SettingsRow(
                    icon: Icons.block_rounded,
                    title: '已屏蔽的用户',
                    trailingText: _loading ? '…' : '$_blockedCount 位',
                    showChevron: true,
                    onTap: () => _open(BlockedUsersPage(account: account)),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SettingsGroupCard(
                children: [
                  SettingsRow(
                    icon: Icons.lock_rounded,
                    title: '锁定码与 Face ID',
                    trailingText: state.appLockEnabled ? '已开启' : '关闭',
                    showChevron: true,
                    onTap: () => _open(AppLockPage(state: state)),
                  ),
                  SettingsRow(
                    icon: Icons.verified_user_rounded,
                    title: '两步验证',
                    subtitle: password?.hasPassword == true ? '已设置密码' : '未设置密码',
                    showChevron: true,
                    onTap: () => _open(TwoFactorPage(account: account)),
                  ),
                  SettingsRow(
                    icon: Icons.key_rounded,
                    title: '通行密钥',
                    trailingText: _loading
                        ? '…'
                        : (_passkeys.isEmpty ? '未添加' : '${_passkeys.length} 个'),
                    showChevron: true,
                    onTap: () => _open(PasskeysPage(account: account)),
                  ),
                  SettingsRow(
                    icon: Icons.timer_outlined,
                    title: '自动删除消息',
                    subtitle: '新设备登录后自动清理旧会话',
                    showChevron: true,
                    onTap: () => _open(AutoDeleteSettingsPage(state: state, account: account)),
                  ),
                  SettingsRow(
                    icon: Icons.alternate_email_rounded,
                    title: '登录邮箱',
                    trailingText: (password?.loginEmailPattern ?? '').isEmpty
                        ? '未设置'
                        : password!.loginEmailPattern,
                    showChevron: true,
                    onTap: () => _open(LoginEmailPage(account: account)),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 14, 8, 0),
                child: Text(
                  '隐私检测会读取当前账号对外公开的设置；登录邮箱用于在新设备登录时接收确认码。',
                  style: TextStyle(fontSize: 13.5, height: 1.45, color: scheme.onSurfaceVariant),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 通行密钥列表：支持查看与移除已注册的通行密钥。
class PasskeysPage extends StatefulWidget {
  const PasskeysPage({super.key, required this.account});

  final TdAccount account;

  @override
  State<PasskeysPage> createState() => _PasskeysPageState();
}

class _PasskeysPageState extends State<PasskeysPage> {
  bool _loading = true;
  bool _busy = false;
  String _error = '';
  List<TgPasskey> _passkeys = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final list = await widget.account.fetchPasskeys();
    if (!mounted) return;
    setState(() {
      _passkeys = list;
      _error = list.isEmpty ? (widget.account.lastError ?? '') : '';
      _loading = false;
    });
  }

  String _formatDate(int ts) {
    if (ts <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)}';
  }

  Future<void> _delete(TgPasskey item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除通行密钥'),
        content: Text('确定要删除「${item.displayName}」吗？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('删除')),
        ],
      ),
    );
    if (ok != true || _busy) return;
    setState(() => _busy = true);
    final done = await widget.account.deletePasskey(item.id);
    if (!mounted) return;
    setState(() => _busy = false);
    if (done) {
      _load();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text((widget.account.lastError ?? '').isEmpty ? '删除失败' : (widget.account.lastError ?? ''))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('通行密钥')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(6, 0, 6, 12),
                      child: Text(
                        '通行密钥可以在登录时用设备锁屏或指纹替代验证码。当前版本支持查看和移除已注册的通行密钥；新增通行密钥需要系统凭证能力，后续版本补上。',
                        style: TextStyle(fontSize: 13.5, height: 1.45, color: scheme.onSurfaceVariant),
                      ),
                    ),
                    if (_passkeys.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 20),
                        child: Column(
                          children: [
                            Icon(Icons.key_off_rounded, size: 42, color: scheme.onSurfaceVariant),
                            const SizedBox(height: 12),
                            Text(
                              _error.isNotEmpty ? '读取失败：$_error' : '尚未添加通行密钥',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 15, color: scheme.onSurfaceVariant),
                            ),
                          ],
                        ),
                      )
                    else
                      SettingsGroupCard(
                        children: [
                          for (final item in _passkeys)
                            SettingsRow(
                              icon: Icons.key_rounded,
                              title: item.displayName,
                              subtitle: [
                                if (item.date > 0) '添加于 ${_formatDate(item.date)}',
                                if (item.lastUsageDate > 0) '最近使用 ${_formatDate(item.lastUsageDate)}',
                              ].join(' · '),
                              trailing: IconButton(
                                tooltip: '删除',
                                onPressed: _busy ? null : TouchFeedback.onTap(() => _delete(item)),
                                icon: const Icon(Icons.delete_outline_rounded, size: 21),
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

/// 登录邮箱：向新邮箱发送确认码并验证，用于新设备登录确认。
class LoginEmailPage extends StatefulWidget {
  const LoginEmailPage({super.key, required this.account});

  final TdAccount account;

  @override
  State<LoginEmailPage> createState() => _LoginEmailPageState();
}

class _LoginEmailPageState extends State<LoginEmailPage> {
  final TextEditingController _emailCtrl = TextEditingController();
  final TextEditingController _codeCtrl = TextEditingController();
  bool _loading = true;
  bool _sending = false;
  bool _verifying = false;
  bool _codeSent = false;
  String _currentPattern = '';
  int _codeLength = 0;
  String _error = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _emailCtrl.dispose();
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final state = await widget.account.fetchPasswordState();
    if (!mounted) return;
    setState(() {
      _currentPattern = state?.loginEmailPattern ?? '';
      _loading = false;
    });
  }

  Future<void> _send() async {
    if (_sending) return;
    setState(() {
      _sending = true;
      _error = '';
    });
    final res = await widget.account.sendLoginEmailCode(_emailCtrl.text);
    if (!mounted) return;
    setState(() {
      _sending = false;
      if (res == null) {
        _error = (widget.account.lastError ?? '').isEmpty ? '发送失败，请稍后重试' : (widget.account.lastError ?? '');
      } else {
        _codeSent = true;
        _codeLength = _intOf(res['length']);
        _currentPattern = ((res['email_pattern'] as String?) ?? '').trim();
      }
    });
  }

  int _intOf(Object? v) => v is int ? v : int.tryParse('${v ?? ''}') ?? 0;

  Future<void> _verify() async {
    if (_verifying) return;
    setState(() {
      _verifying = true;
      _error = '';
    });
    final ok = await widget.account.verifyLoginEmailCode(_codeCtrl.text);
    if (!mounted) return;
    setState(() => _verifying = false);
    if (ok) {
      await _load();
      if (!mounted) return;
      setState(() {
        _codeSent = false;
        _codeCtrl.clear();
        _emailCtrl.clear();
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('登录邮箱已更新')));
    } else {
      setState(() {
        _error = (widget.account.lastError ?? '').isEmpty ? '验证失败' : (widget.account.lastError ?? '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('登录邮箱')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
                  children: [
                    SettingsGroupCard(
                      children: [
                        SettingsRow(
                          icon: Icons.alternate_email_rounded,
                          title: '当前登录邮箱',
                          trailingText: _currentPattern.isEmpty ? '未设置' : _currentPattern,
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Text(
                      '设置后，新设备登录时会向该邮箱发送确认码，未拿到邮箱验证码将无法进入账号。',
                      style: TextStyle(fontSize: 13.5, height: 1.45, color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _emailCtrl,
                      keyboardType: TextInputType.emailAddress,
                      enabled: !_codeSent && !_sending,
                      decoration: const InputDecoration(
                        labelText: '新邮箱地址',
                        prefixIcon: Icon(Icons.mail_outline_rounded),
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (!_codeSent)
                      FilledButton(
                        onPressed: _sending ? null : TouchFeedback.onTap(_send),
                        child: _sending
                            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Text('发送验证码'),
                      )
                    else ...[
                      TextField(
                        controller: _codeCtrl,
                        keyboardType: TextInputType.number,
                        maxLength: _codeLength > 0 ? _codeLength : 8,
                        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                        decoration: InputDecoration(
                          labelText: '邮箱验证码',
                          prefixIcon: const Icon(Icons.password_rounded),
                          helperText: _currentPattern.isNotEmpty ? '已发送到 $_currentPattern' : null,
                        ),
                      ),
                      const SizedBox(height: 8),
                      FilledButton(
                        onPressed: _verifying ? null : TouchFeedback.onTap(_verify),
                        child: _verifying
                            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Text('验证并保存'),
                      ),
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: _verifying
                            ? null
                            : TouchFeedback.onTap(() => setState(() {
                                  _codeSent = false;
                                  _codeCtrl.clear();
                                  _error = '';
                                })),
                        child: const Text('更换邮箱或重新发送'),
                      ),
                    ],
                    if (_error.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Text(_error, style: TextStyle(color: scheme.error, fontSize: 13.5)),
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}
