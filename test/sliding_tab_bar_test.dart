import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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
    expect(initialBar.indicatorWeight, 0);
    expect(initialBar.indicatorPadding, EdgeInsets.zero);
    expect(initialBar.indicatorSize, TabBarIndicatorSize.tab);
    expect(initialBar.isScrollable, isFalse);
    expect(initialBar.controller?.index, 0);

    await tester.tap(find.text('频道'));
    await tester.pumpAndSettle();
    expect(index, 4);
    final movedBar = tester.widget<TabBar>(tabBarFinder);
    expect(movedBar.controller?.index, 4);
  });

  testWidgets('SlidingTabBar 在窄屏、1.3 倍字体、浅深色下无文字偏移与裁切', (
    tester,
  ) async {
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    const tabs = ['全部', '未读', '私聊', '群组', '频道'];
    for (final brightness in Brightness.values) {
      for (final width in const [320.0, 360.0, 412.0]) {
        for (final textScale in const [1.0, 1.3]) {
          tester.view.physicalSize = Size(width, 800);
          tester.view.devicePixelRatio = 1.0;
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(brightness),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(textScale),
                ),
                child: child!,
              ),
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: width - 32,
                    child: SlidingTabBar(
                      tabs: tabs,
                      index: 0,
                      onChanged: (_) {},
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          final barFinder = find.descendant(
            of: find.byType(SlidingTabBar),
            matching: find.byType(TabBar),
          );
          final bar = tester.widget<TabBar>(barFinder);
          expect(bar.indicatorWeight, 0);
          expect(bar.indicatorPadding, EdgeInsets.zero);
          final barRect = tester.getRect(barFinder);
          for (final label in tabs) {
            final finder = find.descendant(
              of: find.byType(SlidingTabBar),
              matching: find.text(label),
            );
            final textRect = tester.getRect(finder);
            expect(
              (textRect.center.dy - barRect.center.dy).abs(),
              lessThanOrEqualTo(0.5),
              reason: '$brightness ${width.toInt()}dp x$textScale '
                  '「$label」垂直中心偏移超过 0.5dp',
            );
            expect(textRect.top, greaterThanOrEqualTo(barRect.top - 0.5));
            expect(textRect.bottom, lessThanOrEqualTo(barRect.bottom + 0.5));
            final paragraph = tester.renderObject<RenderParagraph>(finder);
            expect(paragraph.didExceedMaxLines, isFalse);
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        }
      }
    }
  });
}