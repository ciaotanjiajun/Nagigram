import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/ui/widgets.dart';

void main() {
  testWidgets('一级页面统一标题行从左上 24 · 18 开始且行高 70', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(width: 360, child: AppPageHeader(title: '发现')),
        ),
      ),
    );

    final header = tester.getRect(find.byType(AppPageHeader));
    final title = tester.getRect(find.text('发现'));
    expect(header.height, 70);
    expect(title.left, 24);
    expect(title.top, 22);
  });

  test('聊天 · 联系人 · 发现 · 我的统一使用 AppPageHeader，设置页顶部不显示 Nagigram 文字', () {
    for (final path in [
      'lib/ui/chats_page.dart',
      'lib/ui/contacts_page.dart',
      'lib/ui/discover_page.dart',
      'lib/ui/settings_page.dart',
    ]) {
      final source = File(path).readAsStringSync();
      expect(source.contains('AppPageHeader('), isTrue, reason: path);
    }

    final settings = File('lib/ui/settings_page.dart').readAsStringSync();
    expect(RegExp(r"'Nagigram'").allMatches(settings).length, 1);
    expect(settings.contains("title: 'Nagigram'"), isTrue);
  });
}
