import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/models.dart';
import '../core/td_account.dart';
import 'widgets.dart';

/// 联系人：展示 Telegram 联系人，支持搜索、新建与删除，点按直接进入会话。
class ContactsPage extends StatefulWidget {
  const ContactsPage({
    super.key,
    required this.account,
    required this.onOpenChat,
  });

  final TdAccount account;
  final ValueChanged<int> onOpenChat;

  @override
  State<ContactsPage> createState() => _ContactsPageState();
}

class _ContactsPageState extends State<ContactsPage> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    unawaited(widget.account.loadContacts());
  }

  @override
  void didUpdateWidget(covariant ContactsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.account != widget.account) {
      unawaited(widget.account.loadContacts());
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Iterable<TgChat> _contactSource(TdAccount acc) {
    return acc.contactChatIds
        .map((id) => acc.chats[id])
        .whereType<TgChat>()
        .where((c) => c.id != acc.savedMessagesChatId);
  }

  List<TgChat> _contacts(TdAccount acc) {
    final q = _query.trim().toLowerCase();
    final list = _contactSource(acc)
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
    if (chat.photoFileId > 0 &&
        chat.photoPath.isEmpty &&
        !chat.photoRequested) {
      unawaited(widget.account.downloadAvatar(chat));
    }
    widget.onOpenChat(chat.id);
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _addContact() async {
    final result = await showDialog<(String, String, String)>(
      context: context,
      builder: (ctx) => const _AddContactDialog(),
    );
    if (result == null || !mounted) return;
    final (phone, firstName, lastName) = result;
    final id = await widget.account.addContactByPhone(
      phone: phone,
      firstName: firstName,
      lastName: lastName,
    );
    if (!mounted) return;
    if (id == null) {
      _snack(widget.account.lastError ?? '添加联系人失败');
      return;
    }
    _snack('联系人已添加');
    widget.onOpenChat(id);
  }

  Future<void> _removeContact(TgChat chat) async {
    final name = chat.title.isEmpty ? '未命名联系人' : chat.title;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除联系人'),
        content: Text('确定从联系人列表移除「$name」？不会删除聊天记录。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final removed = await widget.account.removeContactByChat(chat.id);
    if (!mounted) return;
    _snack(removed ? '已删除联系人' : widget.account.lastError ?? '删除联系人失败');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: widget.account,
      builder: (context, _) {
        final acc = widget.account;
        final contacts = _contacts(acc);
        final loading =
            acc.contactsLoading && !acc.contactsLoaded && contacts.isEmpty;
        return Column(
          children: [
            AppPageHeader(
              title: '联系人',
              trailing: [
                Text(
                  '${contacts.length} 位',
                  style: TextStyle(
                    fontSize: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  key: const ValueKey('add-contact-button'),
                  onPressed: _addContact,
                  icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
                  label: const Text('新建'),
                ),
              ],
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
            if (acc.contactsError != null && contacts.isNotEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                color: scheme.errorContainer.withValues(alpha: 0.45),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        acc.contactsError!,
                        style: TextStyle(fontSize: 12, color: scheme.error),
                      ),
                    ),
                    TextButton(
                      onPressed: () => acc.loadContacts(force: true),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: loading
                  ? const Center(child: CircularProgressIndicator())
                  : contacts.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.people_outline_rounded,
                              size: 48,
                              color: scheme.outline,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              _query.trim().isEmpty ? '暂无联系人' : '没有匹配的联系人',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            if (_query.trim().isEmpty &&
                                acc.contactsError != null) ...[
                              const SizedBox(height: 6),
                              Text(
                                acc.contactsError!,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: scheme.error,
                                ),
                              ),
                              const SizedBox(height: 10),
                              TextButton(
                                onPressed: () => acc.loadContacts(force: true),
                                child: const Text('重试'),
                              ),
                            ] else if (_query.trim().isEmpty) ...[
                              const SizedBox(height: 6),
                              Text(
                                '点右上角「新建」添加联系人',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: () => acc.loadContacts(force: true),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 760),
                          child: ListView.separated(
                            physics: const AlwaysScrollableScrollPhysics(),
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            itemCount: contacts.length,
                            separatorBuilder: (_, __) =>
                                const Divider(height: 1, indent: 72),
                            itemBuilder: (context, index) {
                              final chat = contacts[index];
                              final statusText = acc.contactStatusText(chat.id);
                              if (chat.photoFileId > 0 &&
                                  chat.photoPath.isEmpty &&
                                  !chat.photoRequested &&
                                  !chat.photoLoading) {
                                unawaited(acc.downloadAvatar(chat));
                              }
                              return ListTile(
                                contentPadding: const EdgeInsets.fromLTRB(
                                  20,
                                  4,
                                  8,
                                  4,
                                ),
                                leading: CircleAvatarName(
                                  name: chat.title.isEmpty ? '?' : chat.title,
                                  size: 44,
                                  imagePath: chat.photoPath,
                                ),
                                title: Text(
                                  chat.title.isEmpty ? '未命名联系人' : chat.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                subtitle: statusText.isEmpty
                                    ? null
                                    : Text(
                                        statusText,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13,
                                          color: scheme.onSurfaceVariant,
                                        ),
                                      ),
                                onTap: () => _open(chat),
                                trailing: PopupMenuButton<String>(
                                  popUpAnimationStyle:
                                      AnimationStyle.noAnimation,
                                  tooltip: '联系人操作',
                                  onSelected: (value) {
                                    if (value == 'delete') {
                                      unawaited(_removeContact(chat));
                                    }
                                  },
                                  itemBuilder: (_) => [
                                    PopupMenuItem<String>(
                                      value: 'delete',
                                      child: Row(
                                        children: [
                                          Icon(
                                            Icons.person_remove_outlined,
                                            size: 20,
                                            color: scheme.error,
                                          ),
                                          const SizedBox(width: 10),
                                          Text(
                                            '删除联系人',
                                            style: TextStyle(
                                              color: scheme.error,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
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

class _AddContactDialog extends StatefulWidget {
  const _AddContactDialog();

  @override
  State<_AddContactDialog> createState() => _AddContactDialogState();
}

class _AddContactDialogState extends State<_AddContactDialog> {
  final _formKey = GlobalKey<FormState>();
  final _phoneCtrl = TextEditingController();
  final _firstCtrl = TextEditingController();
  final _lastCtrl = TextEditingController();

  @override
  void dispose() {
    _phoneCtrl.dispose();
    _firstCtrl.dispose();
    _lastCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    if (_formKey.currentState?.validate() != true) return;
    Navigator.of(context).pop((
      _phoneCtrl.text.trim(),
      _firstCtrl.text.trim(),
      _lastCtrl.text.trim(),
    ));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('新建联系人'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                key: const ValueKey('contact-phone-field'),
                controller: _phoneCtrl,
                autofocus: true,
                keyboardType: TextInputType.phone,
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9+\-\s()]')),
                ],
                decoration: const InputDecoration(
                  labelText: '手机号',
                  hintText: '含国家代码，如 +86 138 0000 0000',
                ),
                validator: (v) {
                  if (!isValidContactPhone(v ?? '')) {
                    return '请输入有效手机号，包含国家代码';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 10),
              TextFormField(
                key: const ValueKey('contact-first-name-field'),
                controller: _firstCtrl,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(labelText: '名字'),
              ),
              const SizedBox(height: 10),
              TextFormField(
                key: const ValueKey('contact-last-name-field'),
                controller: _lastCtrl,
                textInputAction: TextInputAction.done,
                onFieldSubmitted: (_) => _submit(),
                decoration: const InputDecoration(labelText: '姓氏'),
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
        FilledButton(
          key: const ValueKey('contact-submit-button'),
          onPressed: _submit,
          child: const Text('添加'),
        ),
      ],
    );
  }
}
