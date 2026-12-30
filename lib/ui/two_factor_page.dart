import 'package:flutter/material.dart';

import '../core/profile_models.dart';
import '../core/td_account.dart';

class TwoFactorPage extends StatefulWidget {
  const TwoFactorPage({super.key, required this.account});

  final TdAccount account;

  @override
  State<TwoFactorPage> createState() => _TwoFactorPageState();
}

class _TwoFactorPageState extends State<TwoFactorPage> {
  bool _loading = true;
  TgPasswordState _state = const TgPasswordState();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final state = await widget.account.fetchPasswordState();
    if (!mounted) return;
    setState(() {
      if (state != null) _state = state;
      _loading = false;
    });
  }

  Future<void> _edit({required bool removing}) async {
    final currentCtrl = TextEditingController();
    final newCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    final hintCtrl = TextEditingController();
    var busy = false;
    var error = '';

    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            Future<void> submit() async {
              if (busy) return;
              final current = currentCtrl.text;
              final next = newCtrl.text;
              if (_state.hasPassword && current.isEmpty) {
                setDialogState(() => error = '请输入当前两步验证密码');
                return;
              }
              if (!removing) {
                if (next.length < 4) {
                  setDialogState(() => error = '新密码至少需要 4 个字符');
                  return;
                }
                if (next != confirmCtrl.text) {
                  setDialogState(() => error = '两次输入的新密码不一致');
                  return;
                }
              }
              setDialogState(() {
                busy = true;
                error = '';
              });
              final done = await widget.account.updatePassword(
                currentPassword: current,
                newPassword: removing ? '' : next,
                hint: hintCtrl.text,
              );
              if (!context.mounted) return;
              if (done) {
                Navigator.of(dialogContext).pop(true);
              } else {
                setDialogState(() {
                  busy = false;
                  error = widget.account.lastError ?? '操作失败';
                });
              }
            }

            return AlertDialog(
              title: Text(removing
                  ? '关闭两步验证'
                  : _state.hasPassword
                      ? '修改两步验证密码'
                      : '设置两步验证'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      removing
                          ? '关闭后登录只凭验证码即可进入账号。'
                          : '设置后登录需要输入验证码和这个密码。',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (_state.hasPassword)
                      TextField(
                        controller: currentCtrl,
                        obscureText: true,
                        enabled: !busy,
                        decoration: const InputDecoration(
                          labelText: '当前两步验证密码',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    if (!removing) ...[
                      if (_state.hasPassword) const SizedBox(height: 12),
                      TextField(
                        controller: newCtrl,
                        obscureText: true,
                        enabled: !busy,
                        decoration: const InputDecoration(
                          labelText: '新两步验证密码',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: confirmCtrl,
                        obscureText: true,
                        enabled: !busy,
                        decoration: const InputDecoration(
                          labelText: '再次输入新密码',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: hintCtrl,
                        enabled: !busy,
                        decoration: const InputDecoration(
                          labelText: '密码提示 · 选填',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ],
                    if (error.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        error,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: busy ? null : () => Navigator.of(dialogContext).pop(false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: busy ? null : submit,
                  child: busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(removing ? '确认关闭' : '保存'),
                ),
              ],
            );
          },
        );
      },
    );
    currentCtrl.dispose();
    newCtrl.dispose();
    confirmCtrl.dispose();
    hintCtrl.dispose();
    if (ok == true && mounted) {
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(removing ? '已关闭两步验证' : '两步验证设置已保存')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = _state.hasPassword;
    return Scaffold(
      appBar: AppBar(title: const Text('两步验证')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(16),
                children: [
                  Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: enabled
                          ? scheme.primaryContainer
                          : scheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          enabled ? Icons.verified_user : Icons.shield_outlined,
                          size: 36,
                          color: enabled ? scheme.onPrimaryContainer : scheme.outline,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                enabled ? '两步验证已开启' : '两步验证未开启',
                                style: const TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                enabled
                                    ? '登录时除验证码外还需要输入两步验证密码。'
                                    : '开启后可以用密码保护账号登录。',
                                style: TextStyle(
                                  color: scheme.onSurfaceVariant,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (enabled) ...[
                    const SizedBox(height: 12),
                    Card(
                      elevation: 0,
                      color: scheme.surfaceContainerLow,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: Column(
                        children: [
                          ListTile(
                            leading: const Icon(Icons.key_outlined),
                            title: const Text('密码提示'),
                            subtitle: Text(
                              _state.hint.isEmpty ? '未设置提示' : _state.hint,
                            ),
                          ),
                          if (_state.emailPattern.isNotEmpty)
                            ListTile(
                              leading: const Icon(Icons.mail_outline),
                              title: const Text('找回邮箱'),
                              subtitle: Text(_state.emailPattern),
                            )
                          else
                            const ListTile(
                              leading: Icon(Icons.mail_outline),
                              title: Text('找回邮箱'),
                              subtitle: Text('未设置 · 可在官方客户端中配置'),
                            ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  if (enabled) ...[
                    FilledButton.icon(
                      onPressed: () => _edit(removing: false),
                      icon: const Icon(Icons.password_outlined),
                      label: const Text('修改两步验证密码'),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: () => _edit(removing: true),
                      icon: const Icon(Icons.lock_open_outlined),
                      label: const Text('关闭两步验证'),
                    ),
                  ] else
                    FilledButton.icon(
                      onPressed: () => _edit(removing: false),
                      icon: const Icon(Icons.add_moderator_outlined),
                      label: const Text('设置两步验证'),
                    ),
                ],
              ),
            ),
    );
  }
}
