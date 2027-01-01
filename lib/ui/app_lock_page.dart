import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_lock.dart';
import '../core/app_state.dart';
import 'settings_widgets.dart';
import 'touch_feedback.dart';

/// 锁定码与 Face ID 设置页。
class AppLockPage extends StatefulWidget {
  const AppLockPage({super.key, required this.state});

  final AppState state;

  @override
  State<AppLockPage> createState() => _AppLockPageState();
}

class _AppLockPageState extends State<AppLockPage> {
  bool _biometricAvailable = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final available = await AppLockPlatform.isBiometricAvailable();
    if (!mounted) return;
    setState(() {
      _biometricAvailable = available;
      _loading = false;
    });
  }

  String _timeoutLabel(int seconds) {
    if (seconds <= 0) return '立即';
    if (seconds < 60) return '$seconds 秒后';
    return '${seconds ~/ 60} 分钟后';
  }

  Future<String?> _promptNewPin() async {
    final pinCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    var error = '';
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) {
          void submit() {
            final pin = pinCtrl.text.trim();
            if (pin.length < 4 || pin.length > 8) {
              setDialogState(() => error = '锁定码需要 4 到 8 位数字');
              return;
            }
            if (!RegExp(r'^\d+$').hasMatch(pin)) {
              setDialogState(() => error = '锁定码只能包含数字');
              return;
            }
            if (pin != confirmCtrl.text.trim()) {
              setDialogState(() => error = '两次输入的锁定码不一致');
              return;
            }
            Navigator.of(ctx).pop(true);
          }

          return AlertDialog(
            title: const Text('设置锁定码'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: pinCtrl,
                  keyboardType: TextInputType.number,
                  obscureText: true,
                  maxLength: 8,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(labelText: '新锁定码'),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: confirmCtrl,
                  keyboardType: TextInputType.number,
                  obscureText: true,
                  maxLength: 8,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(labelText: '再次输入锁定码'),
                ),
                if (error.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(error, style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
                  ),
              ],
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
              FilledButton(onPressed: submit, child: const Text('保存')),
            ],
          );
        },
      ),
    );
    if (result == true) return pinCtrl.text.trim();
    return null;
  }

  Future<void> _togglePin(bool enable) async {
    final state = widget.state;
    if (!enable) {
      final pinCtrl = TextEditingController();
      var error = '';
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('关闭锁定码'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('请输入当前锁定码确认关闭。'),
                const SizedBox(height: 10),
                TextField(
                  controller: pinCtrl,
                  keyboardType: TextInputType.number,
                  obscureText: true,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(labelText: '当前锁定码'),
                ),
                if (error.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(error, style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
                  ),
              ],
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
              FilledButton(
                onPressed: () {
                  if (!state.verifyAppLockPin(pinCtrl.text.trim())) {
                    setDialogState(() => error = '锁定码不正确');
                    return;
                  }
                  Navigator.pop(ctx, true);
                },
                child: const Text('确认关闭'),
              ),
            ],
          ),
        ),
      );
      if (ok == true) {
        state.clearAppLock();
        if (mounted) setState(() {});
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已关闭锁定码')));
        }
      }
      return;
    }
    final pin = await _promptNewPin();
    if (pin == null) return;
    state.setAppLockPin(pin);
    if (mounted) setState(() {});
  }

  Future<void> _toggleBiometric(bool enable) async {
    final state = widget.state;
    if (enable) {
      final ok = await AppLockPlatform.authenticate('验证身份以开启 Face ID 或指纹解锁');
      if (!ok) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('未通过系统身份验证')));
        }
        return;
      }
    }
    state.setAppLockBiometric(enable);
    if (mounted) setState(() {});
  }

  Future<void> _pickTimeout() async {
    final state = widget.state;
    const options = <(int, String)>[(0, '立即'), (60, '1 分钟后'), (300, '5 分钟后')];
    final picked = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: Text('自动锁定', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
            ),
            for (final option in options)
              ListTile(
                title: Text(option.$2),
                trailing: state.appLockTimeoutSeconds == option.$1
                    ? Icon(Icons.check_circle_rounded, color: Theme.of(ctx).colorScheme.primary, size: 20)
                    : null,
                onTap: () => Navigator.pop(ctx, option.$1),
              ),
          ],
        ),
      ),
    );
    if (picked != null) {
      state.setAppLockTimeoutSeconds(picked);
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final scheme = Theme.of(context).colorScheme;
    final enabled = state.appLockEnabled;
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return Scaffold(
      appBar: AppBar(title: const Text('锁定码与 Face ID')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              SettingsGroupCard(
                children: [
                  SettingsRow(
                    icon: Icons.pin_rounded,
                    title: '锁定码',
                    subtitle: enabled ? '已开启' : '未开启',
                    showChevron: false,
                    trailing: Switch(
                      value: enabled,
                      onChanged: (v) => _togglePin(v),
                    ),
                  ),
                  SettingsRow(
                    icon: Icons.fingerprint_rounded,
                    title: 'Face ID 或指纹',
                    subtitle: !_biometricAvailable
                        ? '当前设备不支持'
                        : (state.appLockBiometric ? '已开启' : '未开启'),
                    showChevron: false,
                    enabled: enabled && _biometricAvailable,
                    trailing: Switch(
                      value: enabled && _biometricAvailable && state.appLockBiometric,
                      onChanged: (enabled && _biometricAvailable)
                          ? (v) => _toggleBiometric(v)
                          : null,
                    ),
                  ),
                  SettingsRow(
                    icon: Icons.timer_outlined,
                    title: '自动锁定',
                    trailingText: _timeoutLabel(state.appLockTimeoutSeconds),
                    enabled: enabled,
                    onTap: enabled ? _pickTimeout : null,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (enabled)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: OutlinedButton.icon(
                    onPressed: TouchFeedback.onTap(() {
                      Navigator.of(context).pop();
                      state.requestLockNow();
                    }),
                    icon: const Icon(Icons.lock_rounded),
                    label: const Text('立即锁定'),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 14, 8, 0),
                child: Text(
                  _biometricAvailable
                      ? '开启后，冷启动或回到应用时会先用 Face ID 或指纹解锁，失败时可使用锁定码。'
                      : '当前设备不支持系统生物识别，可使用数字锁定码保护应用。',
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

/// 全屏应用锁：冷启动、后台返回或手动锁定时覆盖在主界面之上。
class AppLockScreen extends StatefulWidget {
  const AppLockScreen({super.key, required this.state, required this.onUnlocked});

  final AppState state;
  final VoidCallback onUnlocked;

  @override
  State<AppLockScreen> createState() => _AppLockScreenState();
}

class _AppLockScreenState extends State<AppLockScreen> {
  String _pin = '';
  String _error = '';
  bool _biometricAvailable = false;
  bool _biometricTried = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _initBiometric());
  }

  Future<void> _initBiometric() async {
    final available = await AppLockPlatform.isBiometricAvailable();
    if (!mounted) return;
    setState(() => _biometricAvailable = available);
    if (available && widget.state.appLockBiometric && !_biometricTried) {
      _biometricTried = true;
      await _unlockBiometric();
    }
  }

  Future<void> _unlockBiometric() async {
    final ok = await AppLockPlatform.authenticate('解锁 Nagigram');
    if (ok && mounted) {
      widget.onUnlocked();
    }
  }

  void _appendDigit(String d) {
    if (_pin.length >= widget.state.appLockPinLength) return;
    setState(() {
      _pin += d;
      _error = '';
    });
    if (_pin.length == widget.state.appLockPinLength) _verify();
  }

  void _backspace() {
    if (_pin.isEmpty) return;
    setState(() {
      _pin = _pin.substring(0, _pin.length - 1);
      _error = '';
    });
  }

  void _verify() {
    if (widget.state.verifyAppLockPin(_pin)) {
      widget.onUnlocked();
      return;
    }
    setState(() {
      _pin = '';
      _error = '锁定码不正确，请重试';
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final len = widget.state.appLockPinLength;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 20),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  CircleAvatar(
                    radius: 36,
                    backgroundColor: scheme.primaryContainer,
                    child: Icon(Icons.lock_rounded, size: 34, color: scheme.onPrimaryContainer),
                  ),
                  const SizedBox(height: 18),
                  const Text('Nagigram 已锁定', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  Text('输入锁定码以继续', style: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant)),
                  const SizedBox(height: 26),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      for (var i = 0; i < len; i++)
                        Container(
                          width: 14,
                          height: 14,
                          margin: const EdgeInsets.symmetric(horizontal: 7),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: i < _pin.length ? scheme.primary : Colors.transparent,
                            border: Border.all(color: scheme.primary, width: 1.6),
                          ),
                        ),
                    ],
                  ),
                  if (_error.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 14),
                      child: Text(_error, style: TextStyle(color: scheme.error, fontSize: 13.5)),
                    ),
                  const SizedBox(height: 22),
                  for (final row in const [
                    ['1', '2', '3'],
                    ['4', '5', '6'],
                    ['7', '8', '9'],
                  ])
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        for (final d in row)
                          _KeypadButton(label: d, onTap: () => _appendDigit(d)),
                      ],
                    ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      SizedBox(
                        width: 76,
                        height: 64,
                        child: _biometricAvailable && widget.state.appLockBiometric
                            ? IconButton(
                                tooltip: 'Face ID 或指纹',
                                onPressed: _unlockBiometric,
                                icon: Icon(Icons.fingerprint_rounded, size: 30, color: scheme.primary),
                              )
                            : const SizedBox.shrink(),
                      ),
                      _KeypadButton(label: '0', onTap: () => _appendDigit('0')),
                      SizedBox(
                        width: 76,
                        height: 64,
                        child: IconButton(
                          tooltip: '删除',
                          onPressed: _pin.isEmpty ? null : _backspace,
                          icon: const Icon(Icons.backspace_outlined),
                        ),
                      ),
                    ],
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

class _KeypadButton extends StatelessWidget {
  const _KeypadButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Material(
        color: scheme.surfaceContainerHigh,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: TouchFeedback.onTap(onTap),
          child: SizedBox(
            width: 72,
            height: 72,
            child: Center(
              child: Text(label, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w600)),
            ),
          ),
        ),
      ),
    );
  }
}
