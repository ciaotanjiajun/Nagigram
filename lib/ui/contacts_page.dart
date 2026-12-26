import 'dart:async';

import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/td_account.dart';
import 'widgets.dart';

/// 联系人：按私聊会话展示联系人与头像，点按直接进入会话。
class ContactsPage extends StatefulWidget {
  const ContactsPage({super.key, required this.account, required this.onOpenChat});

  final TdAccount account;
  final ValueChanged<int> onOpenChat;

  @override
  State<ContactsPage> createState() => _ContactsPageState();
}

class _ContactsPageState extends State<ContactsPage> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<TgChat> _contacts(TdAccount acc) {
    final q = _query.trim().toLowerCase();
    final list = acc.chats.values
        .where((c) => c.isPrivate && c.id != acc.meId)
        .where((c) => q.isEmpty || c.title.toLowerCase().contains(q))
        .toList();
    list.sort((a, b) {
      final byTitle = a.title.toLowerCase().compareTo(b.title.toLowerCase());
      if (byTitle != 0) return byTitle;
      return a.id.compareTo(b.id);
    });
    return list;
  }

  void _open(TgChat chat) {
    if (chat.photoFileId > 0 && chat.photoPath.isEmpty && !chat.photoRequested) {
      unawaited(widget.account.downloadAvatar(chat));
    }
    widget.onOpenChat(chat.id);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: widget.account,
      builder: (context, _) {
        final contacts = _contacts(widget.account);
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 18, 16, 10),
              child: Row(
                children: [
                  const Text('联系人', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
                  const Spacer(),
                  Text('${contacts.length} 位', style: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant)),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: TextField(
                controller: _searchCtrl,
                onChanged: (v) => setState(() => _query = v),
                decoration: InputDecoration(
                  hintText: '搜索联系人',
                  prefixIcon: const Icon(Icons.search_rounded, size: 21),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清除',
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() => _query = '');
                          },
                          icon: const Icon(Icons.close_rounded, size: 19),
                        ),
                ),
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: contacts.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.people_outline_rounded, size: 48, color: scheme.outline),
                          const SizedBox(height: 12),
                          Text(
                            _query.trim().isEmpty ? '暂无联系人' : '没有匹配的联系人',
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                          ),
                        ],
                      ),
                    )
                  : Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 760),
                        child: ListView.separated(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          itemCount: contacts.length,
                          separatorBuilder: (_, __) => const Divider(height: 1, indent: 72),
                          itemBuilder: (context, index) {
                            final chat = contacts[index];
                            if (chat.photoFileId > 0 &&
                                chat.photoPath.isEmpty &&
                                !chat.photoRequested &&
                                !chat.photoLoading) {
                              unawaited(widget.account.downloadAvatar(chat));
                            }
                            return ListTile(
                              contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                              leading: CircleAvatarName(
                                name: chat.title.isEmpty ? '?' : chat.title,
                                size: 44,
                                imagePath: chat.photoPath,
                              ),
                              title: Text(
                                chat.title.isEmpty ? '未命名联系人' : chat.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                              ),
                              onTap: () => _open(chat),
                            );
                          },
                        ),
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }
}