import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/desktop_host.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('nagigram/desktop_host');

  test('桌面宿主通道传递托盘配置、未读与通知点击', () async {
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    if (!DesktopHost.isDesktop) return;

    int? opened;
    await DesktopHost.instance.init(
      onOpenChat: (chatId) {
        opened = chatId;
      },
    );
    await DesktopHost.instance.setCloseToTray(false);
    await Future<void>.delayed(Duration.zero);
    await DesktopHost.instance.setUnreadCount(7);
    await DesktopHost.instance.showNotification(
      chatId: 42,
      title: '好友',
      body: '你好',
    );
    expect(calls.any((c) => c.method == 'configure'), isTrue);
    expect(
      calls.any((c) => c.method == 'setUnreadCount' && c.arguments == 7),
      isTrue,
    );
    expect(
      calls.any((c) => c.method == 'showNotification'),
      isTrue,
    );

    await messenger.handlePlatformMessage(
      'nagigram/desktop_host',
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('notificationClicked', <String, dynamic>{
          'chatId': 42,
        }),
      ),
      (_) {},
    );
    expect(opened, 42);
  });
}
