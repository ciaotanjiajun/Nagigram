import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_lock.dart';
import '../core/app_state.dart';
import 'settings_widgets.dart';
import 'touch_feedback.dart';

/// 全屏应用锁：冷启动或从后台回到应用时覆盖在界面之上，验证 PIN 后放行。
class AppLockScreen extends StatefulWidget {
  const AppLockScreen({
    super.key,
    required this.state,
    required this.onUnlocked,
  });

  final AppState state;
  final VoidCallback onUnlocked;

  @override
  State<AppLockScreen> createState() => _AppLockScreenState();
}

class _AppLockScreenState extends State<AppLockScreen> {
  final TextEditingController _pinCtrl = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  String? _message;
  int _failures = 0;
  DateTime? _blockedUntil;
  Timer? _countdown;

  bool get _blocked {
    final until = _blockedUntil;
    return until != null && DateTime.now().isBefore(until);
  }

  int get _remainingSeconds {
    final until = _blockedUntil;
    if (until == null) return 0;
    final left = until.difference(DateTime.now()).inSeconds;
    return left < 1 ? 1 : left;
  }

  @override
  void dispose() {
    _countdown?.cancel();
    _pinCtrl.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _startCountdown() {
    _countdown?.cancel();
    _countdown = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (!_blocked) {
        t.cancel();
        _failures = 0;
        _blockedUntil = null;
        if (mounted) {
          setState(() => _message = null);
          _focusNode.requestFocus();
        }
      } else {
        setState(() {});
      }
    });
  }

  void _onChanged(String value) {
    if (_message != null && !_blocked) {
      setState(() => _message = null);
    }
    if (value.length == appLockPinMaxLength && !_blocked) {
      _submit();
    }
  }

  void _submit() {
    if (_blocked) return;
    final pin = _pinCtrl.text;
    if (!isValidAppLockPin(pin)) {
      setState(() => _message = '请输入 4 到 6 位数字 PIN');
      return;
    }
    if (widget.state.verifyAppLockPin(pin)) {
      unawaited(TouchFeedback.light());
      _pinCtrl.clear();
      widget.onUnlocked();
      return;
    }
    _failures++;
    _pinCtrl.clear();
    if (_failures >= 5) {
      _blockedUntil = DateTime.now().add(const Duration(seconds: 30));
      _startCountdown();
      setState(() => _message = '尝试次数过多，请 30 秒后再试');
      return;
    }
    setState(() => _message = 'PIN 错误，还可尝试 ${5 - _failures} 次');
    _focusNode.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final blocked = _blocked;
    return Material(
      color: scheme.surface,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 72,
                    height: 72,
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.lock_rounded,
                      size: 34,
                      color: scheme.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    '应用已锁定',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    blocked
                        ? '请等待 $_remainingSeconds 秒后再试'
                        : '输入 PIN 解锁 Nagigram',
                    style: TextStyle(
                      fontSize: 13.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 22),
                  TextField(
                    controller: _pinCtrl,
                    focusNode: _focusNode,
                    autofocus: true,
                    enabled: !blocked,
                    obscureText: true,
                    obscuringCharacter: '●',
                    keyboardType: TextInputType.number,
                    textAlign: TextAlign.center,
                    maxLength: appLockPinMaxLength,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(appLockPinMaxLength),
                    ],
                    style: const TextStyle(
                      fontSize: 24,
                      letterSpacing: 10,
                      fontWeight: FontWeight.w700,
                    ),
                    onChanged: _onChanged,
                    onSubmitted: (_) => _submit(),
                    decoration: const InputDecoration(
                      counterText: '',
                      hintText: '••••',
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 16,
                      ),
                    ),
                  ),
                  if (_message != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      _message!,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: scheme.error,
                      ),
                    ),
                  ],
                  const SizedBox(height: 18),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: blocked ? null : _submit,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                      ),
                      child: const Text('解锁'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 应用锁设置：开关 · 设置或修改 PIN。
class AppLockSettingsPage extends StatefulWidget {
  const AppLockSettingsPage({super.key, required this.state});

  final AppState state;

  @override
  State<AppLockSettingsPage> createState() => _AppLockSettingsPageState();
}

class _AppLockSettingsPageState extends State<AppLockSettingsPage> {
  AppState get _state => widget.state;

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<bool> _verifyCurrentPin() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => _PinVerifyDialog(state: _state),
    );
    return ok == true;
  }

  Future<String?> _askNewPin(String title) {
    return showDialog<String>(
      context: context,
      builder: (_) => _PinSetDialog(title: title),
    );
  }

  Future<void> _enable() async {
    final pin = await _askNewPin('设置应用锁 PIN');
    if (pin == null || !mounted) return;
    _state.setAppLockPin(pin);
    _snack('应用锁已开启');
  }

  Future<void> _disable() async {
    if (!await _verifyCurrentPin()) return;
    if (!mounted) return;
    _state.setAppLockEnabled(false);
    _snack('应用锁已关闭');
  }

  Future<void> _changePin() async {
    if (!await _verifyCurrentPin()) return;
    if (!mounted) return;
    final pin = await _askNewPin('修改应用锁 PIN');
    if (pin == null || !mounted) return;
    _state.setAppLockPin(pin);
    _snack('应用锁 PIN 已更新');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: _state,
      builder: (context, _) {
        final enabled = _state.appLockEnabled;
        final hasPin = _state.hasAppLockPin;
        return Scaffold(
          appBar: AppBar(title: const Text('应用锁')),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                children: [
                  SettingsGroupCard(
                    children: [
                      SettingsRow(
                        icon: Icons.lock_outline_rounded,
                        title: '应用锁',
                        subtitle: '打开或回到应用时输入 PIN 解锁',
                        trailing: Switch(
                          value: enabled,
                          onChanged: TouchFeedback.onChanged((v) {
                            if (v) {
                              unawaited(_enable());
                            } else {
                              unawaited(_disable());
                            }
                          }),
                        ),
                        onTap: () {
                          if (enabled) {
                            unawaited(_disable());
                          } else {
                            unawaited(_enable());
                          }
                        },
                      ),
                      if (hasPin)
                        SettingsRow(
                          icon: Icons.password_rounded,
                          title: '修改 PIN',
                          showChevron: true,
                          onTap: () => unawaited(_changePin()),
                        ),
                    ],
                  ),
                  Container(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      '应用锁使用 4 到 6 位数字 PIN，只保存带随机盐的摘要，不保存明文。'
                      '冷启动或从后台回到应用时需要解锁。'
                      '如果忘记 PIN，需要清除应用数据或重新安装应用后重新登录。',
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.55,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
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

class _PinSetDialog extends StatefulWidget {
  const _PinSetDialog({required this.title});

  final String title;

  @override
  State<_PinSetDialog> createState() => _PinSetDialogState();
}

class _PinSetDialogState extends State<_PinSetDialog> {
  final TextEditingController _pinCtrl = TextEditingController();
  final TextEditingController _confirmCtrl = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _pinCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    final pin = _pinCtrl.text;
    if (!isValidAppLockPin(pin)) {
      setState(() => _error = '请输入 4 到 6 位数字 PIN');
      return;
    }
    if (pin != _confirmCtrl.text) {
      setState(() => _error = '两次输入的 PIN 不一致');
      return;
    }
    Navigator.of(context).pop(pin);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final formatters = <TextInputFormatter>[
      FilteringTextInputFormatter.digitsOnly,
      LengthLimitingTextInputFormatter(appLockPinMaxLength),
    ];
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('输入 4 到 6 位数字 PIN', style: TextStyle(fontSize: 13)),
          const SizedBox(height: 12),
          TextField(
            controller: _pinCtrl,
            autofocus: true,
            obscureText: true,
            keyboardType: TextInputType.number,
            maxLength: appLockPinMaxLength,
            inputFormatters: formatters,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: '新 PIN',
              counterText: '',
            ),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _confirmCtrl,
            obscureText: true,
            keyboardType: TextInputType.number,
            maxLength: appLockPinMaxLength,
            inputFormatters: formatters,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            decoration: const InputDecoration(
              labelText: '再次输入新 PIN',
              counterText: '',
            ),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(
              _error!,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: scheme.error,
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('保存')),
      ],
    );
  }
}

class _PinVerifyDialog extends StatefulWidget {
  const _PinVerifyDialog({required this.state});

  final AppState state;

  @override
  State<_PinVerifyDialog> createState() => _PinVerifyDialogState();
}

class _PinVerifyDialogState extends State<_PinVerifyDialog> {
  final TextEditingController _pinCtrl = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _pinCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    if (widget.state.verifyAppLockPin(_pinCtrl.text)) {
      Navigator.of(context).pop(true);
      return;
    }
    _pinCtrl.clear();
    setState(() => _error = 'PIN 错误，请重试');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('验证当前 PIN'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _pinCtrl,
            autofocus: true,
            obscureText: true,
            keyboardType: TextInputType.number,
            maxLength: appLockPinMaxLength,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(appLockPinMaxLength),
            ],
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            decoration: const InputDecoration(
              labelText: '当前 PIN',
              counterText: '',
            ),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(
              _error!,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: scheme.error,
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('确认')),
      ],
    );
  }
}
