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
  if (u.upToDate) return '已是最新版本';
  return '检查更新';
}

/// 更新失败时的行下提示；已是最新版本属于正常状态，不显示错误。
String? updateStatusNotice(UpdateChecker u) => u.downloadError ?? u.error;

/// 设置页「关于与更新」里的更新按钮行。与 Music 一致：状态标题、右侧值与
/// 尾部进度圈分开计算。没有新版本时右侧始终保留当前版本号，发现新版本后
/// 才切换为「大小 | 点击更新」；失败原因显示在更新行下方。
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
        Widget? spinner;
        if (u.busy) {
          spinner = Padding(
            padding: const EdgeInsets.only(left: 6),
            child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                strokeWidth: 2.4,
                value: u.downloading && u.progress > 0 ? u.progress : null,
                color: scheme.primary,
              ),
            ),
          );
        }
        final String trailingText;
        if (u.hasUpdate) {
          final size = u.currentAsset?.sizeText ?? '';
          trailingText = size.isEmpty ? '点击更新' : '$size | 点击更新';
        } else {
          trailingText = 'v${u.currentVersion}';
        }
        final notice = updateStatusNotice(u);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            SettingsRow(
              icon: Icons.system_update_alt_rounded,
              title: updateStatusTitle(u),
              trailing: spinner,
              trailingText: trailingText,
              showChevron: !u.busy,
              enabled: !u.busy,
              onTap: u.busy ? null : onTap,
            ),
            if (notice != null && notice.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
                child: Text(
                  notice,
                  style: TextStyle(fontSize: 13, color: scheme.error),
                ),
              ),
          ],
        );
      },
    );
  }
}
