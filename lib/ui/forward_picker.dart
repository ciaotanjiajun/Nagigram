import 'package:flutter/material.dart';

import '../core/td_account.dart';
import 'widgets.dart';

/// 转发目标。收藏夹固定排在第一位，其余会话按最近消息倒序排列。
class ForwardTarget {
  const ForwardTarget({
    required this.id,
    required this.title,
    required this.typeLabel,
    required this.photoPath,
    required this.lastDate,
    this.isSaved = false,
  });

  final int id;
  final String title;
  final String typeLabel;
  final String photoPath;
  final int lastDate;
  final bool isSaved;

  String get searchText => isSaved
      ? '$title 收藏夹 收藏 已保存的消息 saved messages'.toLowerCase()
      : '$title $typeLabel'.toLowerCase();
}

List<ForwardTarget> buildForwardTargets(TdAccount account) {
  final savedId = account.savedMessagesChatId;
  final result = <ForwardTarget>[
    if (savedId != 0)
      ForwardTarget(
        id: savedId,
        title: '收藏夹',
        typeLabel: '已保存的消息',
        photoPath: '',
        lastDate: 0,
        isSaved: true,
      ),
  ];
  final chats =
      account.chats.values
          .where((c) => c.id != savedId && c.id != account.meId)
          .map(
            (c) => ForwardTarget(
              id: c.id,
              title: c.title.isEmpty ? '未命名会话' : c.title,
              typeLabel: c.typeLabel,
              photoPath: c.photoPath,
              lastDate: c.lastDate,
            ),
          )
          .toList()
        ..sort((a, b) => b.lastDate.compareTo(a.lastDate));
  result.addAll(chats);
  return result;
}

List<ForwardTarget> filterForwardTargets(
  List<ForwardTarget> targets,
  String query,
) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return targets;
  return targets.where((t) => t.searchText.contains(q)).toList();
}

Future<int?> showForwardTargetPicker(BuildContext context, TdAccount account) {
  final targets = buildForwardTargets(account);
  if (targets.isEmpty) return Future<int?>.value();
  return showDialog<int>(
    context: context,
    builder: (ctx) => _ForwardPickerDialog(targets: targets),
  );
}

class _ForwardPickerDialog extends StatefulWidget {
  const _ForwardPickerDialog({required this.targets});

  final List<ForwardTarget> targets;

  @override
  State<_ForwardPickerDialog> createState() => _ForwardPickerDialogState();
}

class _ForwardPickerDialogState extends State<_ForwardPickerDialog> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final filtered = filterForwardTargets(widget.targets, _query);
    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
      contentPadding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      title: const Text('转发到'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: SizedBox(
          height: 440,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: TextField(
                  controller: _searchCtrl,
                  onChanged: (v) => setState(() => _query = v),
                  decoration: InputDecoration(
                    hintText: '搜索会话或收藏夹',
                    prefixIcon: const Icon(Icons.search_rounded, size: 20),
                    isDense: true,
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清除',
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _query = '');
                            },
                            icon: const Icon(Icons.close_rounded, size: 18),
                          ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              const Divider(height: 1),
              Expanded(
                child: filtered.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.search_off_rounded,
                              size: 40,
                              color: scheme.outline,
                            ),
                            const SizedBox(height: 10),
                            const Text(
                              '没有匹配的会话',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      )
                    : ListView.builder(
                        key: const ValueKey('forward-target-list'),
                        itemCount: filtered.length,
                        itemBuilder: (_, i) {
                          final target = filtered[i];
                          return ListTile(
                            leading: target.isSaved
                                ? CircleAvatar(
                                    radius: 18,
                                    backgroundColor:
                                        scheme.surfaceContainerHighest,
                                    child: Icon(
                                      Icons.bookmark_rounded,
                                      size: 20,
                                      color: scheme.primary,
                                    ),
                                  )
                                : CircleAvatarName(
                                    name: target.title,
                                    size: 36,
                                    imagePath: target.photoPath,
                                  ),
                            title: Text(
                              target.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(target.typeLabel),
                            onTap: () => Navigator.of(context).pop(target.id),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
      ],
    );
  }
}
