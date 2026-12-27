import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/update_checker.dart';
import 'package:telegram_client/ui/update_dialog.dart';
import 'package:telegram_client/ui/update_row.dart';

UpdateChecker _checkerWithUpdate() {
  final checker = UpdateChecker(
    currentVersion: '2026.12.27.9',
    channel: updateChannelBeta,
    platform: 'windows',
  );
  checker.latest = UpdateInfo(
    tag: 'v2026.12.27.10',
    version: '2026.12.27.10',
    title: 'Nagigram 2026.12.27.10',
    prerelease: true,
    pageUrl:
        'https://github.com/ciaotanjiajun/Nagigram/releases/tag/v2026.12.27.10',
    assets: [
      UpdateAsset(
        name: 'Nagigram-Setup-2026.12.27.10-x64.exe',
        url: 'https://example.com/Nagigram-Setup-2026.12.27.10-x64.exe',
        size: 20851728,
        digest: 'sha256:${List.filled(64, 'a').join()}',
      ),
    ],
  );
  return checker;
}

void main() {
  group('promptableUpdateVersion', () {
    test('prompts once for a newer version when notifications are enabled', () {
      final checker = _checkerWithUpdate();
      addTearDown(checker.dispose);
      expect(
        promptableUpdateVersion(
          checker: checker,
          demo: false,
          notificationsEnabled: true,
          seenVersion: '',
        ),
        '2026.12.27.10',
      );
      expect(
        promptableUpdateVersion(
          checker: checker,
          demo: false,
          notificationsEnabled: true,
          seenVersion: '2026.12.27.10',
        ),
        isNull,
      );
    });

    test('stays quiet in demo mode or with notifications disabled', () {
      final checker = _checkerWithUpdate();
      addTearDown(checker.dispose);
      expect(
        promptableUpdateVersion(
          checker: checker,
          demo: true,
          notificationsEnabled: true,
          seenVersion: '',
        ),
        isNull,
      );
      expect(
        promptableUpdateVersion(
          checker: checker,
          demo: false,
          notificationsEnabled: false,
          seenVersion: '',
        ),
        isNull,
      );
    });

    test('does not prompt when already up to date', () {
      final checker = UpdateChecker(
        currentVersion: '2026.12.27.10',
        channel: updateChannelBeta,
        platform: 'windows',
      );
      addTearDown(checker.dispose);
      expect(
        promptableUpdateVersion(
          checker: checker,
          demo: false,
          notificationsEnabled: true,
          seenVersion: '',
        ),
        isNull,
      );
    });
  });

  testWidgets(
    'startup update dialog shows versions and returns action result',
    (tester) async {
      bool? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showAppUpdateDialog(
                    context,
                    version: '2026.12.27.10',
                    currentVersion: '2026.12.27.9',
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('发现新版本 2026.12.27.10'), findsOneWidget);
      expect(find.text('新版本：2026.12.27.10'), findsOneWidget);
      expect(find.text('当前版本：2026.12.27.9'), findsOneWidget);
      expect(find.text('可到「我的 → 关于与更新」下载并安装新版本。'), findsOneWidget);

      await tester.tap(find.text('暂不更新'));
      await tester.pumpAndSettle();
      expect(result, isFalse);

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('去更新'));
      await tester.pumpAndSettle();
      expect(result, isTrue);
    },
  );

  testWidgets('update row shows the new version action with Music separator', (
    tester,
  ) async {
    final checker = _checkerWithUpdate();
    addTearDown(checker.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UpdateSettingsRow(checker: checker, onTap: () {}),
        ),
      ),
    );

    expect(find.text('发现新版本 2026.12.27.10'), findsOneWidget);
    expect(find.text('19.9 MB | 点击更新'), findsOneWidget);
  });

  testWidgets('update row puts download percentage in the title', (
    tester,
  ) async {
    final checker = _checkerWithUpdate();
    addTearDown(checker.dispose);
    checker.downloading = true;
    checker.progress = 0.45;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UpdateSettingsRow(checker: checker, onTap: () {}),
        ),
      ),
    );

    expect(find.text('正在下载 45%'), findsOneWidget);
    expect(find.text('正在下载更新'), findsNothing);
    expect(find.text('45%'), findsNothing);
    expect(find.text('19.9 MB | 下载中'), findsOneWidget);
    expect(find.textContaining('点击更新'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testWidgets('update row switches trailing status while verifying and installing', (
    tester,
  ) async {
    final checker = _checkerWithUpdate();
    addTearDown(checker.dispose);

    Future<void> pumpRow() => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UpdateSettingsRow(checker: checker, onTap: () {}),
        ),
      ),
    );

    checker.verifying = true;
    await pumpRow();
    expect(find.text('正在校验安装包…'), findsOneWidget);
    expect(find.text('19.9 MB | 校验中'), findsOneWidget);
    expect(find.textContaining('点击更新'), findsNothing);

    checker.verifying = false;
    checker.installing = true;
    await pumpRow();
    expect(find.text('正在安装更新…'), findsOneWidget);
    expect(find.text('19.9 MB | 安装中'), findsOneWidget);
    expect(find.textContaining('点击更新'), findsNothing);

    checker.installing = false;
    await pumpRow();
    expect(find.text('发现新版本 2026.12.27.10'), findsOneWidget);
    expect(find.text('19.9 MB | 点击更新'), findsOneWidget);
  });

  testWidgets('update row keeps current version while checking', (
    tester,
  ) async {
    final checker = UpdateChecker(
      currentVersion: '2026.12.27.9',
      channel: updateChannelBeta,
      platform: 'windows',
    );
    addTearDown(checker.dispose);
    checker.checking = true;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UpdateSettingsRow(checker: checker, onTap: () {}),
        ),
      ),
    );

    expect(find.text('正在检查更新…'), findsOneWidget);
    expect(find.text('v2026.12.27.9'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testWidgets('update row keeps normal colors while checking like Music', (
    tester,
  ) async {
    final checker = UpdateChecker(
      currentVersion: '2026.12.27.9',
      channel: updateChannelBeta,
      platform: 'windows',
    );
    addTearDown(checker.dispose);
    final theme = ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF8B5CF6)),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: UpdateSettingsRow(checker: checker, onTap: () {}),
        ),
      ),
    );
    final idleTitleColor =
        tester.widget<Text>(find.text('检查更新')).style?.color;
    final idleIconColor = tester
        .widget<Icon>(find.byIcon(Icons.system_update_alt_rounded))
        .color;

    checker.checking = true;
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: UpdateSettingsRow(checker: checker, onTap: () {}),
        ),
      ),
    );
    final busyTitleColor =
        tester.widget<Text>(find.text('正在检查更新…')).style?.color;
    final busyIconColor = tester
        .widget<Icon>(find.byIcon(Icons.system_update_alt_rounded))
        .color;

    expect(busyTitleColor, idleTitleColor);
    expect(busyIconColor, idleIconColor);
  });

  testWidgets('update row shows up-to-date title with current version', (
    tester,
  ) async {
    final checker = UpdateChecker(
      currentVersion: '2026.12.27.9',
      channel: updateChannelBeta,
      platform: 'windows',
    );
    addTearDown(checker.dispose);
    checker.upToDate = true;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UpdateSettingsRow(checker: checker, onTap: () {}),
        ),
      ),
    );

    expect(find.text('已是最新版本'), findsOneWidget);
    expect(find.text('v2026.12.27.9'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('update row keeps version and shows inline failure notice', (
    tester,
  ) async {
    final checker = UpdateChecker(
      currentVersion: '2026.12.27.9',
      channel: updateChannelBeta,
      platform: 'windows',
    );
    addTearDown(checker.dispose);
    checker.error = '网络连接失败，请稍后重试';

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UpdateSettingsRow(checker: checker, onTap: () {}),
        ),
      ),
    );

    expect(find.text('检查更新失败'), findsOneWidget);
    expect(find.text('v2026.12.27.9'), findsOneWidget);
    expect(find.text('网络连接失败，请稍后重试'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
  });

  testWidgets('download failure keeps update action and inline notice', (
    tester,
  ) async {
    final checker = _checkerWithUpdate();
    addTearDown(checker.dispose);
    checker.downloadError = '下载失败：网络中断';

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UpdateSettingsRow(checker: checker, onTap: () {}),
        ),
      ),
    );

    expect(find.text('发现新版本 2026.12.27.10'), findsOneWidget);
    expect(find.text('19.9 MB | 点击更新'), findsOneWidget);
    expect(find.text('下载失败：网络中断'), findsOneWidget);
  });

  testWidgets('update row fits a narrow phone width during download', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final checker = _checkerWithUpdate();
    addTearDown(checker.dispose);
    checker.downloading = true;
    checker.progress = 0.45;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(14),
            child: UpdateSettingsRow(checker: checker, onTap: () {}),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('正在下载 45%'), findsOneWidget);
    expect(find.text('19.9 MB | 下载中'), findsOneWidget);
  });

  test('update status titles follow Music wording', () {
    final checker = _checkerWithUpdate();
    addTearDown(checker.dispose);
    expect(updateStatusTitle(checker), '发现新版本 2026.12.27.10');

    checker.downloading = true;
    checker.progress = 0;
    expect(updateStatusTitle(checker), '正在下载…');
    checker.progress = 0.45;
    expect(updateStatusTitle(checker), '正在下载 45%');

    checker.downloading = false;
    checker.verifying = true;
    expect(updateStatusTitle(checker), '正在校验安装包…');
    checker.verifying = false;
    checker.installing = true;
    expect(updateStatusTitle(checker), '正在安装更新…');
    checker.installing = false;
    checker.checking = true;
    expect(updateStatusTitle(checker), '正在检查更新…');

    checker.checking = false;
    checker.latest = null;
    checker.upToDate = true;
    expect(updateStatusTitle(checker), '已是最新版本');
    checker.upToDate = false;
    checker.error = '网络连接失败，请稍后重试';
    expect(updateStatusTitle(checker), '检查更新失败');
  });

  test('update trailing text hides clickable wording during busy states', () {
    final checker = _checkerWithUpdate();
    addTearDown(checker.dispose);
    expect(updateTrailingText(checker), '19.9 MB | 点击更新');
    checker.downloading = true;
    expect(updateTrailingText(checker), '19.9 MB | 下载中');
    checker.downloading = false;
    checker.verifying = true;
    expect(updateTrailingText(checker), '19.9 MB | 校验中');
    checker.verifying = false;
    checker.installing = true;
    expect(updateTrailingText(checker), '19.9 MB | 安装中');
    checker.installing = false;

    final checking = _checkerWithUpdate();
    addTearDown(checking.dispose);
    checking.checking = true;
    expect(updateTrailingText(checking), '19.9 MB | 检查中');

    final idle = UpdateChecker(
      currentVersion: '2026.12.27.9',
      channel: updateChannelBeta,
      platform: 'windows',
    );
    addTearDown(idle.dispose);
    expect(updateTrailingText(idle), 'v2026.12.27.9');
  });
}
