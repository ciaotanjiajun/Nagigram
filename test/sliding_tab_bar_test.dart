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
    final seg = (316 - 2 - 8) / 5;
    final first = tester.widget<AnimatedPositioned>(find.byType(AnimatedPositioned));
    expect(first.left, 0.0);
    expect(first.width, closeTo(seg, 0.001));
    final thumbFinder = find.byKey(const ValueKey('sliding-tab-thumb'));
    final firstThumb = tester.getRect(thumbFinder);
    final barRect = tester.getRect(find.byType(SlidingTabBar));
    expect(firstThumb.center.dx, closeTo(barRect.left + 1 + 4 + seg / 2, 0.01));
    expect(firstThumb.center.dx, closeTo(tester.getCenter(find.text('全部')).dx, 0.05));

    await tester.tap(find.text('频道'));
    await tester.pump();
    final moved = tester.widget<AnimatedPositioned>(find.byType(AnimatedPositioned));
    expect(moved.left, closeTo(4 * seg, 0.001));
    await tester.pumpAndSettle();
    expect(index, 4);
    final lastThumb = tester.getRect(find.byKey(const ValueKey('sliding-tab-thumb')));
    expect(lastThumb.center.dx, closeTo(barRect.left + 1 + 4 + 4 * seg + seg / 2, 0.01));
    expect(lastThumb.center.dx, closeTo(tester.getCenter(find.text('频道')).dx, 0.05));
  });
}