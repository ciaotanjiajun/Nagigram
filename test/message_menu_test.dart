import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/ui/message_menu.dart';

void main() {
  testWidgets('长按菜单整张卡片统一淡入，菜单项不逐项出现', (tester) async {
    String? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () async {
                  picked = await showMessageActionMenu(
                    context: context,
                    overlaySize: const Size(400, 800),
                    position: placeMessageMenu(
                      overlaySize: const Size(400, 800),
                      anchor: const Offset(200, 400),
                      itemCount: 3,
                    ),
                    items: const [
                      MessageActionItem(
                        value: 'copy',
                        label: '复制全文',
                        icon: Icons.copy_rounded,
                      ),
                      MessageActionItem(
                        value: 'reply',
                        label: '回复',
                        icon: Icons.reply_rounded,
                      ),
                      MessageActionItem(
                        value: 'delete',
                        label: '删除',
                        icon: Icons.delete_outline_rounded,
                        destructive: true,
                      ),
                    ],
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));

    expect(
      find.byKey(const ValueKey('message-action-menu-card')),
      findsOneWidget,
    );
    // 整张卡片只有一个整体过渡，卡片内部不存在逐项 FadeTransition。
    final transition = find.byKey(
      const ValueKey('message-action-menu-transition'),
    );
    expect(transition, findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('message-action-menu-card')),
        matching: find.byType(FadeTransition),
      ),
      findsNothing,
    );
    final fade = tester.widget<FadeTransition>(transition);
    expect(fade.opacity.value, greaterThan(0));
    expect(fade.opacity.value, lessThan(1));
    // 动画进行到一半时，所有菜单项已经同时存在并可见。
    for (final label in ['复制全文', '回复', '删除']) {
      expect(find.text(label), findsOneWidget);
    }

    await tester.tap(find.byKey(const ValueKey('message-action-reply')));
    await tester.pumpAndSettle();
    expect(picked, 'reply');
    expect(
      find.byKey(const ValueKey('message-action-menu-card')),
      findsNothing,
    );
  });
}
