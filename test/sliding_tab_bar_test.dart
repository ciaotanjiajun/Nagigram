import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/ui/theme.dart';
import 'package:telegram_client/ui/widgets.dart';

void main() {
  testWidgets('SlidingTabBar uses Material TabBar and reports selected tab', (
    tester,
  ) async {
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
    final tabBarFinder = find.byType(TabBar);
    expect(tabBarFinder, findsOneWidget);
    expect(find.byType(AnimatedPositioned), findsNothing);
    final initialBar = tester.widget<TabBar>(tabBarFinder);
    expect(initialBar.indicator, isA<BoxDecoration>());
    expect(initialBar.controller?.index, 0);

    await tester.tap(find.text('频道'));
    await tester.pumpAndSettle();
    expect(index, 4);
    final movedBar = tester.widget<TabBar>(tabBarFinder);
    expect(movedBar.controller?.index, 4);
  });
}