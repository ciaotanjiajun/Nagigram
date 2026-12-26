import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/app_version.dart';
import '../core/td_account.dart';
import '../core/telegram_link_service.dart';
import '../core/update_checker.dart';
import 'account_switcher.dart';
import 'brand_mark.dart';
import 'cloud_page.dart';
import 'device_sessions_page.dart';
import 'management_pages.dart';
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

  String _autoDeleteLabel(AppState state) {
    final seconds = int.tryParse(state.config['auto_delete_seconds'] ?? '0') ?? 0;
    if (seconds <= 0) return '关闭';
    final days = seconds ~/ 86400;
    return '$days 天';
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

  Future<void> _openLinkDefaults() async {
    final ok = await TelegramLinks.instance.openSystemDefaultSettings();
    if (!mounted) return;
    if (!ok) _snack('无法打开系统默认打开设置');
  }

  Future<void> _openTelegramSupport() async {
    final ok = await openExternalUrl('https://telegram.org/support');
    if (!mounted) return;
    if (!ok) _snack('无法打开 Telegram 客服页面');
  }

  Future<void> _handleUpdateTap(UpdateChecker u) async {
    if (u.busy) return;
    // 与 Music 一致：发现新版本后再点一次就直接下载安装，不再弹确认框。
    if (u.hasUpdate) {
      final result = await u.startUpdate();
      if (!mounted) return;
      if (result != null) {
        _snack(result);
      } else if (u.downloadError != null) {
        _snack(u.downloadError!);
      }
      return;
    }
    await u.check();
    if (!mounted) return;
    if (u.error != null) {
      _snack('检查更新失败：${u.error}');
    } else if (u.hasUpdate) {
      _snack('发现新版本 ${u.latestVersion}，再点一次下载更新');
    } else {
      _snack('已是最新版本');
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
                    const BrandMark(size: 28, circle: true),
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
                  '我的',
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
                      trailingText: _connLabel(acc.connectionState),
                      showChevron: true,
                      onTap: () => showAccountSwitcher(context, state),
                    ),
                  ],
                ),

                // 我的内容
                SettingsGroupCard(
                  title: '我的内容',
                  children: [
                    SettingsRow(
                      icon: Icons.bookmarks_outlined,
                      title: '我的收藏',
                      showChevron: true,
                      onTap: () => _openSection(
                        Scaffold(
                          body: SafeArea(
                            child: CloudPage(account: acc, initialIndex: 0),
                          ),
                        ),
                      ),
                    ),
                    SettingsRow(
                      icon: Icons.cloud_outlined,
                      title: '网盘文件',
                      showChevron: true,
                      onTap: () => _openSection(
                        Scaffold(
                          body: SafeArea(
                            child: CloudPage(account: acc, initialIndex: 1),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),

                // 设备
                SettingsGroupCard(
                  title: '设备',
                  children: [
                    SettingsRow(
                      icon: Icons.devices_rounded,
                      title: '设备管理',
                      showChevron: true,
                      onTap: () => _openSection(
                        DeviceSessionsPage(state: state, account: acc),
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
                  ],
                ),

                // 消息与隐私
                SettingsGroupCard(
                  title: '消息与隐私',
                  children: [
                    SettingsRow(
                      icon: Icons.auto_delete_outlined,
                      title: '自动删除消息',
                      trailingText: _autoDeleteLabel(state),
                      showChevron: true,
                      onTap: () => _openSection(
                        AutoDeleteSettingsPage(state: state, account: acc),
                      ),
                    ),
                    SettingsRow(
                      icon: Icons.privacy_tip_rounded,
                      title: '隐私与安全',
                      showChevron: true,
                      onTap: () => _openSection(
                        PrivacyPage(state: state, account: acc),
                      ),
                    ),
                    SettingsRow(
                      icon: Icons.support_agent_rounded,
                      title: 'Telegram 客服',
                      showChevron: true,
                      onTap: _openTelegramSupport,
                    ),
                  ],
                ),

                // 通知与存储
                SettingsGroupCard(
                  title: '通知与存储',
                  children: [
                    SettingsRow(
                      icon: Icons.notifications_active_outlined,
                      title: '通知管理',
                      trailingText: state.notificationsEnabled ? '已开启' : '已关闭',
                      showChevron: true,
                      onTap: () => _openSection(NotificationSettingsPage(state: state)),
                    ),
                    SettingsRow(
                      icon: Icons.download_rounded,
                      title: '下载管理',
                      showChevron: true,
                      onTap: () => _openSection(
                        DownloadManagerPage(state: state, account: acc),
                      ),
                    ),
                    SettingsRow(
                      icon: Icons.sd_storage_outlined,
                      title: '存储空间管理',
                      showChevron: true,
                      onTap: () => _openSection(
                        StorageManagerPage(state: state, account: acc),
                      ),
                    ),
                    SettingsRow(
                      icon: Icons.bolt_rounded,
                      title: '下载加速',
                      trailing: Switch(
                        value: state.downloadAcceleration,
                        onChanged: state.setDownloadAcceleration,
                      ),
                      onTap: () => state.setDownloadAcceleration(!state.downloadAcceleration),
                    ),
                  ],
                ),

                // 关于与更新
                SettingsGroupCard(
                  title: '关于与更新',
                  children: [
                    SettingsRow(
                      icon: Icons.send_rounded,
                      title: 'Nagigram',
                      trailingText: '版本 ${AppVersion.display}',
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
                        } else if (u.hasUpdate) {
                          title = '发现新版本 ${u.latestVersion}';
                        } else if (u.error != null) {
                          title = '检查更新失败';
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
                          final size = u.currentAsset?.sizeText ?? '';
                          trailingText = size.isEmpty ? '点击更新' : '$size · 点击更新';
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
                    if (Platform.isAndroid)
                      SettingsRow(
                        icon: Icons.link_rounded,
                        title: '默认打开链接',
                        trailingText: '系统设置',
                        showChevron: true,
                        onTap: _openLinkDefaults,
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