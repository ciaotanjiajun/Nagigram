import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/ui/brand_mark.dart';
import 'package:telegram_client/ui/theme.dart';

void main() {
  test('应用内顶栏与桌面侧栏不放 BrandMark，关于行与登录页保留', () {
    final home = File('lib/ui/home_page.dart').readAsStringSync();
    expect(home.contains('BrandMark'), isFalse);
    expect(home.contains('NavigationRail('), isTrue);

    final settings = File('lib/ui/settings_page.dart').readAsStringSync();
    expect(RegExp(r'BrandMark\s*\(').allMatches(settings).length, 1);
    expect(settings.contains('BrandMark(size: 38, circle: true)'), isTrue);
    expect(RegExp(r"'Nagigram'").allMatches(settings).length, 1);
    expect(settings.contains("title: 'Nagigram'"), isTrue);

    final login = File('lib/ui/login_page.dart').readAsStringSync();
    expect(login.contains('BrandMark(size: 56)'), isTrue);
  });

  testWidgets('圆形 BrandMark 使用中性灰圆底与主题色纸飞机', (tester) async {
    final theme = buildAppTheme(Brightness.light);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: const Scaffold(
          body: Center(child: BrandMark(size: 38, circle: true)),
        ),
      ),
    );

    final scheme = theme.colorScheme;
    final box = tester.widget<DecoratedBox>(
      find.descendant(
        of: find.byType(BrandMark),
        matching: find.byType(DecoratedBox),
      ),
    );
    final decoration = box.decoration as BoxDecoration;
    expect(decoration.color, scheme.surfaceContainerHighest);
    expect(decoration.shape, BoxShape.circle);

    final filtered = tester.widget<ColorFiltered>(
      find.descendant(
        of: find.byType(BrandMark),
        matching: find.byType(ColorFiltered),
      ),
    );
    expect(
      filtered.colorFilter,
      ColorFilter.mode(scheme.primary, BlendMode.srcIn),
    );
  });
}
