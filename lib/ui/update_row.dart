import 'package:flutter/material.dart';

import '../core/update_checker.dart';
import 'settings_widgets.dart';

/// 更新入口的状态标题：下载时把百分比放在标题上，与 Music 的更新行一致。
String updateStatusTitle(UpdateChecker u) {
  if (u.verifying) return '正在校验安装包…';
  if (u.installing) return '正在安装更新…';
  if (u.downloading) {
    final percent = (u.progress * 100).clamp(0, 100).round();
    return u.progress > 0 ? '正在下载 $percent%' : '正在下载…';
  }
  if (u.checking) return '正在检查更新…';
  if (u.hasUpdate) return '发现新版本 ${u.latestVersion}';
  if (u.error != null) return '检查更新失败';
  return '检查更新';
}

/// 设置页「关于与更新」里的更新按钮行。进度文案与右侧进度圈沿用 Music 的布局：
/// 标题显示「正在下载 XX%」，右侧只保留圆形进度圈。
class UpdateSettingsRow extends StatelessWidget {
  const UpdateSettingsRow({
    super.key,
    required this.checker,
    required this.onTap,
  });

  final UpdateChecker checker;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: checker,
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        final u = checker;
        Widget? trailing;
        String trailingText = '';
        if (u.busy) {
          trailing = SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
              strokeWidth: 2.4,
              value: u.downloading && u.progress > 0 ? u.progress : null,
              color: scheme.primary,
            ),
          );
        } else if (u.hasUpdate) {
          final size = u.currentAsset?.sizeText ?? '';
          trailingText = size.isEmpty ? '点击更新' : '$size · 点击更新';
        } else if (u.error != null) {
          trailingText = '重试';
        } else {
          trailingText = 'v${u.currentVersion}';
        }
        return SettingsRow(
          icon: Icons.system_update_alt_rounded,
          title: updateStatusTitle(u),
          trailing: trailing,
          trailingText: trailingText,
          showChevron: !u.busy,
          enabled: !u.busy,
          onTap: u.busy ? null : onTap,
        );
      },
    );
  }
}
