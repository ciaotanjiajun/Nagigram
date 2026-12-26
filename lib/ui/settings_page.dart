import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/app_version.dart';
import '../core/td_account.dart';
import '../core/translator.dart';
import '../core/update_checker.dart';
import 'account_switcher.dart';
import 'privacy_page.dart';
import 'widgets.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.state, required this.account});

  final AppState state;
  final TdAccount account;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final TextEditingController _rulesCtrl;
  late final TextEditingController _endpointCtrl;

  @override
  void initState() {
    super.initState();
    _rulesCtrl = TextEditingController(
      text: widget.state.adblockRules.join('\n'),
    );
    _endpointCtrl = TextEditingController(text: widget.state.translateEndpoint);
  }

  @override
  void dispose() {
    _rulesCtrl.dispose();
    _endpointCtrl.dispose();
    super.dispose();
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _openUpdate(UpdateChecker updates) async {
    final url = updates.downloadUrl ?? updates.releasePageUrl;
    if (url == null) return;
    final ok = await openExternalUrl(url);
    if (!ok) _snack('无法打开浏览器，请访问 GitHub Releases 下载');
  }

  Future<void> _openRepo() async {
    final ok = await openExternalUrl(updateRepo);
    if (!ok) _snack('无法打开浏览器，请访问 $updateRepo');
  }

  Future<void> _confirmLogout() async {
    final state = widget.state;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出登录'),
        content: const Text('退出后将回到手机号登录界面；本地消息缓存会保留在本机。'),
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
      await state.logout();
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
    final lang = Translator.languages.containsKey(state.targetLang)
        ? state.targetLang
        : 'zh-CN';
    final themeValue = ['system', 'light', 'dark'].contains(state.themeMode)
        ? state.themeMode
        : 'system';

    return ListView(
      padding: EdgeInsets.symmetric(
        vertical: compact ? 14 : 26,
        horizontal: compact ? 14 : 26,
      ),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 860),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  '设置',
                  style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 16),

                // 账号
                SectionCard(
                  icon: Icons.person_outline_rounded,
                  title: '账号',
                  child: LayoutBuilder(
                    builder: (context, c) {
                      final stack = c.maxWidth < 520;
                      final avatar = CircleAvatarName(
                        name: acc.meName.isEmpty ? 'T' : acc.meName,
                        size: 54,
                        imagePath: acc.mePhotoPath,
                      );
                      final info = Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              acc.meName.isEmpty ? '未获取到账号信息' : acc.meName,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              [
                                if (acc.mePhone.isNotEmpty) acc.mePhone,
                                _connLabel(acc.connectionState),
                                if (acc.chatCountLabel.isNotEmpty)
                                  acc.chatCountLabel,
                              ].join(' · '),
                              style: TextStyle(
                                fontSize: 12.5,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      );
                      final switchBtn = OutlinedButton.icon(
                        onPressed: () => showAccountSwitcher(context, state),
                        icon: const Icon(
                          Icons.switch_account_rounded,
                          size: 18,
                        ),
                        label: const Text('切换账号'),
                      );
                      final logoutBtn = OutlinedButton.icon(
                        onPressed: state.demo ? null : _confirmLogout,
                        icon: const Icon(Icons.logout_rounded, size: 18),
                        label: const Text('退出登录'),
                      );
                      if (stack) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                avatar,
                                const SizedBox(width: 14),
                                info,
                              ],
                            ),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [switchBtn, logoutBtn],
                            ),
                          ],
                        );
                      }
                      return Row(
                        children: [
                          avatar,
                          const SizedBox(width: 14),
                          info,
                          switchBtn,
                          const SizedBox(width: 8),
                          logoutBtn,
                        ],
                      );
                    },
                  ),
                ),

                // 外观
                SectionCard(
                  icon: Icons.palette_outlined,
                  title: '外观',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const Expanded(
                            child: Text('主题模式', style: TextStyle(fontSize: 14)),
                          ),
                          SegmentedButton<String>(
                            segments: const [
                              ButtonSegment(value: 'system', label: Text('跟随系统')),
                              ButtonSegment(value: 'light', label: Text('浅色')),
                              ButtonSegment(value: 'dark', label: Text('深色')),
                            ],
                            selected: {themeValue},
                            onSelectionChanged: (s) {
                              if (s.isNotEmpty)
                                state.setSetting('theme_mode', s.first);
                            },
                            showSelectedIcon: false,
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Divider(color: scheme.outlineVariant.withValues(alpha: 0.35)),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          const Expanded(
                            child: Text('动态取色', style: TextStyle(fontSize: 14)),
                          ),
                          Switch(
                            value: state.dynamicColor,
                            onChanged: (v) => state.setBoolSetting('dynamic_color', v),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),

                // 翻译
                SectionCard(
                  icon: Icons.translate_rounded,
                  title: '翻译',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const Expanded(
                            child: Text('目标语言', style: TextStyle(fontSize: 14)),
                          ),
                          SizedBox(
                            width: 220,
                            child: InputDecorator(
                              decoration: InputDecoration(
                                labelText: '翻译为',
                                floatingLabelBehavior:
                                    FloatingLabelBehavior.never,
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 12,
                                ),
                              ),
                              child: DropdownButtonHideUnderline(
                                child: DropdownButton<String>(
                                  value: lang,
                                  isDense: true,
                                  isExpanded: true,
                                  items: Translator.languages.entries
                                      .map(
                                        (e) => DropdownMenuItem<String>(
                                          value: e.key,
                                          child: Text(
                                            e.value,
                                            style: const TextStyle(
                                              fontSize: 14,
                                            ),
                                          ),
                                        ),
                                      )
                                      .toList(),
                                  onChanged: (v) {
                                    if (v != null)
                                      state.setSetting('target_lang', v);
                                  },
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text(
                          '自动翻译收到的消息',
                          style: TextStyle(fontSize: 14),
                        ),
                        value: state.autoTranslate,
                        onChanged: (v) =>
                            state.setBoolSetting('auto_translate', v),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _endpointCtrl,
                        decoration: const InputDecoration(
                          labelText: '翻译服务地址 · 可选',
                          hintText: '默认 ${Translator.defaultBase}',
                          prefixIcon: Icon(Icons.link_rounded),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton.tonal(
                          onPressed: () {
                            state.setSetting(
                              'translate_endpoint',
                              _endpointCtrl.text.trim(),
                            );
                            _snack('翻译服务地址已保存');
                          },
                          child: const Text('保存'),
                        ),
                      ),
                    ],
                  ),
                ),

                // 广告过滤
                SectionCard(
                  icon: Icons.shield_outlined,
                  title: '广告过滤',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text(
                          '启用广告词过滤',
                          style: TextStyle(fontSize: 14),
                        ),
                        value: state.adblockEnabled,
                        onChanged: (v) =>
                            state.setBoolSetting('adblock_enabled', v),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _rulesCtrl,
                        minLines: 4,
                        maxLines: 8,
                        decoration: const InputDecoration(
                          labelText: '广告关键词 · 每行一个',
                          hintText: '例如：\n代开发票\n加微信\n博彩',
                          alignLabelWithHint: true,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton.tonal(
                          onPressed: () {
                            state.setSetting('adblock_rules', _rulesCtrl.text);
                            _snack(
                              '广告过滤规则已保存 · ${state.adblockRules.length} 条',
                            );
                          },
                          child: const Text('保存规则'),
                        ),
                      ),
                    ],
                  ),
                ),

                // 隐私检测
                SectionCard(
                  icon: Icons.privacy_tip_outlined,
                  title: '隐私检测',
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.tonalIcon(
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                PrivacyPage(state: state, account: acc),
                          ),
                        );
                      },
                      icon: const Icon(Icons.fact_check_outlined, size: 18),
                      label: const Text('开始隐私检测'),
                    ),
                  ),
                ),

                // 更新
                SectionCard(
                  icon: Icons.system_update_alt_rounded,
                  title: '更新',
                  child: ListenableBuilder(
                    listenable: state.updates,
                    builder: (context, _) {
                      final u = state.updates;
                      final String status;
                      final String label;
                      VoidCallback? action;
                      if (u.checking) {
                        status = '正在检查更新…';
                        label = '检查中';
                      } else if (u.hasUpdate) {
                        status = '发现新版本 ${u.latestVersion}';
                        label = '下载更新';
                        action = () => _openUpdate(u);
                      } else if (u.error != null) {
                        status = u.error!;
                        label = '重试';
                        action = () => u.check();
                      } else if (u.latestVersion != null) {
                        status = '已是最新版本 · ${u.currentVersion}';
                        label = '检查更新';
                        action = () => u.check();
                      } else {
                        status = '当前版本 · ${u.currentVersion}';
                        label = '检查更新';
                        action = () => u.check();
                      }
                      return LayoutBuilder(
                        builder: (context, c) {
                          final text = Text(
                            status,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          );
                          final button = FilledButton.tonal(
                            onPressed: action,
                            child: Text(label),
                          );
                          if (c.maxWidth < 360) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                text,
                                const SizedBox(height: 10),
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: button,
                                ),
                              ],
                            );
                          }
                          return Row(
                            children: [
                              Expanded(child: text),
                              const SizedBox(width: 12),
                              button,
                            ],
                          );
                        },
                      );
                    },
                  ),
                ),

                // 关于
                SectionCard(
                  icon: Icons.info_outline_rounded,
                  title: '关于',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      InkWell(
                        onTap: _openRepo,
                        borderRadius: BorderRadius.circular(10),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Row(
                            children: [
                              Icon(Icons.code_rounded, size: 19, color: scheme.primary),
                              const SizedBox(width: 9),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      'GitHub 仓库',
                                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                                    ),
                                    const SizedBox(height: 1),
                                    Text(
                                      updateRepo.replaceFirst('https://github.com/', ''),
                                      style: TextStyle(fontSize: 12.5, color: scheme.primary),
                                    ),
                                  ],
                                ),
                              ),
                              Icon(Icons.open_in_new_rounded, size: 17, color: scheme.primary),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      _kv(context, '应用', 'Nagigram · 第三方 Telegram 客户端 · 非官方'),
                      _kv(
                        context,
                        '版本',
                        '${AppVersion.display} · Rust core ${state.core.version}',
                      ),
                      _kv(
                        context,
                        'TDLib',
                        acc.tdVersion.isEmpty ? '1.8.72' : acc.tdVersion,
                      ),
                      _kv(
                        context,
                        '核心',
                        'telegram_core · Rust · 零第三方 crate｜Flutter UI · 零第三方 Dart 包',
                      ),
                      _kv(context, '数据目录', state.dataDir, selectable: true),
                      _kv(
                        context,
                        'TDLib 日志',
                        '${state.dataDir}\\logs\\tdlib.log',
                        selectable: true,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _kv(
    BuildContext context,
    String k,
    String v, {
    bool selectable = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 92,
            child: Text(
              k,
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: selectable
                ? SelectableText(
                    v,
                    style: const TextStyle(fontSize: 13, height: 1.4),
                  )
                : Text(v, style: const TextStyle(fontSize: 13, height: 1.4)),
          ),
        ],
      ),
    );
  }
}
