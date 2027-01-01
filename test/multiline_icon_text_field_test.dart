import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/ui/theme.dart';
import 'package:telegram_client/ui/widgets.dart';

void main() {
  testWidgets('多行简介输入框保留图标并与首行文字对齐', (tester) async {
    final ctrl = TextEditingController();
    addTearDown(ctrl.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 420,
              child: MultilineIconTextField(
                controller: ctrl,
                labelText: '简介',
                icon: Icons.notes_rounded,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final iconFinder = find.byIcon(Icons.notes_rounded);
    final labelFinder = find.text('简介');
    final editableFinder = find.byType(EditableText);
    expect(iconFinder, findsOneWidget);
    expect(labelFinder, findsOneWidget);

    // 空态：图标与内联标签同高。
    final iconCenter = tester.getCenter(iconFinder).dy;
    final labelCenter = tester.getCenter(labelFinder).dy;
    expect((iconCenter - labelCenter).abs(), lessThanOrEqualTo(1.0));

    // 聚焦态：标签浮起，图标仍与输入首行同高。
    await tester.enterText(find.byType(TextField), '测试简介');
    await tester.pumpAndSettle();
    final focusedIconCenter = tester.getCenter(iconFinder).dy;
    final editableTop = tester.getRect(editableFinder).top;
    expect(
      (focusedIconCenter - (editableTop + 12)).abs(),
      lessThanOrEqualTo(1.0),
    );

    // 失焦有内容态：标签继续浮起，图标保持与首行文字同高。
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final filledIconCenter = tester.getCenter(iconFinder).dy;
    final filledEditableTop = tester.getRect(editableFinder).top;
    expect(
      (filledIconCenter - (filledEditableTop + 12)).abs(),
      lessThanOrEqualTo(1.0),
    );
  });
}
