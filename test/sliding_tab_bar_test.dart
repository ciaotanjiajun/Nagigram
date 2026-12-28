import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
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
    expect(
      initialBar.controller?.animationDuration,
      const Duration(milliseconds: 220),
    );
    expect(initialBar.labelPadding, const EdgeInsets.symmetric(horizontal: 2));
    expect(initialBar.dividerColor, Colors.transparent);
    expect(initialBar.dividerHeight, 0);
    expect(initialBar.splashFactory, same(NoSplash.splashFactory));
    expect(initialBar.splashBorderRadius, BorderRadius.circular(10));

    final overlayColor = initialBar.overlayColor;
    expect(overlayColor, isNotNull);
    for (final states in <Set<WidgetState>>[
      const {},
      const {WidgetState.hovered},
      const {WidgetState.focused},
      const {WidgetState.pressed},
      const {WidgetState.dragged},
      const {WidgetState.selected},
      const {WidgetState.disabled},
      const {WidgetState.hovered, WidgetState.focused, WidgetState.pressed},
    ]) {
      expect(
        overlayColor!.resolve(states),
        Colors.transparent,
        reason: '状态 $states 不应出现按压高亮或悬停亮块',
      );
    }

    final scheme = Theme.of(tester.element(tabBarFinder)).colorScheme;
    final indicator = initialBar.indicator! as BoxDecoration;
    expect(indicator.color, scheme.primaryContainer);
    expect(indicator.borderRadius, BorderRadius.circular(10));
    expect(initialBar.labelColor, scheme.onPrimaryContainer);
    expect(initialBar.unselectedLabelColor, scheme.onSurfaceVariant);
    expect(initialBar.labelStyle?.fontSize, 12.5);
    expect(initialBar.labelStyle?.fontWeight, FontWeight.w700);
    expect(initialBar.unselectedLabelStyle?.fontSize, 12.5);
    expect(initialBar.unselectedLabelStyle?.fontWeight, FontWeight.w500);

    final tabWidgets = tester
        .widgetList<Tab>(
          find.descendant(of: tabBarFinder, matching: find.byType(Tab)),
        )
        .toList();
    expect(tabWidgets, hasLength(tabs.length));
    expect(tabWidgets.every((tab) => tab.height == 32), isTrue);

    final tabWells = tester
        .widgetList<InkWell>(
          find.descendant(of: tabBarFinder, matching: find.byType(InkWell)),
        )
        .toList();
    expect(tabWells, hasLength(tabs.length));
    for (final well in tabWells) {
      expect(well.overlayColor?.resolve(const {}), Colors.transparent);
      expect(
        well.overlayColor?.resolve(const {WidgetState.pressed}),
        Colors.transparent,
      );
      expect(
        well.overlayColor?.resolve(const {WidgetState.focused}),
        Colors.transparent,
      );
      expect(
        well.overlayColor?.resolve(const {WidgetState.hovered}),
        Colors.transparent,
      );
      expect(well.splashFactory, same(NoSplash.splashFactory));
    }

    await tester.tap(find.text('频道'));
    await tester.pumpAndSettle();
    expect(index, 4);
    final movedBar = tester.widget<TabBar>(tabBarFinder);
    expect(movedBar.controller?.index, 4);
  });

  testWidgets('SlidingTabBar 在窄屏、1.3 倍字体、浅深色下无文字偏移与裁切', (tester) async {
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
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(textScale)),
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
              reason:
                  '$brightness ${width.toInt()}dp x$textScale '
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

  testWidgets('SlidingTabBar 点击 · 长按 · 连点 · 悬停 · 键盘聚焦均无高亮与水波纹', (tester) async {
    var index = 0;
    final changes = <int>[];
    const tabs = ['全部', '未读', '私聊', '群组', '频道'];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Center(
              child: SizedBox(
                width: 316,
                child: SlidingTabBar(
                  tabs: tabs,
                  index: index,
                  onChanged: (i) {
                    changes.add(i);
                    setState(() => index = i);
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final barFinder = find.byType(SlidingTabBar);
    final tabBarFinder = find.descendant(
      of: barFinder,
      matching: find.byType(TabBar),
    );
    final inkWellFinder = find.descendant(
      of: tabBarFinder,
      matching: find.byType(InkWell),
    );

    void expectTransparentInk() {
      final wells = tester.widgetList<InkWell>(inkWellFinder).toList();
      expect(wells, hasLength(tabs.length));
      for (final well in wells) {
        expect(well.overlayColor?.resolve(const {}), Colors.transparent);
        expect(
          well.overlayColor?.resolve(const {WidgetState.pressed}),
          Colors.transparent,
        );
        expect(
          well.overlayColor?.resolve(const {WidgetState.focused}),
          Colors.transparent,
        );
        expect(
          well.overlayColor?.resolve(const {WidgetState.hovered}),
          Colors.transparent,
        );
        expect(well.splashFactory, same(NoSplash.splashFactory));
      }
    }

    expectTransparentInk();

    await tester.tap(find.text('未读'));
    await tester.pump();
    expect(changes, [1]);
    expectTransparentInk();
    await tester.pumpAndSettle();

    await tester.tap(find.text('私聊'));
    await tester.pump(const Duration(milliseconds: 30));
    await tester.tap(find.text('群组'));
    await tester.pump(const Duration(milliseconds: 30));
    await tester.tap(find.text('频道'));
    await tester.pumpAndSettle();
    expect(index, 4);
    expect(changes, [1, 2, 3, 4]);
    expect(tester.widget<TabBar>(tabBarFinder).controller?.index, 4);
    expectTransparentInk();

    await tester.longPress(find.text('全部'));
    await tester.pumpAndSettle();
    expect(index, 0);
    expectTransparentInk();

    final mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      pointer: 7,
    );
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('未读')));
    await tester.pump();
    expectTransparentInk();
    expect(index, 0);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus, isNotNull);
    expectTransparentInk();
    for (var i = 0; i < tabs.length + 1; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expectTransparentInk();
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expectTransparentInk();
    expect(tester.takeException(), isNull);
  });
}
