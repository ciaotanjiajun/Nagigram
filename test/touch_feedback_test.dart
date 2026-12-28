import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/ui/touch_feedback.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          calls.add(call);
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('移动端开启统一触感反馈并按强度映射系统通道', () async {
    expect(TouchFeedback.enabled, isTrue);

    await TouchFeedback.selection();
    await TouchFeedback.light();
    await TouchFeedback.medium();
    await TouchFeedback.heavy();

    expect(
      calls
          .where((c) => c.method == 'HapticFeedback.vibrate')
          .map((c) => c.arguments)
          .toList(),
      [
        'HapticFeedbackType.selectionClick',
        'HapticFeedbackType.lightImpact',
        'HapticFeedbackType.mediumImpact',
        'HapticFeedbackType.heavyImpact',
      ],
    );
  });

  test('桌面端不发送震动且仍执行回调', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    expect(TouchFeedback.enabled, isFalse);

    var tapped = 0;
    var changed = 0;
    TouchFeedback.onTap(() => tapped++)!();
    TouchFeedback.onChanged<int>((_) => changed++)!(1);
    await TouchFeedback.heavy();
    await Future<void>.delayed(Duration.zero);

    expect(tapped, 1);
    expect(changed, 1);
    expect(calls, isEmpty);
  });

  test('onTap 与 onChanged 复用同一套选择触感', () async {
    var tapped = 0;
    var changed = 0;

    TouchFeedback.onTap(() => tapped++)!();
    TouchFeedback.onChanged<int>((_) => changed++)!(2);
    await Future<void>.delayed(Duration.zero);

    expect(tapped, 1);
    expect(changed, 1);
    expect(
      calls
          .where((c) => c.method == 'HapticFeedback.vibrate')
          .map((c) => c.arguments)
          .toList(),
      [
        'HapticFeedbackType.selectionClick',
        'HapticFeedbackType.selectionClick',
      ],
    );
  });
}
