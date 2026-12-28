import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/ui/message_menu.dart';

void main() {
  testWidgets('长按菜单直接弹出，整张卡片与菜单项无渐显缩放', (tester) async {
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

    final card = find.byKey(const ValueKey('message-action-menu-card'));
    expect(card, findsOneWidget);
    // 第一帧就直接完整出现，不存在整体渐显、缩放或逐项淡入。
    expect(
      find.ancestor(of: card, matching: find.byType(FadeTransition)),
      findsNothing,
    );
    expect(
      find.ancestor(of: card, matching: find.byType(ScaleTransition)),
      findsNothing,
    );
    expect(
      find.descendant(of: card, matching: find.byType(FadeTransition)),
      findsNothing,
    );
    for (final label in ['复制全文', '回复', '删除']) {
      expect(find.text(label), findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(find.text(label));
      expect(paragraph.didExceedMaxLines, isFalse);
    }

    await tester.tap(find.byKey(const ValueKey('message-action-reply')));
    await tester.pump();
    expect(picked, 'reply');
    expect(card, findsNothing);
  });
}