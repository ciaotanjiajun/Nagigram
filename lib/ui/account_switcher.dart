import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/phone_mask.dart';
import '../core/td_account.dart';
import 'widgets.dart';

/// 账号切换弹窗：列出全部账号、切换、添加账号、移除未激活账号。
Future<void> showAccountSwitcher(BuildContext context, AppState state) {
  return showDialog<void>(
    context: context,
    builder: (_) => _AccountSwitcherDialog(state: state),
  );
}

class _AccountSwitcherDialog extends StatelessWidget {
  const _AccountSwitcherDialog({required this.state});

  final AppState state;

  String _status(TdAccount acc) {
    if (acc.isReady) {
      if (acc.mePhone.isNotEmpty) return maskPhone(acc.mePhone);
      return acc.chatCountLabel.isEmpty ? '已登录' : '${acc.chatCountLabel} · 已登录';
    }
    switch (acc.authState) {
      case 'wait_phone':
      case 'wait_code':
      case 'wait_password':
        return '等待完成登录';
      case 'error':
        return '初始化失败';
      default:
        return '连接中…';
    }
  }

  /// 退出当前账号：二次确认后注销并回到手机号登录页。
  Future<void> _confirmLogout(BuildContext context, TdAccount acc) async {
    final name = acc.meName.isEmpty ? acc.key : acc.meName;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出登录'),
        content: Text('退出「$name」后将回到登录界面；本地消息缓存会保留在本机。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('退出'),
          ),
        ],
      ),
    );
    if (ok == true) {
      if (context.mounted) Navigator.of(context).pop();
      await state.logout();
    }
  }

  Future<void> _confirmRemove(BuildContext context, TdAccount acc) async {
    final name = acc.meName.isEmpty ? acc.key : acc.meName;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('移除账号'),
        content: Text('从本机移除「$name」？不会注销服务器上的会话，本地缓存保留在数据目录。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('移除')),
        ],
      ),
    );
    if (ok == true) {
      await state.removeAccount(acc.key);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: state,
      builder: (context, _) {
        final active = state.account;
        return Dialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(22, 20, 22, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.switch_account_rounded, size: 22),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text('切换账号', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close_rounded, size: 20),
                      ),
                    ],
                  ),
                  Text(
                    state.demo ? '演示模式：可切换，或添加「工作号」示例账号' : '同时登录多个账号，点击即可切换',
                    style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 12),
                  ...state.accounts.map((acc) {
                    final isActive = acc.key == active?.key;
                    if (acc.mePhotoFileId > 0 && acc.mePhotoPath.isEmpty && !acc.mePhotoRequested) {
                      unawaited(acc.downloadMeAvatar());
                    }
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Material(
                        color: isActive
                            ? scheme.primaryContainer.withValues(alpha: 0.55)
                            : scheme.surfaceContainerHighest.withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(16),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(16),
                          onTap: isActive
                              ? null
                              : () {
                                  Navigator.of(context).pop();
                                  state.switchAccount(acc.key);
                                },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                            child: Row(
                              children: [
                                CircleAvatarName(
                                  name: acc.meName.isEmpty ? 'T' : acc.meName,
                                  size: 42,
                                  imagePath: acc.mePhotoPath,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        acc.meName.isEmpty ? '未登录账号' : acc.meName,
                                        style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        _status(acc),
                                        style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
                                      ),
                                    ],
                                  ),
                                ),
                                if (isActive)
                                  Icon(Icons.check_circle_rounded, color: scheme.primary, size: 22)
                                else ...[
                                  if (state.accounts.length > 1)
                                    IconButton(
                                      tooltip: '移除账号',
                                      onPressed: () => _confirmRemove(context, acc),
                                      icon: Icon(
                                        Icons.remove_circle_outline_rounded,
                                        size: 20,
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                  Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant, size: 20),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                  const SizedBox(height: 4),
                  FilledButton.tonalIcon(
                    onPressed: () {
                      Navigator.of(context).pop();
                      state.addAccount();
                    },
                    icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
                    label: Text(state.demo ? '添加示例账号 · 工作号' : '添加账号'),
                  ),
                  if (!state.demo && active != null) ...[
                    const SizedBox(height: 4),
                    TextButton.icon(
                      onPressed: () => _confirmLogout(context, active),
                      icon: const Icon(Icons.logout_rounded, size: 17),
                      label: const Text('退出登录'),
                      style: TextButton.styleFrom(
                        foregroundColor: scheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}