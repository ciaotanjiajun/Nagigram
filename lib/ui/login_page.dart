import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/td_account.dart';
import 'qr_view.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key, required this.state});

  final AppState state;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  late final TextEditingController _apiIdCtrl;
  late final TextEditingController _apiHashCtrl;
  late final TextEditingController _phoneCtrl;
  late final TextEditingController _codeCtrl;
  late final TextEditingController _passwordCtrl;

  bool _busy = false;
  String? _formError;

  /// 登录方式选择：默认优先扫码登录（第三方 Telegram 客户端习惯流程）。
  /// 用户主动点过「改用手机号登录」后，_phoneChosen = true，不再自动切回扫码。
  bool _phoneChosen = false;

  /// 首次进入 wait_phone 时只自动发起一次扫码请求，避免反复触发。
  bool _autoQrDone = false;

  @override
  void initState() {
    super.initState();
    _apiIdCtrl = TextEditingController(text: widget.state.config['api_id'] ?? '');
    _apiHashCtrl = TextEditingController(text: widget.state.config['api_hash'] ?? '');
    _phoneCtrl = TextEditingController(text: widget.state.phoneFor(widget.state.account?.key ?? widget.state.activeKey));
    _codeCtrl = TextEditingController();
    _passwordCtrl = TextEditingController();
  }

  @override
  void dispose() {
    _apiIdCtrl.dispose();
    _apiHashCtrl.dispose();
    _phoneCtrl.dispose();
    _codeCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  String _step(TdAccount? acc) {
    if (acc == null) return 'api';
    if (acc.qrMode) return 'qr';
    switch (acc.authState) {
      case 'wait_phone':
        return 'phone';
      case 'wait_code':
        return 'code';
      case 'wait_password':
        return 'password';
      case 'error':
        return 'error';
      case 'closed':
      case 'logging_out':
      case 'closing':
        return 'closed';
      case 'wait_email':
      case 'wait_other':
      case 'wait_registration':
        return 'unsupported';
      default:
        return 'loading';
    }
  }

  String _cleanError(Object e) {
    var s = e.toString();
    if (s.startsWith('Exception: ')) s = s.substring('Exception: '.length);
    return s;
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _formError = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => _formError = _cleanError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submitApi() async {
    final id = int.tryParse(_apiIdCtrl.text.trim());
    final hash = _apiHashCtrl.text.trim();
    if (id == null || id <= 0) {
      setState(() => _formError = 'api_id 必须是正整数');
      return;
    }
    if (hash.length < 16) {
      setState(() => _formError = 'api_hash 格式不正确（通常为 32 位十六进制字符串）');
      return;
    }
    await _run(() async {
      // 保存凭据后重新走默认的扫码登录流程
      _phoneChosen = false;
      _autoQrDone = false;
      await widget.state.applyApi(id, hash);
    });
  }

  Future<void> _submitPhone() async {
    final phone = _phoneCtrl.text.replaceAll(RegExp(r'[^0-9+]'), '');
    if (phone.replaceAll('+', '').length < 7) {
      setState(() => _formError = '请输入带国家/地区代码的手机号，例如 +8613800138000');
      return;
    }
    final acc = widget.state.account;
    if (acc == null) return;
    await _run(() async {
      widget.state.setSetting('phone_${acc.key}', phone);
      if (acc.key == 'main') widget.state.setSetting('phone', phone);
      await acc.setPhone(phone);
    });
  }

  Future<void> _submitCode() async {
    final code = _codeCtrl.text.trim();
    if (code.isEmpty) {
      setState(() => _formError = '请输入验证码');
      return;
    }
    final acc = widget.state.account;
    if (acc == null) return;
    await _run(() => acc.checkCode(code));
  }

  Future<void> _submitPassword() async {
    final pw = _passwordCtrl.text;
    if (pw.isEmpty) {
      setState(() => _formError = '请输入两步验证密码');
      return;
    }
    final acc = widget.state.account;
    if (acc == null) return;
    await _run(() => acc.checkPassword(pw));
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    return AnimatedBuilder(
      animation: state,
      builder: (context, _) {
        final acc = state.account;
        final step = _step(acc);
        final scheme = Theme.of(context).colorScheme;
        final errText = _formError ?? acc?.lastError;
        final compact = MediaQuery.sizeOf(context).width < 460;

        // 未登录且已配置 API 凭据：TDLib 进入 wait_phone 后自动发起扫码登录，
        // 不再把用户拦在手机号输入页；想用手机号可在扫码页点「改用手机号登录」。
        if (step == 'phone' && (state.demo || state.hasApi) && !_phoneChosen && !_autoQrDone) {
          _autoQrDone = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _run(() => widget.state.startQrLogin());
          });
        }

        return Scaffold(
          body: Center(
            child: SingleChildScrollView(
              padding: EdgeInsets.all(compact ? 14 : 32),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: Container(
                  padding: EdgeInsets.fromLTRB(compact ? 20 : 36, compact ? 24 : 32, compact ? 20 : 36, compact ? 22 : 28),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(28),
                    border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.16),
                        blurRadius: 44,
                        offset: const Offset(0, 18),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(16),
                            child: Image.asset(
                              'assets/app_icon.png',
                              width: 52,
                              height: 52,
                              fit: BoxFit.cover,
                            ),
                          ),
                          const SizedBox(width: 14),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Nagigram', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                              Text(
                                'Rust + Flutter 第三方 Telegram 客户端',
                                style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
                              ),
                            ],
                          ),
                          const Spacer(),
                          if (state.canCancelAdd)
                            TextButton.icon(
                              onPressed: _busy ? null : () => state.cancelAddAccount(),
                              icon: const Icon(Icons.arrow_back_rounded, size: 16),
                              label: const Text('返回原账号'),
                            ),
                        ],
                      ),
                      const SizedBox(height: 22),
                      ..._buildStep(context, state, acc, step, errText),
                      const SizedBox(height: 22),
                      Text(
                        '本地构建 · TDLib 1.8.72 · 非官方客户端',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant.withValues(alpha: 0.8)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  List<Widget> _buildStep(BuildContext context, AppState state, TdAccount? acc, String step, String? errText) {
    final scheme = Theme.of(context).colorScheme;
    Widget title(String t) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(t, style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
        );
    Widget desc(String t) => Padding(
          padding: const EdgeInsets.only(bottom: 18),
          child: Text(t, style: TextStyle(fontSize: 13.5, height: 1.55, color: scheme.onSurfaceVariant)),
        );
    Widget gap() => const SizedBox(height: 12);
    Widget errorBox(String message) => Container(
          margin: const EdgeInsets.only(top: 14),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: scheme.errorContainer,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.error_outline, size: 18, color: scheme.onErrorContainer),
              const SizedBox(width: 8),
              Expanded(
                child: SelectableText(
                  message,
                  style: TextStyle(fontSize: 12.5, height: 1.45, color: scheme.onErrorContainer),
                ),
              ),
            ],
          ),
        );
    Widget busyButton(String label, VoidCallback? onPressed) => FilledButton(
          onPressed: _busy ? null : onPressed,
          child: _busy
              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2))
              : Text(label),
        );

    switch (step) {
      case 'api':
        return [
          title('登录 Telegram'),
          desc('首次使用需先配置 API 凭据：用你的 Telegram 账号登录 my.telegram.org → API development tools 创建应用，把 api_id 与 api_hash 填在这里（只保存在本机）。保存后将直接进入扫码登录，也可以改用手机号登录。'),
          TextField(
            controller: _apiIdCtrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'api_id',
              hintText: '例如 12345678',
              prefixIcon: Icon(Icons.badge_outlined),
            ),
          ),
          gap(),
          TextField(
            controller: _apiHashCtrl,
            decoration: const InputDecoration(
              labelText: 'api_hash',
              hintText: '32 位十六进制字符串',
              prefixIcon: Icon(Icons.key_outlined),
            ),
            onSubmitted: (_) => _submitApi(),
          ),
          if (errText != null) errorBox(errText),
          const SizedBox(height: 20),
          busyButton('保存并扫码登录', _submitApi),
          const SizedBox(height: 10),
          SelectableText(
            '申请地址：https://my.telegram.org',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ];

      case 'phone':
        return [
          title('登录 Telegram'),
          desc('输入带国家/地区代码的手机号。验证码会优先发送到已登录的 Telegram 客户端，否则走短信。'),
          TextField(
            controller: _phoneCtrl,
            autofocus: true,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(
              labelText: '手机号',
              hintText: '+8613800138000',
              prefixIcon: Icon(Icons.phone_iphone_rounded),
            ),
            onSubmitted: (_) => _submitPhone(),
          ),
          if (errText != null) errorBox(errText),
          const SizedBox(height: 20),
          busyButton('获取验证码', _submitPhone),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              TextButton(
                onPressed: _busy ? null : () => state.editApi(),
                child: const Text('修改 api_id / api_hash'),
              ),
              TextButton.icon(
                onPressed: _busy
                    ? null
                    : () {
                        _autoQrDone = true;
                        _phoneChosen = false;
                        _run(() => state.startQrLogin());
                      },
                icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                label: const Text('扫码登录'),
              ),
            ],
          ),
        ];

      case 'code':
        final phone = state.phoneFor(acc?.key ?? state.activeKey);
        return [
          title('输入验证码'),
          desc('${acc?.codeTypeHint ?? '验证码已发送'}${phone.isEmpty ? '' : '\n发送至 $phone'}'),
          TextField(
            controller: _codeCtrl,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: '验证码',
              hintText: '请输入收到的验证码',
              prefixIcon: Icon(Icons.sms_outlined),
            ),
            onSubmitted: (_) => _submitCode(),
          ),
          if (errText != null) errorBox(errText),
          const SizedBox(height: 20),
          busyButton('验证并登录', _submitCode),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              TextButton(
                onPressed: _busy
                    ? null
                    : () => _run(() async {
                          await acc!.resendCode();
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('已请求重新发送验证码')),
                            );
                          }
                        }),
                child: const Text('重新发送验证码'),
              ),
              TextButton(
                onPressed: _busy
                    ? null
                    : () {
                        _phoneChosen = true;
                        state.restartAccount();
                      },
                child: const Text('修改手机号'),
              ),
            ],
          ),
        ];

      case 'password':
        final hint = acc?.passwordHint ?? '';
        return [
          title('两步验证'),
          desc('该账号开启了两步验证，请输入密码。${hint.isEmpty ? '' : '\n密码提示：$hint'}'),
          TextField(
            controller: _passwordCtrl,
            autofocus: true,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: '两步验证密码',
              hintText: '输入密码',
              prefixIcon: Icon(Icons.lock_outline_rounded),
            ),
            onSubmitted: (_) => _submitPassword(),
          ),
          if (errText != null) errorBox(errText),
          const SizedBox(height: 20),
          busyButton('登录', _submitPassword),
          const SizedBox(height: 6),
          TextButton(
            onPressed: _busy
                ? null
                : () {
                    _phoneChosen = true;
                    state.restartAccount();
                  },
            child: const Text('返回手机号登录'),
          ),
        ];

      case 'qr':
        final link = acc?.qrLink ?? '';
        final ready = link.isNotEmpty;
        return [
          title('扫码登录'),
          desc('打开手机上的 Telegram，进入「设置 → 设备 → 关联桌面设备」（部分版本显示为「扫码登录」），扫描下方二维码并在手机上确认，本机就会直接登录。'),
          Center(
            child: Container(
              width: 240,
              height: 240,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.08),
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: ready
                  ? QrCodeView(data: link, size: 216)
                  : const Center(
                      child: SizedBox(width: 30, height: 30, child: CircularProgressIndicator(strokeWidth: 3)),
                    ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(ready ? Icons.hourglass_top_rounded : Icons.qr_code_scanner_rounded, size: 16, color: scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Text(
                ready ? '等待手机扫码确认…（过期会自动刷新）' : '正在向 TDLib 请求二维码…',
                style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
          if (errText != null) errorBox(errText),
          const SizedBox(height: 14),
          if (state.demo) ...[
            FilledButton.icon(
              onPressed: _busy || !ready
                  ? null
                  : () => _run(() async {
                        state.confirmDemoQrLogin();
                      }),
              icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
              label: const Text('模拟扫码并确认登录'),
            ),
            const SizedBox(height: 8),
            Text(
              '演示模式：不会真的连接 Telegram，点上面按钮模拟手机端扫码确认。',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11.5, height: 1.45, color: scheme.onSurfaceVariant),
            ),
          ] else
            busyButton('刷新二维码', () => state.startQrLogin()),
          const SizedBox(height: 4),
          TextButton(
            onPressed: _busy
                ? null
                : () {
                    _phoneChosen = true;
                    _run(() => state.leaveQrLogin());
                  },
            child: const Text('改用手机号登录'),
          ),
        ];

      case 'closed':
        return [
          title('已退出登录'),
          desc('本地会话已结束，消息缓存仍保留在本机。'),
          FilledButton(
            onPressed: _busy ? null : () => state.restartAccount(),
            child: const Text('重新登录'),
          ),
        ];

      case 'unsupported':
        final text = acc?.authState == 'wait_email'
            ? '该账号要求邮箱验证，当前 MVP 暂未实现邮箱验证流程。'
            : acc?.authState == 'wait_registration'
                ? '该手机号尚未注册 Telegram，当前 MVP 不提供注册流程。'
                : '该账号需要在已登录设备上确认登录，当前 MVP 暂不支持其他设备确认。';
        return [
          title('需要额外验证'),
          desc(text),
          if (errText != null) errorBox(errText),
          FilledButton(
            onPressed: _busy ? null : () => state.restartAccount(),
            child: const Text('返回手机号登录'),
          ),
        ];

      case 'error':
      default:
        return [
          const SizedBox(height: 4),
          if (acc?.authState == 'error')
            title('账号初始化失败')
          else
            title('正在连接 Telegram…'),
          if (acc?.authState == 'error') ...[
            desc('Rust 核心或 TDLib 未能启动。'),
            if (errText != null) errorBox(errText),
            const SizedBox(height: 20),
            Row(
              children: [
                Expanded(
                  child: FilledButton(
                    onPressed: _busy ? null : () => state.editApi(),
                    child: const Text('重新填写 API 凭据'),
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton(
                  onPressed: _busy ? null : () => state.restartAccount(),
                  child: const Text('重试'),
                ),
              ],
            ),
          ] else ...[
            const Center(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: SizedBox(width: 30, height: 30, child: CircularProgressIndicator(strokeWidth: 3)),
              ),
            ),
            const SizedBox(height: 12),
            Center(
              child: Text(
                '正在启动 TDLib 并读取本地会话…',
                style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
              ),
            ),
            if (errText != null) ...[
              errorBox(errText),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: FilledButton(
                      onPressed: _busy ? null : () => state.editApi(),
                      child: const Text('重新填写 API 凭据'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  OutlinedButton(
                    onPressed: _busy ? null : () => state.restartAccount(),
                    child: const Text('重试'),
                  ),
                ],
              ),
            ],
          ],
        ];
    }
  }
}
