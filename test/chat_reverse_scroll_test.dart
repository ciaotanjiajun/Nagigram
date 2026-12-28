import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/ui/chat_view.dart';

void main() {
  testWidgets('reverse list keeps visible history stable on new message', (
    tester,
  ) async {
    final controller = ScrollController();
    final items = List.generate(20, (i) => '${i + 1}');
    late StateSetter rebuildHost;

    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            rebuildHost = setState;
            final indexByLabel = <String, int>{
              for (var index = 0; index < items.length; index++)
                items[index]: index,
            };
            return Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 300,
                height: 400,
                child: ListView.custom(
                  controller: controller,
                  reverse: true,
                  childrenDelegate: SliverChildBuilderDelegate(
                    (_, i) {
                      final label = items[items.length - 1 - i];
                      return SizedBox(
                        key: ValueKey<String>(label),
                        height: 50,
                        child: Text(label),
                      );
                    },
                    childCount: items.length,
                    findChildIndexCallback: (key) {
                      if (key is! ValueKey<String>) return null;
                      final dataIndex = indexByLabel[key.value];
                      if (dataIndex == null) return null;
                      return items.length - 1 - dataIndex;
                    },
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
    controller.jumpTo(200);
    await tester.pump();

    Map<String, double> visiblePositions() {
      final result = <String, double>{};
      for (final element in find.byType(Text).evaluate()) {
        final box = element.renderObject! as RenderBox;
        final y = box.localToGlobal(Offset.zero).dy;
        if (y >= 0 && y < 400) {
          result[(element.widget as Text).data!] = y;
        }
      }
      return result;
    }

    final before = visiblePositions();
    final oldMaxExtent = controller.position.maxScrollExtent;
    rebuildHost(() => items.add('21'));
    await tester.pump();

    final newMaxExtent = controller.position.maxScrollExtent;
    controller.jumpTo(
      chatReversePreservedOffset(
        oldOffset: 200,
        extentDelta: newMaxExtent - oldMaxExtent,
        newMaxScrollExtent: newMaxExtent,
      ),
    );
    await tester.pump();

    final after = visiblePositions();
    for (final entry in before.entries) {
      expect(
        after.containsKey(entry.key),
        isTrue,
        reason: '${entry.key} missing',
      );
      expect(
        after[entry.key]!,
        closeTo(entry.value, 0.1),
        reason: '${entry.key} shifted',
      );
    }
  });
}
