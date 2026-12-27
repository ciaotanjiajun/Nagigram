import 'package:flutter/material.dart';

import '../core/update_checker.dart';

/// 与 Music 一致的启动静默检查时机：主页面稳定后再检查，避免启动瞬间抢资源。
const Duration updateStartupCheckDelay = Duration(seconds: 10);

/// 判断本次静默检查是否需要弹窗：只在非演示模式、开启接收更新通知、
/// 确实发现新版本且该版本尚未提示过时提示；返回需要提示的版本号。
String? promptableUpdateVersion({
  required UpdateChecker checker,
  required bool demo,
  required bool notificationsEnabled,
  required String seenVersion,
}) {
  if (demo || !notificationsEnabled || !checker.hasUpdate) return null;
  final version = checker.latestVersion;
  if (version == null || version.isEmpty) return null;
  if (version == seenVersion) return null;
  return version;
}

/// 软件更新弹窗：写清新版本号与当前版本；「去更新」返回 true 交由主页面
/// 切到「我的 → 关于与更新」，「暂不更新」或点空白关闭返回 false。
Future<bool> showAppUpdateDialog(
  BuildContext context, {
  required String version,
  required String currentVersion,
}) async {
  final goUpdate = await showDialog<bool>(
    context: context,
    builder: (dialogCtx) {
      final scheme = Theme.of(dialogCtx).colorScheme;
      return AlertDialog(
        icon: const Icon(Icons.system_update_alt_rounded),
        title: Text('发现新版本 $version'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '新版本：$version',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              '当前版本：$currentVersion',
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            Text(
              '可到「我的 → 关于与更新」下载并安装新版本。',
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: const Text('暂不更新'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: const Text('去更新'),
          ),
        ],
      );
    },
  );
  return goUpdate ?? false;
}
