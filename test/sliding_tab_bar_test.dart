import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/ui/theme.dart';
import 'package:telegram_client/ui/widgets.dart';

void main() {
  testWidgets('SlidingTabBar slides indicator and reports selected tab', (tester) async {
    var index = 0;
    const tabs = ['全部', '未读', '私聊', '群组', '频道'];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Center(
              child: SizedBox(
                width: 316,
                child: SlidingTabBar(
                  tabs: tabs,
                  index: index,
                  onChanged: (i) => setState(() => index = i),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('全部'), findsOneWidget);
    expect(find.text('频道'), findsOneWidget);
    final first = tester.widget<AnimatedPositioned>(find.byType(AnimatedPositioned));
    expect(first.left, 4.0);
    expect(first.width, closeTo((316 - 8) / 5, 0.001));

    await tester.tap(find.text('频道'));
    await tester.pump();
    final moved = tester.widget<AnimatedPositioned>(find.byType(AnimatedPositioned));
    expect(moved.left, closeTo(4 + 4 * (316 - 8) / 5, 0.001));
    await tester.pumpAndSettle();
    expect(index, 4);
  });
}