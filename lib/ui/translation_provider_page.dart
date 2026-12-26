import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/translation_providers.dart';
import '../core/translator.dart';
import 'settings_widgets.dart';

/// 翻译服务商选择页：列表、勾选当前服务商，并为需要密钥的服务商填写凭据。
class TranslationProviderPage extends StatelessWidget {
  const TranslationProviderPage({super.key, required this.state});

  final AppState state;

  void _snack(BuildContext context, String msg) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  bool _configured(TranslationProviderSpec spec) {
    if (!spec.needsConfig) return true;
    for (final f in spec.fields) {
      if ((state.config['translate_${f.key}'] ?? '').trim().isEmpty) {
        return false;
      }
    }
    return true;
  }

  Future<bool> _editCredentials(
    BuildContext context,
    TranslationProviderSpec spec, {
    required bool selectAfterSave,
  }) async {
    final controllers = <String, TextEditingController>{};
    for (final f in spec.fields) {
      controllers[f.key] = TextEditingController(
        text: state.config['translate_${f.key}'] ?? '',
      );
    }
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${spec.name} 凭据'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < spec.fields.length; i++) ...[
                if (i > 0) const SizedBox(height: 12),
                TextField(
                  controller: controllers[spec.fields[i].key],
                  autofocus: i == 0,
                  obscureText: spec.fields[i].secret,
                  decoration: InputDecoration(
                    labelText: spec.fields[i].label,
                    hintText: spec.fields[i].hint,
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    final values = <String, String>{};
    for (final f in spec.fields) {
      values[f.key] = controllers[f.key]!.text.trim();
    }
    for (final c in controllers.values) {
      c.dispose();
    }
    if (saved != true) return false;
    for (final entry in values.entries) {
      if (entry.value.isEmpty) {
        if (context.mounted) _snack(context, '请把 ${spec.name} 的凭据填写完整');
        return false;
      }
    }
    for (final f in spec.fields) {
      state.setSetting('translate_${f.key}', values[f.key]!);
    }
    if (selectAfterSave) {
      state.setSetting('translate_provider', spec.id);
    }
    if (context.mounted) {
      _snack(context, selectAfterSave ? '已启用 ${spec.name}' : '${spec.name} 凭据已保存');
    }
    return true;
  }

  Future<void> _tapProvider(
    BuildContext context,
    TranslationProviderSpec spec,
  ) async {
    if (spec.needsConfig && !_configured(spec)) {
      await _editCredentials(context, spec, selectAfterSave: true);
      return;
    }
    if (state.translateProvider == spec.id) return;
    state.setSetting('translate_provider', spec.id);
    _snack(context, '已切换到 ${spec.name}');
  }

  Future<void> _editEndpoint(BuildContext context) async {
    final ctrl = TextEditingController(text: state.translateEndpoint);
    final saved = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Google 自定义地址'),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: ctrl,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: '自定义地址',
              hintText: '留空使用默认免费线路',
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
    if (context.mounted) {
      _snack(context, saved.isEmpty ? '已恢复默认 Google 线路' : '自定义地址已保存');
    }
  }

  String _hostLabel() {
    final custom = state.translateEndpoint.trim().isNotEmpty;
    if (!custom) return '默认';
    var host = state.translateEndpoint.trim();
    host = host.replaceFirst(RegExp(r'^https?://'), '');
    if (host.contains('/')) host = host.split('/').first;
    return host;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('翻译服务商')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: AnimatedBuilder(
            animation: state,
            builder: (context, _) {
              final current = state.translateProvider.trim().isEmpty
                  ? Translator.google
                  : state.translateProvider.trim();
              return ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                    child: Text(
                      '选择用于消息翻译和文本翻译的服务商；右侧打勾表示当前正在使用。',
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.45,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  SettingsGroupCard(
                    title: '翻译器',
                    children: [
                      for (final spec in translationProviders)
                        SettingsRow(
                          bareIcon: true,
                          iconWidget: _ProviderBadge(providerId: spec.id),
                          title: spec.name,
                          subtitle: spec.needsConfig
                              ? (_configured(spec)
                                    ? '已配置凭据 · 官方提供免费额度'
                                    : spec.summary)
                              : spec.summary,
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (spec.needsConfig && _configured(spec))
                                IconButton(
                                  tooltip: '修改凭据',
                                  visualDensity: VisualDensity.compact,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 32,
                                    minHeight: 32,
                                  ),
                                  icon: Icon(
                                    Icons.edit_rounded,
                                    size: 18,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                  onPressed: () => _editCredentials(
                                    context,
                                    spec,
                                    selectAfterSave: false,
                                  ),
                                ),
                              if (current == spec.id)
                                Icon(
                                  Icons.check_circle_rounded,
                                  size: 22,
                                  color: scheme.primary,
                                ),
                            ],
                          ),
                          onTap: () => _tapProvider(context, spec),
                        ),
                    ],
                  ),
                  SettingsGroupCard(
                    title: '高级',
                    children: [
                      SettingsRow(
                        icon: Icons.link_rounded,
                        title: 'Google 自定义地址',
                        subtitle: '仅选择 Google 翻译时生效',
                        trailingText: _hostLabel(),
                        showChevron: true,
                        onTap: () => _editEndpoint(context),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 0, 10, 0),
                    child: Text(
                      '翻译会把消息文本发送给所选服务商。需要密钥的服务商请点击条目或右侧编辑按钮填写凭据；凭据只保存在本机配置中。',
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _ProviderBadge extends StatelessWidget {
  const _ProviderBadge({required this.providerId});

  final String providerId;

  @override
  Widget build(BuildContext context) {
    final (icon, color) = _providerVisual(providerId);
    return Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Icon(icon, size: 21, color: color),
    );
  }
}

(IconData, Color) _providerVisual(String id) {
  switch (id) {
    case Translator.deepl:
      return (Icons.auto_awesome_rounded, const Color(0xFF4F6BED));
    case Translator.microsoft:
      return (Icons.grid_view_rounded, const Color(0xFF00A4EF));
    case Translator.yandex:
      return (Icons.language_rounded, const Color(0xFFE53935));
    case Translator.lingocloud:
      return (Icons.cloud_rounded, const Color(0xFF0EA5A4));
    case Translator.youdao:
      return (Icons.menu_book_rounded, const Color(0xFFE04848));
    case Translator.sogou:
      return (Icons.search_rounded, const Color(0xFFF57C00));
    case Translator.baidu:
      return (Icons.pets_rounded, const Color(0xFF2D6CFF));
    case Translator.google:
    default:
      return (Icons.translate_rounded, const Color(0xFF4285F4));
  }
}