import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/ui/widgets.dart';

void main() {
  testWidgets('HorizontalSwipeListener maps left/right swipes to +1/-1', (
    tester,
  ) async {
    final deltas = <int>[];
    var starts = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HorizontalSwipeListener(
            onSwipeStart: () => starts++,
            onSwipe: deltas.add,
            child: const SizedBox.expand(
              child: ColoredBox(color: Colors.black),
            ),
          ),
        ),
      ),
    );

    await tester.drag(
      find.byType(HorizontalSwipeListener),
      const Offset(-120, 0),
    );
    await tester.pump();
    expect(deltas, [1]);
    expect(starts, 1);

    await tester.drag(
      find.byType(HorizontalSwipeListener),
      const Offset(120, 0),
    );
    await tester.pump();
    expect(deltas, [1, -1]);
    expect(starts, 2);

    // 垂直滚动占优与位移不足都不触发切换。
    await tester.drag(
      find.byType(HorizontalSwipeListener),
      const Offset(-120, 160),
    );
    await tester.pump();
    await tester.drag(
      find.byType(HorizontalSwipeListener),
      const Offset(-40, 0),
    );
    await tester.pump();
    expect(deltas, [1, -1]);

    // 桌面鼠标拖选文本不触发页签切换。
    final mouse = await tester.startGesture(
      const Offset(200, 200),
      kind: PointerDeviceKind.mouse,
    );
    await mouse.moveBy(const Offset(-140, 0));
    await mouse.up();
    await tester.pump();
    expect(deltas, [1, -1]);
  });

  testWidgets('SwipeEdgeHandle keeps nested index and length', (tester) async {
    final handle = SwipeEdgeHandle();
    expect(handle.active, isFalse);
    expect(handle.length, 1);
    handle.update(index: 2, length: 5);
    expect(handle.active, isTrue);
    expect(handle.index, 2);
    expect(handle.length, 5);
  });
}
