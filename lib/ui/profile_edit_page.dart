import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_state.dart';
import '../core/local_file_picker.dart';
import '../core/td_account.dart';
import 'device_sessions_page.dart';
import 'touch_feedback.dart';
import 'widgets.dart';

const List<Color> _profileColors = [
  Color(0xFFE53935),
  Color(0xFFFB8C00),
  Color(0xFFFDD835),
  Color(0xFF7CB342),
  Color(0xFF43A047),
  Color(0xFF00897B),
  Color(0xFF00ACC1),
  Color(0xFF039BE5),
  Color(0xFF1E88E5),
  Color(0xFF3949AB),
  Color(0xFF5E35B1),
  Color(0xFF8E24AA),
  Color(0xFFD81B60),
  Color(0xFF6D4C41),
  Color(0xFF757575),
  Color(0xFF546E7A),
];

/// 个人资料编辑页：昵称 · 头像 · 简介 · 出生日期 · 用户名 · 手机号 · 颜色 · 设备。
class ProfileEditPage extends StatefulWidget {
  const ProfileEditPage({super.key, required this.state, required this.account});

  final AppState state;
  final TdAccount account;

  @override
  State<ProfileEditPage> createState() => _ProfileEditPageState();
}

class _ProfileEditPageState extends State<ProfileEditPage> {
  final TextEditingController _firstCtrl = TextEditingController();
  final TextEditingController _lastCtrl = TextEditingController();
  final TextEditingController _bioCtrl = TextEditingController();
  bool _loading = true;
  bool _busy = false;
  String _username = '';
  String _editableUsername = '';
  String _phone = '';
  int _birthdayDay = 0;
  int _birthdayMonth = 0;
  int _birthdayYear = 0;
  int _colorId = -1;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _firstCtrl.dispose();
    _lastCtrl.dispose();
    _bioCtrl.dispose();
    super.dispose();
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final profile = await widget.account.fetchMyProfile();
    if (!mounted) return;
    if (profile != null) {
      _firstCtrl.text = profile.firstName;
      _lastCtrl.text = profile.lastName;
      _bioCtrl.text = profile.bio;
      _username = profile.username;
      _editableUsername = profile.editableUsername;
      _phone = profile.phone;
      _birthdayDay = profile.birthdayDay;
      _birthdayMonth = profile.birthdayMonth;
      _birthdayYear = profile.birthdayYear;
      _colorId = profile.colorId;
    } else {
      _firstCtrl.text = widget.account.meName;
    }
    setState(() => _loading = false);
  }

  Future<void> _pickPhoto() async {
    if (_busy) return;
    final file = await pickLocalFile(kind: 'image');
    if (file == null || !mounted) return;
    if (!file.isImage) {
      _snack('请选择图片文件作为头像');
      return;
    }
    setState(() => _busy = true);
    final ok = await widget.account.updateMyProfilePhoto(file);
    final err = widget.account.lastError;
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      _snack('头像已更新');
    } else {
      _snack(err ?? '头像更新失败');
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    if (_firstCtrl.text.trim().isEmpty) {
      _snack('名字不能为空');
      return;
    }
    setState(() => _busy = true);
    final ok = await widget.account.updateMyProfile(
      firstName: _firstCtrl.text,
      lastName: _lastCtrl.text,
      bio: _bioCtrl.text,
    );
    final err = widget.account.lastError;
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      _snack('个人资料已保存');
      Navigator.of(context).pop(true);
    } else {
      _snack(err ?? '保存失败');
    }
  }

  Future<void> _editUsername() async {
    final ctrl = TextEditingController(text: _editableUsername);
    String? error;
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('用户名'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: ctrl,
                autofocus: true,
                decoration: InputDecoration(
                  prefixText: '@',
                  labelText: '用户名',
                  helperText: '5 到 32 位字母、数字或下划线，可以留空清除',
                  errorText: error,
                ),
                onChanged: (_) {
                  if (error != null) setDialogState(() => error = null);
                },
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(
              onPressed: () {
                final name = ctrl.text.trim().replaceFirst(RegExp('^@'), '');
                if (name.isNotEmpty &&
                    (name.length < 5 ||
                        name.length > 32 ||
                        !RegExp(r'^[A-Za-z0-9_]+$').hasMatch(name))) {
                  setDialogState(() => error = '需要 5 到 32 位字母、数字或下划线');
                  return;
                }
                Navigator.pop(ctx, name);
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (value == null || !mounted || _busy) return;
    setState(() => _busy = true);
    final ok = await widget.account.updateUsername(value);
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      _editableUsername = value;
      _username = value.isEmpty ? '' : '@$value';
      _snack(value.isEmpty ? '用户名已清除' : '用户名已更新');
    } else {
      _snack((widget.account.lastError ?? '').isEmpty ? '用户名更新失败' : (widget.account.lastError ?? ''));
    }
  }

  Future<void> _pickBirthday() async {
    if (_busy) return;
    var day = _birthdayDay;
    var month = _birthdayMonth;
    var year = _birthdayYear;
    DateTime initial;
    if (day > 0 && month > 0) {
      final y = year > 0 ? year : DateTime.now().year - 18;
      initial = DateTime(y, month, day);
    } else {
      initial = DateTime(DateTime.now().year - 18, 1, 1);
    }
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(1900, 1, 1),
      lastDate: DateTime.now(),
      helpText: '选择出生日期',
      cancelText: '取消',
      confirmText: '选择',
    );
    if (picked == null || !mounted) return;
    if (_birthdayDay > 0) {
      final clear = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('出生日期'),
          content: const Text('是否清除已设置的出生日期？'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('保留并更新')),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('清除生日')),
          ],
        ),
      );
      if (clear == true) {
        setState(() => _busy = true);
        final done = await widget.account.updateBirthday(day: 0, month: 0, year: 0);
        if (!mounted) return;
        setState(() {
          _busy = false;
          if (done) {
            _birthdayDay = 0;
            _birthdayMonth = 0;
            _birthdayYear = 0;
          }
        });
        _snack(done ? '已清除出生日期' : ((widget.account.lastError ?? '').isEmpty ? '清除失败' : (widget.account.lastError ?? '')));
        return;
      }
      if (clear == null) return;
    }
    setState(() => _busy = true);
    final done = await widget.account.updateBirthday(
      day: picked.day,
      month: picked.month,
      year: picked.year,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (done) {
        _birthdayDay = picked.day;
        _birthdayMonth = picked.month;
        _birthdayYear = picked.year;
      }
    });
    _snack(done ? '出生日期已更新' : ((widget.account.lastError ?? '').isEmpty ? '出生日期更新失败' : (widget.account.lastError ?? '')));
  }

  String _birthdayText() {
    if (_birthdayDay <= 0 || _birthdayMonth <= 0) return '未设置';
    return '$_birthdayYear年$_birthdayMonth月$_birthdayDay日';
  }

  Future<void> _pickColor() async {
    if (_busy) return;
    final picked = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('资料颜色', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text('用于个人资料与主页的强调色',
                    style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 14,
                  runSpacing: 14,
                  alignment: WrapAlignment.center,
                  children: [
                    for (var i = 0; i < _profileColors.length; i++)
                      InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () => Navigator.pop(ctx, i),
                        child: Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: _profileColors[i],
                            border: _colorId == i
                                ? Border.all(color: scheme.onSurface, width: 3)
                                : null,
                          ),
                          child: _colorId == i
                              ? const Icon(Icons.check_rounded, color: Colors.white, size: 22)
                              : null,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, -1),
                  child: const Text('恢复默认颜色'),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (picked == null || !mounted) return;
    if (picked < 0) {
      _snack('已使用默认颜色');
      return;
    }
    setState(() => _busy = true);
    final ok = await widget.account.updateProfileColor(picked);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (ok) _colorId = picked;
    });
    _snack(ok ? '资料颜色已更新' : ((widget.account.lastError ?? '').isEmpty ? '颜色保存失败' : (widget.account.lastError ?? '')));
  }

  Future<void> _changePhoneFlow() async {
    if (_busy) return;
    final phoneCtrl = TextEditingController();
    String? phoneError;
    final phone = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('更改手机号'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: phoneCtrl,
                keyboardType: TextInputType.phone,
                decoration: InputDecoration(
                  labelText: '新手机号',
                  hintText: '包含国家区号，例如 +8613800000000',
                  errorText: phoneError,
                ),
              ),
              const SizedBox(height: 8),
              const Text('更改后旧手机号将无法继续用于登录。', style: TextStyle(fontSize: 13)),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(
              onPressed: () {
                final value = normalizeContactPhone(phoneCtrl.text);
                if (value.isEmpty || value.replaceAll('+', '').length < 6) {
                  setDialogState(() => phoneError = '请输入包含区号的完整手机号');
                  return;
                }
                Navigator.pop(ctx, value);
              },
              child: const Text('发送验证码'),
            ),
          ],
        ),
      ),
    );
    if (phone == null || !mounted) return;
    setState(() => _busy = true);
    final res = await widget.account.sendChangePhoneCode(phone);
    if (!mounted) return;
    setState(() => _busy = false);
    if (res == null) {
      _snack((widget.account.lastError ?? '').isEmpty ? '验证码发送失败' : (widget.account.lastError ?? ''));
      return;
    }
    final hash = (res['phone_code_hash'] ?? '').toString();
    final codeLen = (res['code_length'] is int) ? res['code_length'] as int : int.tryParse('${res['code_length'] ?? ''}') ?? 5;
    final codeCtrl = TextEditingController();
    String? codeError;
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('输入验证码'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('验证码已发送到 $phone'),
              const SizedBox(height: 12),
              TextField(
                controller: codeCtrl,
                keyboardType: TextInputType.number,
                maxLength: codeLen > 0 ? codeLen : 6,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: InputDecoration(
                  labelText: '短信验证码',
                  errorText: codeError,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(
              onPressed: () {
                if (codeCtrl.text.trim().length < 4) {
                  setDialogState(() => codeError = '请输入完整验证码');
                  return;
                }
                Navigator.pop(ctx, codeCtrl.text.trim());
              },
              child: const Text('确认更改'),
            ),
          ],
        ),
      ),
    );
    if (code == null || !mounted) return;
    setState(() => _busy = true);
    final ok = await widget.account.changePhone(phone: phone, phoneCodeHash: hash, code: code);
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      _phone = phone;
      _snack('手机号已更新');
    } else {
      _snack((widget.account.lastError ?? '').isEmpty ? '手机号更改失败' : (widget.account.lastError ?? ''));
    }
  }

  Future<void> _openDevices() async {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => DeviceSessionsPage(state: widget.state, account: widget.account),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('个人资料')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : AnimatedBuilder(
              animation: widget.account,
              builder: (context, _) {
                final acc = widget.account;
                return Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 18, 16, 32),
                      children: [
                        Center(
                          child: Stack(
                            alignment: Alignment.bottomRight,
                            children: [
                              Container(
                                padding: const EdgeInsets.all(3),
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: _colorId >= 0
                                      ? _profileColors[_colorId.clamp(0, _profileColors.length - 1)]
                                      : scheme.surfaceContainerHigh,
                                ),
                                child: CircleAvatarName(
                                  name: acc.meName.isEmpty ? 'T' : acc.meName,
                                  size: 96,
                                  imagePath: acc.mePhotoPath,
                                ),
                              ),
                              Material(
                                color: scheme.primary,
                                shape: const CircleBorder(),
                                child: InkWell(
                                  customBorder: const CircleBorder(),
                                  onTap: TouchFeedback.onTap(
                                    _busy ? null : _pickPhoto,
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.all(8),
                                    child: Icon(
                                      Icons.camera_alt_rounded,
                                      size: 18,
                                      color: scheme.onPrimary,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 8),
                        Center(
                          child: TextButton.icon(
                            onPressed: TouchFeedback.onTap(
                              _busy ? null : _pickPhoto,
                            ),
                            icon: const Icon(Icons.photo_rounded, size: 18),
                            label: const Text('更换头像'),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainerLow,
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(
                              color: scheme.outlineVariant.withValues(
                                alpha: 0.45,
                              ),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              TextField(
                                controller: _firstCtrl,
                                textInputAction: TextInputAction.next,
                                decoration: const InputDecoration(
                                  labelText: '名字',
                                  prefixIcon: Icon(Icons.badge_rounded),
                                ),
                              ),
                              const SizedBox(height: 12),
                              TextField(
                                controller: _lastCtrl,
                                textInputAction: TextInputAction.next,
                                decoration: const InputDecoration(
                                  labelText: '姓氏',
                                  prefixIcon: Icon(Icons.badge_outlined),
                                ),
                              ),
                              const SizedBox(height: 12),
                              MultilineIconTextField(
                                controller: _bioCtrl,
                                labelText: '简介',
                                icon: Icons.notes_rounded,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainerLow,
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(
                              color: scheme.outlineVariant.withValues(
                                alpha: 0.45,
                              ),
                            ),
                          ),
                          child: Column(
                            children: [
                              _infoRow(
                                Icons.alternate_email_rounded,
                                '用户名',
                                _username.isEmpty ? '设置用户名' : _username,
                                onTap: _editUsername,
                              ),
                              _infoRow(
                                Icons.phone_rounded,
                                '手机号',
                                _phone.isEmpty ? '未绑定' : _phone,
                                onTap: _changePhoneFlow,
                              ),
                              _infoRow(
                                Icons.cake_rounded,
                                '出生日期',
                                _birthdayText(),
                                onTap: _pickBirthday,
                              ),
                              _infoRow(
                                Icons.palette_rounded,
                                '您的颜色',
                                _colorId >= 0 ? '已选择' : '默认',
                                leadingColor: _colorId >= 0
                                    ? _profileColors[_colorId.clamp(0, _profileColors.length - 1)]
                                    : null,
                                onTap: _pickColor,
                              ),
                              _infoRow(
                                Icons.devices_rounded,
                                '设备',
                                '管理登录设备',
                                onTap: _openDevices,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 18),
                        SizedBox(
                          height: 48,
                          child: FilledButton.icon(
                            onPressed: TouchFeedback.onTap(
                              _busy ? null : _save,
                            ),
                            icon: _busy
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.check_rounded),
                            label: const Text('保存资料'),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }

  Widget _infoRow(
    IconData icon,
    String label,
    String value, {
    VoidCallback? onTap,
    Color? leadingColor,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap == null ? null : TouchFeedback.onTap(onTap),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Icon(icon, size: 19, color: scheme.onSurfaceVariant),
            const SizedBox(width: 10),
            Text(
              label,
              style: TextStyle(fontSize: 13.5, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                value,
                textAlign: TextAlign.right,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: value == '未设置' || value == '设置用户名' || value == '未绑定'
                      ? scheme.onSurfaceVariant
                      : scheme.onSurface,
                ),
              ),
            ),
            if (leadingColor != null)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Container(
                  width: 16,
                  height: 16,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: leadingColor),
                ),
              ),
            const SizedBox(width: 4),
            Icon(Icons.chevron_right_rounded, size: 19, color: scheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}
