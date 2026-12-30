import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel;

import 'app_version.dart';
import 'link_text.dart';
import 'parallel_download.dart';
import 'sha256.dart';

const String updateRepo = 'https://github.com/ciaotanjiajun/Nagigram';
const String updateApiRepo =
    'https://api.github.com/repos/ciaotanjiajun/Nagigram';
const String updateReleaseListUrl = '$updateApiRepo/releases?per_page=50';
const String updateAtomUrl = '$updateRepo/releases.atom';

/// 更新渠道：正式渠道只接收非 Pre-release 的 Release；测试渠道包含 Pre-release。
const String updateChannelStable = 'stable';
const String updateChannelBeta = 'beta';

/// 解析启动时使用的更新渠道：已保存的渠道始终优先，只有缺少记录时才按
/// 构建渠道给默认值。正式版构建若发现历史提示过带序号版本（测试版只推
/// Pre-release），视为此前在测试版渠道，继续保留测试版渠道。
String resolveInitialUpdateChannel({
  String? stored,
  required bool isDebugBuild,
  String? lastSeenUpdateVersion,
}) {
  final value = stored?.trim();
  if (value == updateChannelStable || value == updateChannelBeta) {
    return value!;
  }
  final seen = lastSeenUpdateVersion?.trim() ?? '';
  if (!isDebugBuild && RegExp(r'^\d{4}\.\d{2}\.\d{2}\.\d+$').hasMatch(seen)) {
    return updateChannelBeta;
  }
  return isDebugBuild ? updateChannelBeta : updateChannelStable;
}

/// 检查更新或下载安装过程中可预期的错误。
class UpdateException implements Exception {
  UpdateException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Linux deb 安装分支的结果。
enum LinuxDebInstallOutcome { installed, manualOpened, manualPath }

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

/// 从 Releases Atom 列表里提取按版本号倒序排列的 tag。
List<String> parseReleaseTagsFromAtom(String atom) {
  final tags = <String>{};
  final re = RegExp(r'/releases/tag/(v?\d+(?:\.\d+)+)');
  for (final m in re.allMatches(atom)) {
    final tag = m.group(1)!;
    if (RegExp(r'^[vV]?\d+(?:\.\d+)+$').hasMatch(tag)) tags.add(tag);
  }
  final list = tags.toList();
  list.sort(
    (a, b) => compareVersions(normalizeVersion(b), normalizeVersion(a)),
  );
  return list;
}

/// 解析 GitHub `releases/expanded_assets/<tag>` 片段里的资产名、下载地址与 sha256。
List<Map<String, dynamic>> parseExpandedAssetsHtml(String html, String tag) {
  final digestRe = RegExp(
    r'aria-label="Copy to clipboard digest for ([^"]+)"[^>]*value="(sha256:[0-9a-fA-F]{64})"',
  );
  final digests = <String, String>{};
  for (final m in digestRe.allMatches(html)) {
    digests[m.group(1)!] = m.group(2)!;
  }
  final hrefRe = RegExp(
    'href="/ciaotanjiajun/Nagigram/releases/download/${RegExp.escape(tag)}/([^"]+)"',
  );
  final assets = <Map<String, dynamic>>[];
  final seen = <String>{};
  for (final m in hrefRe.allMatches(html)) {
    final name = m.group(1)!;
    if (!seen.add(name)) continue;
    assets.add(<String, dynamic>{
      'name': name,
      'browser_download_url': '$updateRepo/releases/download/$tag/$name',
      'size': 0,
      'digest': digests[name],
    });
  }
  return assets;
}

bool _assetMatchesPlatform(String name, String platform) {
  final n = name.toLowerCase();
  if (platform == 'windows') {
    return n.startsWith('nagigram-setup-') && n.endsWith('-x64.exe');
  }
  if (platform == 'android') {
    return n.startsWith('nagigram-android-') && n.endsWith('-arm64.apk');
  }
  if (platform == 'linux') {
    return n.startsWith('nagigram-linux-') && n.endsWith('-amd64.deb');
  }
  return false;
}

/// GitHub Release 里的一个安装包资产。
class UpdateAsset {
  const UpdateAsset({
    required this.name,
    required this.url,
    required this.size,
    this.digest,
  });

  final String name;
  final String url;
  final int size;

  /// GitHub 提供的资产摘要，形如 `sha256:<64 位十六进制>`。
  final String? digest;

  String get sizeText {
    if (size <= 0) return '';
    final mb = size / 1024 / 1024;
    return mb >= 1
        ? '${mb.toStringAsFixed(1)} MB'
        : '${(size / 1024).round()} KB';
  }
}

/// 一条可用的 Release 信息。
class UpdateInfo {
  const UpdateInfo({
    required this.tag,
    required this.version,
    required this.title,
    required this.prerelease,
    required this.pageUrl,
    required this.assets,
  });

  final String tag;
  final String version;
  final String title;
  final bool prerelease;
  final String pageUrl;
  final List<UpdateAsset> assets;

  UpdateAsset? assetFor(String platform) {
    for (final a in assets) {
      if (_assetMatchesPlatform(a.name, platform)) return a;
    }
    return null;
  }
}

bool _releaseHasPlatformAsset(Map<String, dynamic> release, String platform) {
  final assets = release['assets'];
  if (assets is! List) return false;
  for (final a in assets) {
    if (a is Map && _assetMatchesPlatform('${a['name'] ?? ''}', platform)) {
      return true;
    }
  }
  return false;
}

/// 从 GitHub `/releases` 原始列表里选出当前渠道与平台可用的最高版本。
Map<String, dynamic>? pickLatestReleaseForPlatform(
  List<dynamic> rawList, {
  required String channel,
  required String platform,
}) {
  Map<String, dynamic>? best;
  String? bestVersion;
  for (final raw in rawList) {
    if (raw is! Map) continue;
    final release = Map<String, dynamic>.from(raw);
    if (release['draft'] == true) continue;
    if (channel == updateChannelStable && release['prerelease'] == true) {
      continue;
    }
    final tag = '${release['tag_name'] ?? ''}'.trim();
    if (!RegExp(r'^[vV]?\d+(?:\.\d+)+$').hasMatch(tag)) continue;
    if (!_releaseHasPlatformAsset(release, platform)) continue;
    final version = normalizeVersion(tag);
    if (bestVersion == null || compareVersions(version, bestVersion) > 0) {
      bestVersion = version;
      best = release;
    }
  }
  return best;
}

UpdateInfo _infoFromRelease(Map<String, dynamic> map) {
  final rawTag = '${map['tag_name'] ?? ''}'.trim();
  final assets = <UpdateAsset>[];
  final rawAssets = map['assets'];
  if (rawAssets is List) {
    for (final raw in rawAssets) {
      if (raw is! Map) continue;
      final a = Map<String, dynamic>.from(raw);
      assets.add(
        UpdateAsset(
          name: '${a['name'] ?? ''}',
          url: '${a['browser_download_url'] ?? ''}',
          size: (a['size'] as num?)?.toInt() ?? 0,
          digest: a['digest'] is String ? a['digest'] as String : null,
        ),
      );
    }
  }
  final name = '${map['name'] ?? ''}'.trim();
  return UpdateInfo(
    tag: rawTag,
    version: normalizeVersion(rawTag),
    title: name.isEmpty ? rawTag : name,
    prerelease: map['prerelease'] == true,
    pageUrl: '${map['html_url'] ?? updateReleasePageUrl(rawTag)}',
    assets: assets,
  );
}

typedef ReleasesFetcher = Future<String> Function();

String? _defaultCurrentVersion() {
  final override = Platform.environment['NAGIGRAM_UPDATE_CURRENT_VERSION']
      ?.trim();
  if (override != null && override.isNotEmpty)
    return normalizeVersion(override);
  return AppVersion.display;
}

/// 应用内更新：后台静默请求 GitHub Releases，按渠道筛出当前平台最高版本；
/// 发现新版本后由设置页在应用内下载、校验 SHA-256 并按平台调起安装。
class UpdateChecker extends ChangeNotifier {
  UpdateChecker({
    String? currentVersion,
    String? updateDir,
    ReleasesFetcher? fetchReleases,
    String? channel,
    String? platform,
  }) : currentVersion = currentVersion ?? _defaultCurrentVersion()!,
       updateDir = updateDir ?? Directory.systemTemp.path,
       _fetchReleases = fetchReleases ?? _fetchReleaseList,
       channel = resolveInitialUpdateChannel(
         stored: channel,
         isDebugBuild: AppVersion.isDebug,
       ),
       platform = platform ?? _platformName();

  final String currentVersion;
  final String updateDir;
  final ReleasesFetcher _fetchReleases;
  final String platform;

  String channel;

  bool checking = false;
  bool checked = false;
  bool upToDate = false;
  UpdateInfo? latest;
  String? error;
  DateTime? lastChecked;

  bool downloading = false;
  bool verifying = false;
  bool installing = false;
  bool parallelDownload = false;
  double progress = 0;
  String? downloadError;
  File? downloadedFile;

  String? get latestVersion => latest?.version;
  String? get latestTag => latest?.tag;
  bool get latestPrerelease => latest?.prerelease ?? false;

  bool get hasUpdate =>
      latest != null && compareVersions(latest!.version, currentVersion) > 0;

  UpdateAsset? get currentAsset => latest?.assetFor(platform);

  String? get downloadUrl => currentAsset?.url;

  String? get releasePageUrl =>
      latestTag == null ? null : updateReleasePageUrl(latestTag!);

  bool get busy => checking || downloading || verifying || installing;

  Future<void> check({bool silent = false}) async {
    if (busy) return;
    checking = true;
    error = null;
    downloadError = null;
    if (!silent) upToDate = false;
    notifyListeners();
    try {
      final body = await _fetchReleases();
      final decoded = jsonDecode(body);
      final list = decoded is List ? decoded : const <dynamic>[];
      final picked = pickLatestReleaseForPlatform(
        list,
        channel: channel,
        platform: platform,
      );
      final info = picked == null ? null : _infoFromRelease(picked);
      final newer =
          info != null && compareVersions(info.version, currentVersion) > 0;
      latest = newer ? info : null;
      upToDate = !silent && !newer;
      checked = true;
      lastChecked = DateTime.now();
    } catch (e) {
      lastChecked = DateTime.now();
      if (!silent) {
        latest = null;
        upToDate = false;
        error = e is UpdateException ? e.message : '检查失败：$e';
      }
    } finally {
      checking = false;
      notifyListeners();
    }
  }

  Future<void> setChannel(String value) async {
    final next = value == updateChannelBeta
        ? updateChannelBeta
        : updateChannelStable;
    if (channel == next) return;
    channel = next;
    latest = null;
    checked = false;
    upToDate = false;
    error = null;
    downloadError = null;
    downloadedFile = null;
    notifyListeners();
  }

  static Future<String> _fetchReleaseList() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final request = await client
          .getUrl(Uri.parse(updateReleaseListUrl))
          .timeout(const Duration(seconds: 10));
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'Nagigram/${AppVersion.display}',
      );
      request.headers.set(
        HttpHeaders.acceptHeader,
        'application/vnd.github+json',
      );
      request.headers.set('X-GitHub-Api-Version', '2022-11-28');
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      if (response.statusCode == 404) {
        await response.drain<void>().catchError((_) {});
        throw UpdateException('仓库还没有发布版本');
      }
      if (response.statusCode == 403 || response.statusCode == 429) {
        await response.drain<void>().catchError((_) {});
        final fallback = await _fetchReleaseListFromHtml(client);
        if (fallback != null) return fallback;
        throw UpdateException('GitHub 接口限流，请稍后再试');
      }
      if (response.statusCode != 200) {
        await response.drain<void>().catchError((_) {});
        throw UpdateException('GitHub 返回 HTTP ${response.statusCode}');
      }
      return await utf8.decoder
          .bind(response)
          .join()
          .timeout(const Duration(seconds: 10));
    } on TimeoutException {
      throw UpdateException('网络连接失败，请稍后重试');
    } on SocketException {
      throw UpdateException('网络连接失败，请稍后重试');
    } on HandshakeException {
      throw UpdateException('网络连接失败，请稍后重试');
    } on HttpException {
      throw UpdateException('网络连接失败，请稍后重试');
    } finally {
      client.close(force: true);
    }
  }

  /// API 被共享出口 IP 的 60 次/小时匿名限流命中时，改读公开 Releases Atom 与
  /// expanded_assets 片段。回退结果统一标记 prerelease=true，避免正式渠道误报。
  static Future<String?> _fetchReleaseListFromHtml(HttpClient client) async {
    try {
      final atomReq = await client
          .getUrl(Uri.parse(updateAtomUrl))
          .timeout(const Duration(seconds: 8));
      atomReq.headers.set(
        HttpHeaders.userAgentHeader,
        'Nagigram/${AppVersion.display}',
      );
      atomReq.headers.set(
        HttpHeaders.acceptHeader,
        'application/atom+xml, application/xml;q=0.9, */*;q=0.8',
      );
      final atomResp = await atomReq.close().timeout(
        const Duration(seconds: 10),
      );
      final atom = await utf8.decoder
          .bind(atomResp)
          .join()
          .timeout(const Duration(seconds: 10));
      if (atomResp.statusCode != 200) return null;
      final tags = parseReleaseTagsFromAtom(atom);
      if (tags.isEmpty) return null;

      final releases = <Map<String, dynamic>>[];
      for (final tag in tags.take(12)) {
        final req = await client
            .getUrl(Uri.parse('$updateRepo/releases/expanded_assets/$tag'))
            .timeout(const Duration(seconds: 8));
        req.headers.set(
          HttpHeaders.userAgentHeader,
          'Nagigram/${AppVersion.display}',
        );
        req.headers.set(
          HttpHeaders.acceptHeader,
          'text/html,application/xhtml+xml;q=0.9,*/*;q=0.8',
        );
        final resp = await req.close().timeout(const Duration(seconds: 10));
        final html = await utf8.decoder
            .bind(resp)
            .join()
            .timeout(const Duration(seconds: 10));
        if (resp.statusCode != 200) continue;
        final assets = parseExpandedAssetsHtml(html, tag);
        if (assets.isEmpty) continue;
        releases.add(<String, dynamic>{
          'tag_name': tag,
          'name': tag,
          'prerelease': true,
          'draft': false,
          'html_url': updateReleasePageUrl(tag),
          'assets': assets,
        });
        if (releases.length >= 8) break;
      }
      if (releases.isEmpty) return null;
      return jsonEncode(releases);
    } catch (_) {
      return null;
    }
  }

  /// 下载当前平台安装包到 `<数据目录>/update/`，边下边回调进度，完成后强制校验 SHA-256。
  Future<File> downloadLatest() async {
    final asset = currentAsset;
    if (asset == null) throw UpdateException('当前平台没有可用安装包');
    final expected = _sha256FromDigest(asset.digest);
    if (expected == null || expected.isEmpty) {
      throw UpdateException('缺少安装包校验信息，无法继续下载');
    }
    final dir = Directory('$updateDir${Platform.pathSeparator}update');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final target = File('${dir.path}${Platform.pathSeparator}${asset.name}');
    final part = File('${target.path}.part');

    downloading = true;
    verifying = false;
    installing = false;
    progress = 0;
    downloadError = null;
    downloadedFile = null;
    notifyListeners();
    try {
      if (part.existsSync()) part.deleteSync();
      void report(int received, int total) {
        if (total <= 0) return;
        final next = (received / total).clamp(0.0, 1.0).toDouble();
        if (next >= 1.0 || next - progress >= 0.005) {
          progress = next;
          notifyListeners();
        }
      }

      if (parallelDownload) {
        await downloadHttpParallel(
          Uri.parse(asset.url),
          part,
          expectedSize: asset.size,
          headers: {'User-Agent': 'Nagigram/${AppVersion.display}'},
          onProgress: report,
        );
      } else {
        await _downloadTo(Uri.parse(asset.url), part, asset.size, report);
      }
      downloading = false;
      verifying = true;
      notifyListeners();
      final actual = (await sha256File(part)).toLowerCase();
      if (actual != expected) {
        try {
          part.deleteSync();
        } catch (_) {}
        throw UpdateException('安装包校验失败，已中止\n请到 Release 页手动下载');
      }
      if (target.existsSync()) target.deleteSync();
      final ready = part.renameSync(target.path);
      downloadedFile = ready;
      verifying = false;
      progress = 1;
      notifyListeners();
      return ready;
    } catch (e) {
      downloading = false;
      verifying = false;
      try {
        if (part.existsSync()) part.deleteSync();
      } catch (_) {}
      notifyListeners();
      if (e is UpdateException) rethrow;
      if (e is ParallelDownloadException) {
        if (e.message.startsWith('下载失败：HTTP')) {
          throw UpdateException(e.message);
        }
        throw UpdateException('下载失败，请检查网络后重试');
      }
      if (e is TimeoutException ||
          e is SocketException ||
          e is HandshakeException ||
          e is HttpException) {
        throw UpdateException('下载失败，请检查网络后重试');
      }
      throw UpdateException('下载失败：$e');
    }
  }

  Future<void> _downloadTo(
    Uri url,
    File target,
    int expectedSize,
    void Function(int received, int total) onProgress,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    IOSink? sink;
    try {
      final request = await client
          .getUrl(url)
          .timeout(const Duration(seconds: 20));
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'Nagigram/${AppVersion.display}',
      );
      request.headers.set(HttpHeaders.acceptHeader, 'application/octet-stream');
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      if (response.statusCode != 200) {
        await response.drain<void>().catchError((_) {});
        throw UpdateException('下载失败：HTTP ${response.statusCode}');
      }
      final contentLength = response.contentLength;
      final total = contentLength > 0 ? contentLength : expectedSize;
      final out = target.openWrite();
      sink = out;
      var received = 0;
      await for (final chunk in response.timeout(const Duration(seconds: 45))) {
        out.add(chunk);
        received += chunk.length;
        onProgress(received, total);
      }
      await out.flush();
      await out.close();
      sink = null;
    } finally {
      try {
        await sink?.close();
      } catch (_) {}
      client.close(force: true);
    }
  }

  /// 下载并安装当前新版本；返回需要提示用户的文案，Windows 会直接退出交给安装程序。
  Future<String?> startUpdate() async {
    if (downloading || verifying || installing) return null;
    downloadError = null;
    try {
      var file = downloadedFile;
      if (file == null || !file.existsSync()) {
        file = await downloadLatest();
      }
      return await _installFile(file);
    } on UpdateException catch (e) {
      downloading = false;
      verifying = false;
      installing = false;
      downloadError = e.message;
      notifyListeners();
      return null;
    } catch (e) {
      downloading = false;
      verifying = false;
      installing = false;
      downloadError = '安装失败：$e';
      notifyListeners();
      return null;
    }
  }

  Future<String?> _installFile(File file) async {
    if (Platform.isAndroid) {
      installing = true;
      notifyListeners();
      final result = await _installAndroid(file);
      installing = false;
      notifyListeners();
      return result;
    }
    if (Platform.isLinux) {
      installing = true;
      notifyListeners();
      final outcome = await _installLinuxDeb(file);
      installing = false;
      notifyListeners();
      switch (outcome) {
        case LinuxDebInstallOutcome.installed:
          return '更新已安装，请重启应用生效';
        case LinuxDebInstallOutcome.manualOpened:
          return '已打开安装包，请手动确认安装';
        case LinuxDebInstallOutcome.manualPath:
          return '无法自动打开安装包，请手动安装 ${file.path}';
      }
    }
    if (Platform.isWindows) {
      installing = true;
      notifyListeners();
      try {
        await Process.start(file.path, const [
          '/SILENT',
          '/CLOSEAPPLICATIONS',
          '/RESTARTAPPLICATIONS',
        ], mode: ProcessStartMode.detached);
      } catch (_) {
        installing = false;
        notifyListeners();
        throw UpdateException('无法启动安装程序，请手动运行 ${file.path}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 700));
      exit(0);
    }
    final ok = await openExternalUrl(file.path);
    return ok ? '已打开安装包，请手动安装' : '无法自动安装，请手动打开 ${file.path}';
  }

  Future<String> _installAndroid(File file) async {
    try {
      final result = await const MethodChannel('nagigram/platform')
          .invokeMethod<String>('installApk', {'path': file.path});
      switch (result) {
        case 'started':
          return '已打开系统安装器，请确认安装';
        case 'permission':
          return '请在「安装未知应用」中允许本应用，返回后自动继续安装';
        case 'missing':
          return '安装包文件不存在，请重新下载';
        default:
          return '无法打开系统安装器，请到 GitHub Releases 手动下载';
      }
    } catch (_) {
      return '无法打开系统安装器，请到 GitHub Releases 手动下载';
    }
  }

  Future<LinuxDebInstallOutcome> _installLinuxDeb(File deb) async {
    final pkexec = _which('pkexec');
    if (pkexec != null) {
      final apt = _which('apt-get') ?? _which('apt');
      final dpkg = _which('dpkg');
      List<String>? args;
      if (apt != null) {
        args = [apt, 'install', '-y', deb.path];
      } else if (dpkg != null) {
        args = [dpkg, '-i', deb.path];
      }
      if (args != null) {
        try {
          final result = await Process.run(pkexec, args);
          if (result.exitCode == 0) {
            return LinuxDebInstallOutcome.installed;
          }
        } catch (_) {}
      }
    }
    if (await _openWithXdg(deb.path)) {
      return LinuxDebInstallOutcome.manualOpened;
    }
    if (await _openWithXdg(deb.parent.path)) {
      return LinuxDebInstallOutcome.manualOpened;
    }
    return LinuxDebInstallOutcome.manualPath;
  }

  Future<bool> _openWithXdg(String target) async {
    final xdg = _which('xdg-open');
    if (xdg == null) return false;
    try {
      await Process.start(xdg, [target], mode: ProcessStartMode.detached);
      return true;
    } catch (_) {
      return false;
    }
  }

  String? _which(String name) {
    if (name.contains('/')) return File(name).existsSync() ? name : null;
    final path = Platform.environment['PATH'] ?? '';
    for (final part in path.split(':')) {
      if (part.isEmpty) continue;
      final candidate = '$part${Platform.pathSeparator}$name';
      if (File(candidate).existsSync()) return candidate;
    }
    for (final fallback in const [
      '/usr/bin',
      '/bin',
      '/usr/sbin',
      '/sbin',
      '/usr/local/bin',
    ]) {
      final candidate = '$fallback/$name';
      if (File(candidate).existsSync()) return candidate;
    }
    return null;
  }

  static String? _sha256FromDigest(String? digest) {
    final m = RegExp(r'^sha256:([0-9a-fA-F]{64})$')
        .firstMatch(digest?.trim() ?? '');
    return m?.group(1)?.toLowerCase();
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
      final r = await Process.run('rundll32', [
        'url.dll,FileProtocolHandler',
        target,
      ]);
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
