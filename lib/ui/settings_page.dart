import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/app_version.dart';
import '../core/qr_scanner.dart';
import '../core/td_account.dart';
import '../core/update_checker.dart';
import 'account_switcher.dart';
import 'device_sessions_page.dart';
import 'privacy_page.dart';
import 'settings_sections.dart';
import 'settings_widgets.dart';
import 'translator_labels.dart';
import 'widgets.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.state, required this.account});

  final AppState state;
  final TdAccount account;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _openRepo() async {
    final ok = await openExternalUrl(updateRepo);
    if (!ok) _snack('无法打开浏览器，请访问 $updateRepo');
  }

  String _themeLabel(String mode) {
    switch (mode) {
      case 'light':
        return '浅色';
      case 'dark':
        return '深色';
      default:
        return '跟随系统';
    }
  }

  String _connLabel(String s) {
    switch (s) {
      case 'connectionStateReady':
        return '已连接';
      case 'connectionStateConnecting':
        return '连接中';
      case 'connectionStateUpdating':
        return '同步中';
      case 'connectionStateWaitingForNetwork':
        return '等待网络';
      case 'connectionStateConnectingToProxy':
        return '连接代理中';
      default:
        return '离线';
    }
  }

  void _openSection(Widget page) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
  }

  Future<void> _pickUpdateChannel() async {
    final state = widget.state;
    final current = state.updateChannel;
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '更新渠道',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                  ),
                ),
              ),
              RadioListTile<String>(
                value: updateChannelStable,
                groupValue: current,
                onChanged: (v) => Navigator.of(ctx).pop(v),
                title: const Text('正式版'),
              ),
              RadioListTile<String>(
                value: updateChannelBeta,
                groupValue: current,
                onChanged: (v) => Navigator.of(ctx).pop(v),
                title: const Text('测试版'),
              ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || picked == current) return;
    await state.setUpdateChannel(picked);
    if (!mounted) return;
    _snack(picked == updateChannelStable ? '已切换到正式版渠道' : '已切换到测试版渠道');
  }

  Future<void> _handleUpdateTap(UpdateChecker u) async {
    if (u.busy) return;
    if (!u.hasUpdate) {
      await u.check();
      if (!mounted) return;
      if (u.error != null) {
        _snack('检查更新失败：${u.error}');
      } else if (u.hasUpdate) {
        _snack('发现新版本 ${u.latestVersion}');
      } else {
        _snack('已是最新版本');
      }
      return;
    }
    final size = u.currentAsset?.sizeText ?? '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('发现新版本 ${u.latestVersion}'),
        content: Text(
          size.isEmpty
              ? '下载完成后会自动校验安装包并调起安装。'
              : '安装包大小 $size · 下载完成后自动校验 SHA-256 并调起安装。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('下载并安装'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final result = await u.startUpdate();
    if (!mounted) return;
    if (result != null) {
      _snack(result);
    } else if (u.downloadError != null) {
      _snack(u.downloadError!);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final state = widget.state;
    final acc = widget.account;
    if (acc.mePhotoFileId > 0 &&
        acc.mePhotoPath.isEmpty &&
        !acc.mePhotoRequested) {
      unawaited(acc.downloadMeAvatar());
    }
    final compact = MediaQuery.sizeOf(context).width < 600;
    final accountMeta = [
      if (acc.mePhone.isNotEmpty) acc.mePhone,
      _connLabel(acc.connectionState),
      if (acc.chatCountLabel.isNotEmpty) acc.chatCountLabel,
    ].join(' · ');

    return ListView(
      padding: EdgeInsets.symmetric(
        vertical: compact ? 16 : 26,
        horizontal: compact ? 14 : 26,
      ),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.asset(
                        'assets/app_icon.png',
                        width: 26,
                        height: 26,
                        errorBuilder: (_, __, ___) => Icon(
                          Icons.send_rounded,
                          size: 22,
                          color: scheme.primary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      'Nagigram',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                const Text(
                  '设置',
                  style: TextStyle(fontSize: 30, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 18),

                // 账号
                SettingsGroupCard(
                  children: [
                    SettingsRow(
                      bareIcon: true,
                      iconWidget: CircleAvatarName(
                        name: acc.meName.isEmpty ? 'T' : acc.meName,
                        size: 42,
                        imagePath: acc.mePhotoPath,
                      ),
                      title: acc.meName.isEmpty ? '未获取到账号信息' : acc.meName,
                      subtitle: accountMeta,
                      showChevron: true,
                      onTap: () => showAccountSwitcher(context, state),
                    ),
                  ],
                ),

                // 设备与扫码
                SettingsGroupCard(
                  title: '设备',
                  children: [
                    SettingsRow(
                      icon: Icons.devices_rounded,
                      title: '设备管理',
                      subtitle: '当前设备与活跃会话',
                      showChevron: true,
                      onTap: () => _openSection(
                        DeviceSessionsPage(state: state, account: acc),
                      ),
                    ),
                    SettingsRow(
                      icon: Icons.qr_code_scanner_rounded,
                      title: '扫码关联桌面设备',
                      subtitle: QrScanner.cameraSupported
                          ? '扫描桌面端 Telegram 登录二维码'
                          : '粘贴桌面端二维码链接完成关联',
                      showChevron: true,
                      onTap: () => _openSection(
                        DeviceSessionsPage(
                          state: state,
                          account: acc,
                          autoScan: true,
                        ),
                      ),
                    ),
                  ],
                ),

                // 个性化
                SettingsGroupCard(
                  title: '个性化',
                  children: [
                    SettingsRow(
                      icon: Icons.palette_rounded,
                      title: '外观设置',
                      trailingText:
                          '${_themeLabel(state.themeMode)}${state.dynamicColor ? ' · 动态取色' : ''}',
                      showChevron: true,
                      onTap: () =>
                          _openSection(AppearanceSettingsPage(state: state)),
                    ),
                    SettingsRow(
                      icon: Icons.translate_rounded,
                      title: '翻译',
                      trailingText:
                          '${TranslatorLabels.labelOf(state.targetLang)}${state.autoTranslate ? ' · 自动' : ''}',
                      showChevron: true,
                      onTap: () =>
                          _openSection(TranslationSettingsPage(state: state)),
                    ),
                    SettingsRow(
                      icon: Icons.shield_rounded,
                      title: '广告过滤',
                      trailingText: state.adblockEnabled
                          ? '已启用 · ${state.adblockRules.length} 条'
                          : '已关闭',
                      showChevron: true,
                      onTap: () =>
                          _openSection(AdblockSettingsPage(state: state)),
                    ),
                    SettingsRow(
                      icon: Icons.privacy_tip_rounded,
                      title: '隐私检测',
                      showChevron: true,
                      onTap: () => _openSection(
                        PrivacyPage(state: state, account: acc),
                      ),
                    ),
                  ],
                ),

                // 关于与更新
                SettingsGroupCard(
                  title: '关于与更新',
                  children: [
                    SettingsRow(
                      bareIcon: true,
                      iconWidget: ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: Image.asset(
                          'assets/app_icon.png',
                          width: 40,
                          height: 40,
                          errorBuilder: (_, __, ___) => Container(
                            width: 40,
                            height: 40,
                            color: scheme.primaryContainer,
                            child: Icon(
                              Icons.send_rounded,
                              color: scheme.onPrimaryContainer,
                            ),
                          ),
                        ),
                      ),
                      title: 'Nagigram',
                      subtitle: '版本 ${AppVersion.display}',
                    ),
                    SettingsRow(
                      icon: Icons.swap_horiz_rounded,
                      title: '更新渠道',
                      trailingText: state.updateChannel == updateChannelStable
                          ? '正式版'
                          : '测试版',
                      showChevron: true,
                      onTap: _pickUpdateChannel,
                    ),
                    SettingsRow(
                      icon: Icons.notifications_rounded,
                      title: '接收更新通知',
                      trailing: Switch(
                        value: state.updateNotifications,
                        onChanged: state.setUpdateNotifications,
                      ),
                    ),
                    ListenableBuilder(
                      listenable: state.updates,
                      builder: (context, _) {
                        final u = state.updates;
                        final String title;
                        if (u.downloading) {
                          title = '正在下载更新';
                        } else if (u.verifying) {
                          title = '正在校验安装包';
                        } else if (u.installing) {
                          title = '正在安装更新';
                        } else if (u.checking) {
                          title = '正在检查更新';
                        } else {
                          title = '检查更新';
                        }
                        Widget? trailing;
                        String trailingText = '';
                        if (u.downloading) {
                          trailing = Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.2,
                                  value: u.progress > 0 ? u.progress : null,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '${(u.progress * 100).clamp(0, 100).round()}%',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: scheme.primary,
                                ),
                              ),
                            ],
                          );
                        } else if (u.verifying || u.installing || u.checking) {
                          trailing = const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2.2),
                          );
                        } else if (u.hasUpdate) {
                          trailingText = 'v${u.latestVersion} · 可更新';
                        } else if (u.error != null) {
                          trailingText = '重试';
                        } else {
                          trailingText = 'v${u.currentVersion}';
                        }
                        return SettingsRow(
                          icon: Icons.system_update_alt_rounded,
                          title: title,
                          trailing: trailing,
                          trailingText: trailingText,
                          showChevron: !u.busy,
                          enabled: !u.busy,
                          onTap: u.busy ? null : () => _handleUpdateTap(u),
                        );
                      },
                    ),
                    SettingsRow(
                      icon: Icons.code_rounded,
                      title: 'GitHub 仓库',
                      trailingText: updateRepo.replaceFirst(
                        'https://github.com/',
                        '',
                      ),
                      trailing: Icon(
                        Icons.open_in_new_rounded,
                        size: 17,
                        color: scheme.onSurfaceVariant,
                      ),
                      onTap: _openRepo,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}