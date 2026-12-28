import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_state.dart';
import '../core/translation_providers.dart';
import 'language_picker.dart';
import 'settings_widgets.dart';
import 'touch_feedback.dart';
import 'translation_provider_page.dart';
import 'translator_labels.dart';
import 'web_translate_page.dart';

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
                    ('light', '浅色', Icons.light_mode_rounded),
                    ('dark', '深色', Icons.dark_mode_rounded),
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
                    icon: Icons.palette_rounded,
                    title: '动态取色',
                    trailing: Switch(
                      value: state.dynamicColor,
                      onChanged: TouchFeedback.onChanged(
                        (v) => state.setBoolSetting('dynamic_color', v),
                      ),
                    ),
                    onTap: () => state.setBoolSetting(
                      'dynamic_color',
                      !state.dynamicColor,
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

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: state,
      builder: (context, _) {
        final provider = translationProviderById(state.translateProvider);
        return _DetailScaffold(
          title: '翻译',
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              SettingsGroupCard(
                title: '翻译工具',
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
                  SettingsRow(
                    icon: Icons.public_rounded,
                    title: '网页翻译',
                    trailingText: '抓取网页正文',
                    showChevron: true,
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => WebTranslatePage(state: state),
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
                    icon: Icons.auto_awesome_rounded,
                    title: '自动翻译收到的消息',
                    trailing: Switch(
                      value: state.autoTranslate,
                      onChanged: TouchFeedback.onChanged(
                        (v) => state.setBoolSetting('auto_translate', v),
                      ),
                    ),
                    onTap: () => state.setBoolSetting(
                      'auto_translate',
                      !state.autoTranslate,
                    ),
                  ),
                  SettingsRow(
                    icon: Icons.send_rounded,
                    title: '发送前翻译',
                    trailing: Switch(
                      value: state.translateBeforeSend,
                      onChanged: TouchFeedback.onChanged(
                        (v) => state.setBoolSetting('translate_before_send', v),
                      ),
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
                title: '翻译后的显示效果',
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: _TranslationDisplayOption(
                            selected: state.translationDisplay == 'both',
                            label: '显示原文和翻译',
                            preview: const _TranslationPreview(
                              showOriginal: true,
                            ),
                            onTap: () =>
                                state.setSetting('translation_display', 'both'),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _TranslationDisplayOption(
                            selected: state.translationDisplay == 'translation',
                            label: '只显示译文',
                            preview: const _TranslationPreview(
                              showOriginal: false,
                            ),
                            onTap: () => state.setSetting(
                              'translation_display',
                              'translation',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                    child: Text(
                      state.translationDisplay == 'translation'
                          ? '消息默认只显示译文；点消息上的「显示原文」可临时查看原文和译文。'
                          : '消息翻译后同时显示原文和译文。',
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.4,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
              SettingsGroupCard(
                title: '翻译服务',
                children: [
                  SettingsRow(
                    icon: Icons.cloud_rounded,
                    title: '翻译服务商',
                    trailingText: provider.name,
                    showChevron: true,
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => TranslationProviderPage(state: state),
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
      final out = await widget.state.translate(text, targetLang: _lang);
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
                  decoration: const InputDecoration(hintText: '输入或粘贴文本'),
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
                      onChanged: TouchFeedback.onChanged(
                        (v) => state.setBoolSetting('adblock_enabled', v),
                      ),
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
                      decoration: const InputDecoration(hintText: '每行一个关键词'),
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

/// 翻译展示效果的可选预览卡片：对应「显示原文和翻译」与「只显示译文」。
class _TranslationDisplayOption extends StatelessWidget {
  const _TranslationDisplayOption({
    required this.selected,
    required this.label,
    required this.preview,
    required this.onTap,
  });

  final bool selected;
  final String label;
  final Widget preview;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              height: 112,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: selected
                      ? scheme.primary
                      : scheme.outlineVariant.withValues(alpha: 0.5),
                  width: selected ? 2 : 1,
                ),
              ),
              child: Center(child: preview),
            ),
            const SizedBox(height: 8),
            Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? scheme.primary : scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 预览气泡：浅色「Hello World」，开启原文和翻译时下方追加「你好世界」。
class _TranslationPreview extends StatelessWidget {
  const _TranslationPreview({required this.showOriginal});

  final bool showOriginal;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bubble = scheme.surfaceContainerLow;
    final fg = scheme.onSurface;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: bubble,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Hello World',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: fg,
            ),
          ),
          if (showOriginal) ...[
            const SizedBox(height: 6),
            Container(height: 1, color: fg.withValues(alpha: 0.14)),
            const SizedBox(height: 6),
            Text(
              '你好世界',
              style: TextStyle(
                fontSize: 12.5,
                color: fg.withValues(alpha: 0.88),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
