import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel;

import 'app_version.dart';
import 'link_text.dart';

const String updateRepo = 'https://github.com/ciaotanjiajun/Nagigram';

/// 比较两个版本号：只比较点分数字段，例如 2026.12.26.10 > 2026.12.26.2。
int compareVersions(String a, String b) {
  final pa = _versionParts(a);
  final pb = _versionParts(b);
  final n = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < n; i++) {
    final va = i < pa.length ? pa[i] : 0;
    final vb = i < pb.length ? pb[i] : 0;
    if (va != vb) return va.compareTo(vb);
  }
  return 0;
}

List<int> _versionParts(String raw) {
  final text = raw.trim().replaceFirst(RegExp(r'^[vV]'), '');
  final out = <int>[];
  for (final part in text.split('.')) {
    final m = RegExp(r'^\d+').firstMatch(part);
    out.add(m == null ? 0 : int.parse(m.group(0)!));
  }
  return out;
}

String normalizeVersion(String raw) =>
    raw.trim().replaceFirst(RegExp(r'^[vV]'), '');

/// 从 GitHub Releases Atom feed 中取最高版本 tag。
/// Atom feed 包含 Pre-release，不依赖 GitHub API 的限流额度，也不受 release 编辑时间顺序影响。
String? latestTagFromAtom(String xml) {
  final matches = RegExp(r'/releases/tag/([A-Za-z0-9._-]+)').allMatches(xml);
  String? bestTag;
  String? bestVersion;
  for (final m in matches) {
    final tag = m.group(1)!;
    if (!RegExp(r'^[vV]?\d+(?:\.\d+)+$').hasMatch(tag)) continue;
    final version = normalizeVersion(tag);
    if (bestVersion == null || compareVersions(version, bestVersion) > 0) {
      bestVersion = version;
      bestTag = tag;
    }
  }
  return bestTag;
}

/// 当前平台对应的发布资产文件名。
String updateAssetName(String version, {String? platform}) {
  final p = platform ?? _platformName();
  if (p == 'windows') return 'Nagigram-Setup-$version-x64.exe';
  if (p == 'android') return 'Nagigram-Android-$version-arm64.apk';
  return 'Nagigram-Linux-$version-amd64.deb';
}

String _platformName() {
  if (Platform.isWindows) return 'windows';
  if (Platform.isAndroid) return 'android';
  return 'linux';
}

String updateAssetUrl(String tag, String version, {String? platform}) =>
    '$updateRepo/releases/download/$tag/${updateAssetName(version, platform: platform)}';

String updateReleasePageUrl(String tag) => '$updateRepo/releases/tag/$tag';

typedef UpdateFeedFetcher = Future<String> Function();

/// 应用内检查更新：后台静默请求 GitHub Releases Atom feed，比较版本号；
/// 不自动下载安装，发现新版本后在设置页给出当前平台下载入口。
class UpdateChecker extends ChangeNotifier {
  UpdateChecker({String? currentVersion, UpdateFeedFetcher? fetchFeed})
    : currentVersion = currentVersion ?? AppVersion.display,
      _fetchFeed = fetchFeed ?? _fetchReleaseFeed;

  final String currentVersion;
  final UpdateFeedFetcher _fetchFeed;

  bool checking = false;
  String? latestVersion;
  String? latestTag;
  String? error;
  DateTime? lastChecked;

  bool get hasUpdate =>
      latestVersion != null &&
      compareVersions(latestVersion!, currentVersion) > 0;

  String? get downloadUrl => (latestVersion == null || latestTag == null)
      ? null
      : updateAssetUrl(latestTag!, latestVersion!);

  String? get releasePageUrl =>
      latestTag == null ? null : updateReleasePageUrl(latestTag!);

  Future<void> check({bool silent = false}) async {
    if (checking) return;
    checking = true;
    error = null;
    notifyListeners();
    try {
      final feed = await _fetchFeed();
      final tag = latestTagFromAtom(feed);
      if (tag == null) throw const FormatException('未找到版本信息');
      latestTag = tag;
      latestVersion = normalizeVersion(tag);
      lastChecked = DateTime.now();
    } catch (_) {
      lastChecked = DateTime.now();
      if (!silent) error = '检查更新失败';
    } finally {
      checking = false;
      notifyListeners();
    }
  }

  static Future<String> _fetchReleaseFeed() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final request = await client
          .getUrl(Uri.parse('$updateRepo/releases.atom'))
          .timeout(const Duration(seconds: 10));
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'Nagigram/${AppVersion.display}',
      );
      request.headers.set(
        HttpHeaders.acceptHeader,
        'application/atom+xml, application/xml;q=0.9, */*;q=0.5',
      );
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      if (response.statusCode != 200) {
        throw HttpException('HTTP ${response.statusCode}');
      }
      final body = await utf8.decoder
          .bind(response)
          .join()
          .timeout(const Duration(seconds: 10));
      return body;
    } finally {
      client.close(force: true);
    }
  }
}

/// 用系统默认浏览器打开链接。
Future<bool> openExternalUrl(String url) async {
  final target = url.trim();
  if (!isAllowedExternalUrl(target)) return false;
  if (Platform.isAndroid) {
    try {
      final ok = await const MethodChannel('nagigram/platform')
          .invokeMethod<bool>('openUrl', {'url': target});
      if (ok == true) return true;
    } catch (_) {}
    try {
      final r = await Process.run('am', [
        'start',
        '-a',
        'android.intent.action.VIEW',
        '-d',
        target,
      ]);
      return r.exitCode == 0;
    } catch (_) {
      return false;
    }
  }
  try {
    if (Platform.isWindows) {
      // 不走 cmd start，避免链接里的 & 被 shell 截断。
      final r = await Process.run('rundll32', ['url.dll,FileProtocolHandler', target]);
      return r.exitCode == 0;
    }
    if (Platform.isLinux) {
      final r = await Process.run('xdg-open', [target]);
      return r.exitCode == 0;
    }
    if (Platform.isMacOS) {
      final r = await Process.run('open', [target]);
      return r.exitCode == 0;
    }
  } catch (_) {}
  return false;
}
