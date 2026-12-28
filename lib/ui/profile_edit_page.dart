import 'dart:async';

import 'package:flutter/material.dart';

import '../core/local_file_picker.dart';
import '../core/td_account.dart';
import 'touch_feedback.dart';
import 'widgets.dart';

/// 个人资料编辑页：修改昵称 · 头像 · 简介，查看用户名与手机号。
class ProfileEditPage extends StatefulWidget {
  const ProfileEditPage({super.key, required this.account});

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
  String _phone = '';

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
      _phone = profile.phone;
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
                              CircleAvatarName(
                                name: acc.meName.isEmpty ? 'T' : acc.meName,
                                size: 96,
                                imagePath: acc.mePhotoPath,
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
                              TextField(
                                controller: _bioCtrl,
                                maxLines: 4,
                                minLines: 2,
                                decoration: const InputDecoration(
                                  labelText: '简介',
                                  alignLabelWithHint: true,
                                  prefixIcon: Icon(Icons.notes_rounded),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),
                        if (_username.isNotEmpty || _phone.isNotEmpty)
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
                                if (_username.isNotEmpty)
                                  _readOnlyRow(
                                    Icons.alternate_email_rounded,
                                    '用户名',
                                    _username,
                                  ),
                                if (_phone.isNotEmpty)
                                  _readOnlyRow(
                                    Icons.phone_rounded,
                                    '手机号',
                                    _phone,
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

  Widget _readOnlyRow(IconData icon, String label, String value) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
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
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}
