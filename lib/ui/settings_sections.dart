import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_state.dart';
import '../core/translator.dart';
import 'language_picker.dart';
import 'settings_widgets.dart';
import 'translator_labels.dart';

void _snack(BuildContext context, String msg) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
}

class _DetailScaffold extends StatelessWidget {
  const _DetailScaffold({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: child,
        ),
      ),
    );
  }
}

/// 外观设置：主题模式与动态取色。
class AppearanceSettingsPage extends StatelessWidget {
  const AppearanceSettingsPage({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: state,
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        final mode = ['system', 'light', 'dark'].contains(state.themeMode)
            ? state.themeMode
            : 'system';
        Widget check(bool active) => active
            ? Icon(Icons.check_circle_rounded, size: 20, color: scheme.primary)
            : const SizedBox(width: 20, height: 20);
        return _DetailScaffold(
          title: '外观设置',
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              SettingsGroupCard(
                title: '主题模式',
                children: [
                  for (final item in const [
                    ('system', '跟随系统', Icons.brightness_auto_rounded),
                    ('light', '浅色', Icons.light_mode_outlined),
                    ('dark', '深色', Icons.dark_mode_outlined),
                  ])
                    SettingsRow(
                      icon: item.$3,
                      title: item.$2,
                      trailing: check(mode == item.$1),
                      onTap: () => state.setSetting('theme_mode', item.$1),
                    ),
                ],
              ),
              SettingsGroupCard(
                title: '颜色',
                children: [
                  SettingsRow(
                    icon: Icons.palette_outlined,
                    title: '动态取色',
                    subtitle: '颜色跟随系统主题',
                    trailing: Switch(
                      value: state.dynamicColor,
                      onChanged: (v) => state.setBoolSetting('dynamic_color', v),
                    ),
                    onTap: () =>
                        state.setBoolSetting('dynamic_color', !state.dynamicColor),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 翻译设置：目标语言、自动翻译、发送前翻译、发送语言、自定义服务与文本翻译入口。
class TranslationSettingsPage extends StatelessWidget {
  const TranslationSettingsPage({super.key, required this.state});

  final AppState state;

  Future<void> _pickTarget(BuildContext context) async {
    final picked = await showLanguagePicker(
      context,
      selected: state.targetLang,
      title: '翻译为',
    );
    if (picked != null) state.setSetting('target_lang', picked);
  }

  Future<void> _pickOutgoing(BuildContext context) async {
    final picked = await showLanguagePicker(
      context,
      selected: state.outgoingLang,
      title: '发送语言',
    );
    if (picked != null) state.setSetting('outgoing_lang', picked);
  }

  Future<void> _editEndpoint(BuildContext context) async {
    final ctrl = TextEditingController(text: state.translateEndpoint);
    final saved = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('翻译服务'),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: ctrl,
            autofocus: true,
            decoration: InputDecoration(
              labelText: '自定义地址',
              hintText: '留空使用默认服务',
              helperText: Translator.defaultBase,
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, ''),
            child: const Text('恢复默认'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (saved == null) return;
    state.setSetting('translate_endpoint', saved);
    _snack(context, saved.isEmpty ? '已恢复默认翻译服务' : '翻译服务地址已保存');
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: state,
      builder: (context, _) {
        final custom = state.translateEndpoint.trim().isNotEmpty;
        var host = custom ? state.translateEndpoint.trim() : '默认';
        if (custom) {
          host = host.replaceFirst(RegExp(r'^https?://'), '');
          if (host.contains('/')) host = host.split('/').first;
        }
        return _DetailScaffold(
          title: '翻译',
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              SettingsGroupCard(
                title: '文本翻译',
                children: [
                  SettingsRow(
                    icon: Icons.text_fields_rounded,
                    title: '文本翻译',
                    trailingText: '输入任意文本',
                    showChevron: true,
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => TextTranslatePage(state: state),
                      ),
                    ),
                  ),
                ],
              ),
              SettingsGroupCard(
                title: '翻译设置',
                children: [
                  SettingsRow(
                    icon: Icons.language_rounded,
                    title: '目标语言',
                    trailingText: TranslatorLabels.labelOf(state.targetLang),
                    showChevron: true,
                    onTap: () => _pickTarget(context),
                  ),
                  SettingsRow(
                    icon: Icons.auto_awesome_outlined,
                    title: '自动翻译收到的消息',
                    trailing: Switch(
                      value: state.autoTranslate,
                      onChanged: (v) =>
                          state.setBoolSetting('auto_translate', v),
                    ),
                    onTap: () =>
                        state.setBoolSetting('auto_translate', !state.autoTranslate),
                  ),
                  SettingsRow(
                    icon: Icons.send_outlined,
                    title: '发送前翻译',
                    subtitle: '发送时将消息翻译为下方语言',
                    trailing: Switch(
                      value: state.translateBeforeSend,
                      onChanged: (v) =>
                          state.setBoolSetting('translate_before_send', v),
                    ),
                    onTap: () => state.setBoolSetting(
                      'translate_before_send',
                      !state.translateBeforeSend,
                    ),
                  ),
                  SettingsRow(
                    icon: Icons.translate_rounded,
                    title: '发送语言',
                    trailingText: TranslatorLabels.labelOf(state.outgoingLang),
                    showChevron: true,
                    onTap: () => _pickOutgoing(context),
                  ),
                ],
              ),
              SettingsGroupCard(
                title: '翻译服务',
                children: [
                  SettingsRow(
                    icon: Icons.cloud_outlined,
                    title: '翻译服务地址',
                    trailingText: host,
                    showChevron: true,
                    onTap: () => _editEndpoint(context),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 任意文本翻译：输入或粘贴文本，选择目标语言并翻译。
class TextTranslatePage extends StatefulWidget {
  const TextTranslatePage({super.key, required this.state});

  final AppState state;

  @override
  State<TextTranslatePage> createState() => _TextTranslatePageState();
}

class _TextTranslatePageState extends State<TextTranslatePage> {
  final TextEditingController _inputCtrl = TextEditingController();
  late String _lang;
  bool _translating = false;
  String? _result;
  String? _error;

  @override
  void initState() {
    super.initState();
    _lang = widget.state.targetLang;
  }

  @override
  void dispose() {
    _inputCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickLang() async {
    final picked = await showLanguagePicker(
      context,
      selected: _lang,
      title: '翻译为',
    );
    if (picked != null) setState(() => _lang = picked);
  }

  Future<void> _translate() async {
    final text = _inputCtrl.text.trim();
    if (text.isEmpty) {
      _snack(context, '先输入要翻译的文本');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _translating = true;
      _error = null;
    });
    try {
      final out = await Translator.translate(
        text: text,
        targetLang: _lang,
        endpoint: widget.state.translateEndpoint,
      );
      if (!mounted) return;
      setState(() {
        _result = out;
        _translating = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _translating = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return _DetailScaffold(
      title: '文本翻译',
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          SettingsGroupCard(
            title: '翻译',
            children: [
              SettingsRow(
                icon: Icons.language_rounded,
                title: '目标语言',
                trailingText: TranslatorLabels.labelOf(_lang),
                showChevron: true,
                onTap: _pickLang,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                child: TextField(
                  controller: _inputCtrl,
                  minLines: 4,
                  maxLines: 8,
                  decoration: const InputDecoration(
                    hintText: '输入或粘贴文本',
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                child: FilledButton.icon(
                  onPressed: _translating ? null : _translate,
                  icon: _translating
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.translate_rounded, size: 18),
                  label: Text(_translating ? '翻译中…' : '翻译'),
                ),
              ),
            ],
          ),
          if (_result != null || _error != null)
            SettingsGroupCard(
              title: '译文',
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 4, 10, 12),
                  child: _error != null
                      ? Text(
                          _error!,
                          style: TextStyle(fontSize: 13.5, color: scheme.error),
                        )
                      : SelectableText(
                          _result!,
                          style: const TextStyle(fontSize: 14.5, height: 1.5),
                        ),
                ),
                if (_result != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: () async {
                          await Clipboard.setData(
                            ClipboardData(text: _result!),
                          );
                          if (context.mounted) _snack(context, '译文已复制');
                        },
                        icon: const Icon(Icons.copy_rounded, size: 16),
                        label: const Text('复制译文'),
                      ),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

/// 广告过滤设置：开关与关键词规则。
class AdblockSettingsPage extends StatefulWidget {
  const AdblockSettingsPage({super.key, required this.state});

  final AppState state;

  @override
  State<AdblockSettingsPage> createState() => _AdblockSettingsPageState();
}

class _AdblockSettingsPageState extends State<AdblockSettingsPage> {
  late final TextEditingController _rulesCtrl;

  @override
  void initState() {
    super.initState();
    _rulesCtrl = TextEditingController(
      text: widget.state.adblockRules.join('\n'),
    );
  }

  @override
  void dispose() {
    _rulesCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.state,
      builder: (context, _) {
        final state = widget.state;
        final count = state.adblockRules.length;
        return _DetailScaffold(
          title: '广告过滤',
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              SettingsGroupCard(
                title: '过滤',
                children: [
                  SettingsRow(
                    icon: Icons.block_rounded,
                    title: '启用广告词过滤',
                    trailingText: count > 0 ? '$count 条规则' : '',
                    trailing: Switch(
                      value: state.adblockEnabled,
                      onChanged: (v) =>
                          state.setBoolSetting('adblock_enabled', v),
                    ),
                    onTap: () => state.setBoolSetting(
                      'adblock_enabled',
                      !state.adblockEnabled,
                    ),
                  ),
                ],
              ),
              SettingsGroupCard(
                title: '关键词',
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
                    child: TextField(
                      controller: _rulesCtrl,
                      minLines: 5,
                      maxLines: 10,
                      decoration: const InputDecoration(
                        hintText: '每行一个关键词',
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: FilledButton.tonal(
                        onPressed: () {
                          state.setSetting('adblock_rules', _rulesCtrl.text);
                          _snack(
                            context,
                            '广告过滤规则已保存 · ${state.adblockRules.length} 条',
                          );
                        },
                        child: const Text('保存规则'),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}