import 'package:flutter/material.dart';

import '../core/profile_models.dart';
import '../core/td_account.dart';

class BlockedUsersPage extends StatefulWidget {
  const BlockedUsersPage({super.key, required this.account});

  final TdAccount account;

  @override
  State<BlockedUsersPage> createState() => _BlockedUsersPageState();
}

class _BlockedUsersPageState extends State<BlockedUsersPage> {
  bool _loading = true;
  final Set<int> _busy = <int>{};
  List<TgBlockedUser> _users = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final users = await widget.account.fetchBlockedUsers();
    if (!mounted) return;
    setState(() {
      _users = users;
      _loading = false;
    });
  }

  Future<void> _unblock(TgBlockedUser user) async {
    if (_busy.contains(user.userId)) return;
    setState(() => _busy.add(user.userId));
    final ok = await widget.account.setUserBlocked(user.userId, false);
    if (!mounted) return;
    setState(() => _busy.remove(user.userId));
    if (ok) {
      setState(() => _users = _users.where((e) => e.userId != user.userId).toList());
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已解除对 ${user.name} 的拉黑')),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(widget.account.lastError ?? '解除拉黑失败')),
      );
    }
  }

  String _dateLabel(int seconds) {
    if (seconds <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} 拉黑';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('黑名单')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _users.isEmpty
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(24, 120, 24, 24),
                    children: [
                      Icon(Icons.block_outlined, size: 56, color: scheme.outline),
                      const SizedBox(height: 12),
                      Text(
                        '黑名单为空',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '在私聊资料页拉黑用户后，会显示在这里。',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  )
                : ListView.separated(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.all(16),
                    itemCount: _users.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (context, index) {
                      final user = _users[index];
                      final initial = user.name.trim().isEmpty
                          ? '?'
                          : user.name.trim().characters.first;
                      final busy = _busy.contains(user.userId);
                      final dateLabel = _dateLabel(user.blockedAt);
                      return Card(
                        elevation: 0,
                        color: scheme.surfaceContainerLow,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: ListTile(
                          leading: CircleAvatar(child: Text(initial)),
                          title: Text(user.name),
                          subtitle: Text(
                            [user.username, dateLabel]
                                .where((e) => e.isNotEmpty)
                                .join(' · '),
                          ),
                          trailing: TextButton(
                            onPressed: busy ? null : () => _unblock(user),
                            child: busy
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  )
                                : const Text('解除拉黑'),
                          ),
                        ),
                      );
                    },
                  ),
      ),
    );
  }
}
