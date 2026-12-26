import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/update_checker.dart';

const String _feed = '''
<feed>
  <entry><link href="https://github.com/ciaotanjiajun/Nagigram/releases/tag/v2026.12.26.2"/></entry>
  <entry><link href="https://github.com/ciaotanjiajun/Nagigram/releases/tag/v2026.12.26.10"/></entry>
  <entry><link href="https://github.com/ciaotanjiajun/Nagigram/releases/tag/v2026.12.26.3"/></entry>
</feed>
''';

void main() {
  group('update version helpers', () {
    test('compares numeric segments', () {
      expect(compareVersions('2026.12.26.3', '2026.12.26.2'), greaterThan(0));
      expect(compareVersions('2026.12.26.10', '2026.12.26.2'), greaterThan(0));
      expect(compareVersions('v2026.12.26.2', '2026.12.26.2'), 0);
      expect(compareVersions('2026.12.25', '2026.12.26.1'), lessThan(0));
    });

    test('picks highest tag from atom feed', () {
      expect(latestTagFromAtom(_feed), 'v2026.12.26.10');
      expect(latestTagFromAtom('<feed></feed>'), isNull);
    });

    test('maps platform asset names', () {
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

  group('UpdateChecker', () {
    test('finds newer version and builds download url', () async {
      final checker = UpdateChecker(
        currentVersion: '2026.12.26.2',
        fetchFeed: () async => _feed,
      );
      await checker.check();
      expect(checker.hasUpdate, isTrue);
      expect(checker.latestVersion, '2026.12.26.10');
      expect(checker.latestTag, 'v2026.12.26.10');
      expect(checker.downloadUrl, contains('/download/v2026.12.26.10/'));
      expect(checker.error, isNull);
    });

    test('reports up to date', () async {
      final checker = UpdateChecker(
        currentVersion: '2026.12.26.10',
        fetchFeed: () async => _feed,
      );
      await checker.check();
      expect(checker.hasUpdate, isFalse);
      expect(checker.latestVersion, '2026.12.26.10');
    });

    test(
      'manual failure is visible while silent failure stays quiet',
      () async {
        final manual = UpdateChecker(
          currentVersion: '2026.12.26.2',
          fetchFeed: () async => throw Exception('offline'),
        );
        await manual.check();
        expect(manual.error, isNotNull);

        final silent = UpdateChecker(
          currentVersion: '2026.12.26.2',
          fetchFeed: () async => throw Exception('offline'),
        );
        await silent.check(silent: true);
        expect(silent.error, isNull);
        expect(silent.latestVersion, isNull);
      },
    );
  });
}
