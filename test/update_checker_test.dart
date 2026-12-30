import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/update_checker.dart';

const String _helloDigest =
    '2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824';

Map<String, dynamic> _release({
  required String tag,
  required bool prerelease,
  String host = 'https://github.com',
  String? androidDigest,
  bool includeWindows = true,
  bool includeAndroid = true,
  bool includeLinux = true,
}) {
  final version = normalizeVersion(tag);
  final assets = <Map<String, dynamic>>[];
  if (includeWindows) {
    assets.add({
      'name': 'Nagigram-Setup-$version-x64.exe',
      'browser_download_url': '$host/win.exe',
      'size': 20612159,
      'digest': 'sha256:$_helloDigest',
    });
  }
  if (includeAndroid) {
    assets.add({
      'name': 'Nagigram-Android-$version-arm64.apk',
      'browser_download_url': '$host/app.apk',
      'size': 37269995,
      'digest': androidDigest ?? 'sha256:$_helloDigest',
    });
  }
  if (includeLinux) {
    assets.add({
      'name': 'Nagigram-Linux-$version-amd64.deb',
      'browser_download_url': '$host/app.deb',
      'size': 23381710,
      'digest': 'sha256:$_helloDigest',
    });
  }
  return {
    'tag_name': tag,
    'name': tag,
    'prerelease': prerelease,
    'draft': false,
    'html_url': 'https://github.com/ciaotanjiajun/Nagigram/releases/tag/$tag',
    'assets': assets,
  };
}

void main() {
  group('update version helpers', () {
    test('compares numeric segments', () {
      expect(compareVersions('2026.12.26.3', '2026.12.26.2'), greaterThan(0));
      expect(compareVersions('2026.12.26.10', '2026.12.26.2'), greaterThan(0));
      expect(compareVersions('v2026.12.26.2', '2026.12.26.2'), 0);
      expect(compareVersions('2026.12.25', '2026.12.26.1'), lessThan(0));
    });

    test('maps platform asset names and urls', () {
      expect(
        updateAssetName('2026.12.26.3', platform: 'windows'),
        'Nagigram-Setup-2026.12.26.3-x64.exe',
      );
      expect(
        updateAssetName('2026.12.26.3', platform: 'android'),
        'Nagigram-Android-2026.12.26.3-arm64.apk',
      );
      expect(
        updateAssetName('2026.12.26.3', platform: 'linux'),
        'Nagigram-Linux-2026.12.26.3-amd64.deb',
      );
      expect(
        updateAssetUrl('v2026.12.26.3', '2026.12.26.3', platform: 'linux'),
        'https://github.com/ciaotanjiajun/Nagigram/releases/download/v2026.12.26.3/Nagigram-Linux-2026.12.26.3-amd64.deb',
      );
    });
  });

  group('release fallback parsing', () {
    test('uses GitHub API endpoint instead of HTML releases page', () {
      expect(
        updateReleaseListUrl,
        'https://api.github.com/repos/ciaotanjiajun/Nagigram/releases?per_page=50',
      );
      expect(
        updateReleaseListUrl,
        isNot(contains('github.com/ciaotanjiajun/Nagigram/releases?')),
      );
    });

    test('extracts tags from releases atom in descending version order', () {
      const atom = '''
<feed>
  <entry><link href="https://github.com/ciaotanjiajun/Nagigram/releases/tag/v2026.12.27.1"/></entry>
  <entry><link href="https://github.com/ciaotanjiajun/Nagigram/releases/tag/v2026.12.27.2"/></entry>
  <entry><link href="https://github.com/ciaotanjiajun/Nagigram/releases/tag/v2026.12.26.10"/></entry>
</feed>
''';
      expect(parseReleaseTagsFromAtom(atom), [
        'v2026.12.27.2',
        'v2026.12.27.1',
        'v2026.12.26.10',
      ]);
    });

    test('extracts assets and sha256 digest from expanded assets html', () {
      const html = '''
<a href="/ciaotanjiajun/Nagigram/releases/download/v2026.12.27.2/Nagigram-Android-2026.12.27.2-arm64.apk">
  <span>Nagigram-Android-2026.12.27.2-arm64.apk</span>
</a>
<clipboard-copy aria-label="Copy to clipboard digest for Nagigram-Android-2026.12.27.2-arm64.apk" value="sha256:44b918738c65bf27300cde26c63315083ee0b704cab900b6e76d077f4ba19261"></clipboard-copy>
''';
      final assets = parseExpandedAssetsHtml(html, 'v2026.12.27.2');
      expect(assets, hasLength(1));
      expect(assets.first['name'], 'Nagigram-Android-2026.12.27.2-arm64.apk');
      expect(
        assets.first['browser_download_url'],
        'https://github.com/ciaotanjiajun/Nagigram/releases/download/v2026.12.27.2/Nagigram-Android-2026.12.27.2-arm64.apk',
      );
      expect(
        assets.first['digest'],
        'sha256:44b918738c65bf27300cde26c63315083ee0b704cab900b6e76d077f4ba19261',
      );
    });
  });

  group('release selection', () {
    final raw = [
      _release(tag: 'v2026.12.26.10', prerelease: true),
      _release(tag: 'v2026.12.26.3', prerelease: false),
      _release(tag: 'v2026.12.26.2', prerelease: true),
    ];

    test('正式渠道只选非 Pre-release', () {
      final picked = pickLatestReleaseForPlatform(
        raw,
        channel: updateChannelStable,
        platform: 'windows',
      );
      expect(picked?['tag_name'], 'v2026.12.26.3');
    });

    test('测试渠道包含 Pre-release 并取最高版本', () {
      final picked = pickLatestReleaseForPlatform(
        raw,
        channel: updateChannelBeta,
        platform: 'windows',
      );
      expect(picked?['tag_name'], 'v2026.12.26.10');
    });

    test('没有正式 Release 时正式渠道返回空', () {
      final onlyPre = [
        _release(tag: 'v2026.12.26.5', prerelease: true),
        _release(tag: 'v2026.12.26.4', prerelease: true),
      ];
      expect(
        pickLatestReleaseForPlatform(
          onlyPre,
          channel: updateChannelStable,
          platform: 'windows',
        ),
        isNull,
      );
    });

    test('按平台筛选安装包资产', () {
      final androidOnly = [
        _release(
          tag: 'v2026.12.26.9',
          prerelease: true,
          includeWindows: false,
          includeLinux: false,
        ),
        _release(tag: 'v2026.12.26.8', prerelease: true, includeAndroid: false),
      ];
      expect(
        pickLatestReleaseForPlatform(
          androidOnly,
          channel: updateChannelBeta,
          platform: 'windows',
        )?['tag_name'],
        'v2026.12.26.8',
      );
      expect(
        pickLatestReleaseForPlatform(
          androidOnly,
          channel: updateChannelBeta,
          platform: 'android',
        )?['tag_name'],
        'v2026.12.26.9',
      );
    });
  });

  group('UpdateChecker', () {
    test('finds newer version and builds download url', () async {
      final raw = [
        _release(tag: 'v2026.12.26.10', prerelease: true),
        _release(tag: 'v2026.12.26.2', prerelease: true),
      ];
      final checker = UpdateChecker(
        currentVersion: '2026.12.26.2',
        channel: updateChannelBeta,
        platform: 'windows',
        fetchReleases: () async => jsonEncode(raw),
      );
      await checker.check();
      expect(checker.hasUpdate, isTrue);
      expect(checker.latestVersion, '2026.12.26.10');
      expect(checker.latestTag, 'v2026.12.26.10');
      expect(checker.downloadUrl, 'https://github.com/win.exe');
      expect(checker.error, isNull);
    });

    test('reports up to date', () async {
      final raw = [_release(tag: 'v2026.12.26.10', prerelease: true)];
      final checker = UpdateChecker(
        currentVersion: '2026.12.26.10',
        channel: updateChannelBeta,
        platform: 'windows',
        fetchReleases: () async => jsonEncode(raw),
      );
      await checker.check();
      expect(checker.hasUpdate, isFalse);
      expect(checker.latestVersion, isNull);
      expect(checker.upToDate, isTrue);
      expect(checker.error, isNull);
    });

    test('silent check does not mark the row as up to date', () async {
      final raw = [_release(tag: 'v2026.12.26.10', prerelease: true)];
      final checker = UpdateChecker(
        currentVersion: '2026.12.26.10',
        channel: updateChannelBeta,
        platform: 'windows',
        fetchReleases: () async => jsonEncode(raw),
      );
      await checker.check(silent: true);
      expect(checker.hasUpdate, isFalse);
      expect(checker.latestVersion, isNull);
      expect(checker.upToDate, isFalse);
    });

    test(
      'manual failure is visible while silent failure stays quiet',
      () async {
        final manual = UpdateChecker(
          currentVersion: '2026.12.26.2',
          channel: updateChannelBeta,
          platform: 'windows',
          fetchReleases: () async => throw Exception('offline'),
        );
        await manual.check();
        expect(manual.error, isNotNull);
        expect(manual.latestVersion, isNull);
        expect(manual.upToDate, isFalse);

        final silent = UpdateChecker(
          currentVersion: '2026.12.26.2',
          channel: updateChannelBeta,
          platform: 'windows',
          fetchReleases: () async => throw Exception('offline'),
        );
        await silent.check(silent: true);
        expect(silent.error, isNull);
        expect(silent.latestVersion, isNull);
      },
    );

    test('setChannel switches channel and clears old result', () async {
      final raw = [
        _release(tag: 'v2026.12.26.10', prerelease: true),
        _release(tag: 'v2026.12.26.3', prerelease: false),
      ];
      final checker = UpdateChecker(
        currentVersion: '2026.12.26.2',
        channel: updateChannelBeta,
        platform: 'windows',
        fetchReleases: () async => jsonEncode(raw),
      );
      await checker.check();
      expect(checker.latestVersion, '2026.12.26.10');
      await checker.setChannel(updateChannelStable);
      expect(checker.channel, updateChannelStable);
      expect(checker.latestVersion, isNull);
      expect(checker.upToDate, isFalse);
      await checker.check();
      expect(checker.latestVersion, '2026.12.26.3');
    });

    test('downloads, verifies SHA-256 and keeps the file', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        req.response.headers.contentLength = 5;
        req.response.add(utf8.encode('hello'));
        await req.response.close();
      });
      final temp = await Directory.systemTemp.createTemp('nagigram-update-');
      addTearDown(() async {
        await server.close(force: true);
        if (temp.existsSync()) temp.deleteSync(recursive: true);
      });
      final host = 'http://127.0.0.1:${server.port}';
      final raw = [
        _release(tag: 'v2026.12.26.10', prerelease: true, host: host),
      ];
      final checker = UpdateChecker(
        currentVersion: '2026.12.26.2',
        channel: updateChannelBeta,
        platform: 'windows',
        updateDir: temp.path,
        fetchReleases: () async => jsonEncode(raw),
      );
      await checker.check();
      final file = await checker.downloadLatest();
      expect(file.existsSync(), isTrue);
      expect(file.readAsStringSync(), 'hello');
      expect(checker.progress, 1);
      expect(checker.downloadedFile?.path, file.path);
      expect(File('${file.path}.part').existsSync(), isFalse);
    });

    test('rejects a download whose SHA-256 does not match', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        final bytes = utf8.encode('tampered');
        req.response.headers.contentLength = bytes.length;
        req.response.add(bytes);
        await req.response.close();
      });
      final temp = await Directory.systemTemp.createTemp('nagigram-update-');
      addTearDown(() async {
        await server.close(force: true);
        if (temp.existsSync()) temp.deleteSync(recursive: true);
      });
      final host = 'http://127.0.0.1:${server.port}';
      final raw = [
        _release(tag: 'v2026.12.26.10', prerelease: true, host: host),
      ];
      final checker = UpdateChecker(
        currentVersion: '2026.12.26.2',
        channel: updateChannelBeta,
        platform: 'windows',
        updateDir: temp.path,
        fetchReleases: () async => jsonEncode(raw),
      );
      await checker.check();
      await expectLater(
        checker.downloadLatest(),
        throwsA(
          isA<UpdateException>().having(
            (e) => e.message,
            'message',
            contains('校验失败'),
          ),
        ),
      );
      final updateDir = Directory(
        '${temp.path}${Platform.pathSeparator}update',
      );
      if (updateDir.existsSync()) {
        expect(updateDir.listSync(), isEmpty);
      }
      expect(checker.downloading, isFalse);
      expect(checker.verifying, isFalse);
    });
  });

  group('update channel persistence', () {
    test('已保存的测试版渠道在正式版构建上保持不变', () {
      expect(
        resolveInitialUpdateChannel(
          stored: updateChannelBeta,
          isDebugBuild: false,
        ),
        updateChannelBeta,
      );
      final checker = UpdateChecker(
        currentVersion: '2026.12.31.18',
        channel: updateChannelBeta,
        platform: 'windows',
        fetchReleases: () async => '[]',
      );
      expect(checker.channel, updateChannelBeta);
    });

    test('已保存的正式版渠道在测试版构建上保持不变', () {
      expect(
        resolveInitialUpdateChannel(
          stored: updateChannelStable,
          isDebugBuild: true,
        ),
        updateChannelStable,
      );
    });

    test('首次启动没有记录时才按构建渠道给默认值', () {
      expect(
        resolveInitialUpdateChannel(stored: null, isDebugBuild: true),
        updateChannelBeta,
      );
      expect(
        resolveInitialUpdateChannel(stored: null, isDebugBuild: false),
        updateChannelStable,
      );
      expect(
        resolveInitialUpdateChannel(stored: 'unknown', isDebugBuild: false),
        updateChannelStable,
      );
    });

    test('正式版构建可从已提示的测试版更新记录恢复测试渠道', () {
      expect(
        resolveInitialUpdateChannel(
          stored: null,
          isDebugBuild: false,
          lastSeenUpdateVersion: '2026.12.31.18',
        ),
        updateChannelBeta,
      );
      expect(
        resolveInitialUpdateChannel(
          stored: null,
          isDebugBuild: false,
          lastSeenUpdateVersion: '2026.12.31',
        ),
        updateChannelStable,
      );
      expect(
        resolveInitialUpdateChannel(
          stored: updateChannelStable,
          isDebugBuild: false,
          lastSeenUpdateVersion: '2026.12.31.18',
        ),
        updateChannelStable,
      );
    });
  });
}
