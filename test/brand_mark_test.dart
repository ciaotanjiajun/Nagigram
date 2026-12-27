import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/ui/brand_mark.dart';
import 'package:telegram_client/ui/theme.dart';

void main() {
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