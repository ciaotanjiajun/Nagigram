import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/td_account.dart';

class PrivacyPage extends StatefulWidget {
  const PrivacyPage({super.key, required this.state, required this.account});

  final AppState state;
  final TdAccount account;

  @override
  State<PrivacyPage> createState() => _PrivacyPageState();
}

class _PrivacyPageState extends State<PrivacyPage> {
  bool _loading = true;
  bool _applying = false;
  String? _error;
  List<PrivacyCheckItem> _items = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await widget.account.fetchPrivacyChecks();
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  int get _score {
    if (_items.isEmpty) return 0;
    final risky = _items.where((e) => e.supported && e.isPublic).length;
    return (100 - risky * 15).clamp(40, 100);
  }

  String get _summary {
    if (_loading || _items.isEmpty) return '';
    final risky = _items.where((e) => e.supported && e.isPublic).length;
    final supported = _items.where((e) => e.supported).length;
    if (supported == 0) return '当前环境无法读取隐私设置 · 需要已登录的账号。';
    if (risky == 0) return '已查询的 $supported 项隐私设置都没有对「所有人」公开。';
    return '已查询 $supported 项，其中 $risky 项对「所有人」公开，建议改为「联系人」或「不允许」。';
  }

  Future<void> _apply(PrivacyCheckItem item, String ruleType, String label) async {
    if (_applying || !item.supported) return;
    setState(() => _applying = true);
    try {
      if (widget.account.demo) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      } else {
        await widget.account.setPrivacyRule(item.setting, ruleType);
      }
      if (!mounted) return;
      setState(() {
        item.current = label;
        item.isPublic = label == '所有人';
        _applying = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已把「${item.label}」设为：$label')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _applying = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('设置失败：${e.toString().replaceFirst('Exception: ', '')}')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final score = _score;
    return Scaffold(
      appBar: AppBar(
        title: const Text('隐私检测'),
        actions: [
          IconButton(
            tooltip: '重新检测',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 860),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
            children: [
              Container(
                padding: const EdgeInsets.all(22),
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: scheme.primaryContainer.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  children: [
                    Text(
                      _loading ? '—' : '$score',
                      style: TextStyle(fontSize: 44, fontWeight: FontWeight.w900, color: scheme.onPrimaryContainer, height: 1),
                    ),
                    const SizedBox(width: 18),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('隐私评分', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: scheme.onPrimaryContainer)),
                          const SizedBox(height: 6),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: LinearProgressIndicator(
                              value: _loading ? 0 : score / 100,
                              minHeight: 8,
                              backgroundColor: scheme.surface.withValues(alpha: 0.5),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            _loading ? '正在读取隐私设置…' : _summary,
                            style: TextStyle(fontSize: 12.5, height: 1.4, color: scheme.onPrimaryContainer.withValues(alpha: 0.85)),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Center(child: CircularProgressIndicator()),
                ),
              if (_error != null)
                Container(
                  padding: const EdgeInsets.all(14),
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(color: scheme.errorContainer, borderRadius: BorderRadius.circular(14)),
                  child: Text(_error!, style: TextStyle(color: scheme.onErrorContainer, fontSize: 13)),
                ),
              if (!_loading && _items.isNotEmpty)
                for (final item in _items) _buildItem(context, item),
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  '说明：评分是本地演示模型 · 每有一项对「所有人」公开扣 15 分。修改操作直接调用 TDLib 的 setUserPrivacySettingRules；若某设置项在当前 TDLib 版本被移除，会显示「不支持查询」。',
                  style: TextStyle(fontSize: 12, height: 1.5, color: scheme.onSurfaceVariant),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildItem(BuildContext context, PrivacyCheckItem item) {
    final scheme = Theme.of(context).colorScheme;
    final risky = item.supported && item.isPublic;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(18, 14, 12, 14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: risky ? scheme.errorContainer : scheme.secondaryContainer,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              risky ? Icons.warning_amber_rounded : Icons.verified_user_outlined,
              size: 20,
              color: risky ? scheme.onErrorContainer : scheme.onSecondaryContainer,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.label, style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(item.desc, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                const SizedBox(height: 4),
                Text(
                  '当前：${item.current}',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: !item.supported ? scheme.onSurfaceVariant : (risky ? scheme.error : scheme.primary),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (item.supported)
            PopupMenuButton<String>(
              enabled: !_applying,
              tooltip: '修改隐私设置',
              onSelected: (v) {
                if (v == 'allowAll') _apply(item, 'userPrivacySettingRuleAllowAll', '所有人');
                if (v == 'allowContacts') _apply(item, 'userPrivacySettingRuleAllowContacts', '联系人');
                if (v == 'restrictAll') _apply(item, 'userPrivacySettingRuleRestrictAll', '不允许');
              },
              itemBuilder: (context) => const [
                PopupMenuItem(value: 'allowAll', child: Text('所有人')),
                PopupMenuItem(value: 'allowContacts', child: Text('联系人')),
                PopupMenuItem(value: 'restrictAll', child: Text('不允许')),
              ],
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: scheme.outlineVariant),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('修改', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                    Icon(Icons.arrow_drop_down_rounded, size: 18, color: scheme.onSurfaceVariant),
                  ],
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Text('不支持', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
            ),
        ],
      ),
    );
  }
}