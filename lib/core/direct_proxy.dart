import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'app_state.dart';
import 'app_version.dart';
import 'td_account.dart';

/// 一个 MTProto 代理节点（MTProxy）。[secret] 为 32/34 位十六进制，
/// 以 `ee` 开头的 34+ 位是 FakeTLS 伪装密钥。
class MtProxy {
  MtProxy({required this.host, required this.port, required this.secret});

  final String host;
  final int port;
  final String secret;

  String get key => '$host:$port:$secret';

  bool get isFakeTls => secret.startsWith('ee') && secret.length > 34;

  String get protocolLabel => isFakeTls ? 'FakeTLS' : 'MTProto';

  String get display => '$host:$port';

  /// TDLib 1.8.72 的 Proxy 对象（注意类名是小写 p 的 proxyTypeMtproto）。
  Map<String, dynamic> toTdlib() => {
        '@type': 'proxy',
        'server': host,
        'port': port,
        'type': {'@type': 'proxyTypeMtproto', 'secret': secret},
      };

  Map<String, dynamic> toJson() => {'host': host, 'port': port, 'secret': secret};

  static MtProxy? fromJson(dynamic raw) {
    if (raw == null) return null;
    dynamic v = raw;
    if (v is String) {
      if (v.trim().isEmpty) return null;
      try {
        v = jsonDecode(v);
      } catch (_) {
        return null;
      }
    }
    if (v is! Map) return null;
    final host = (v['host'] ?? v['server'] ?? '').toString().trim();
    final port = v['port'] is num ? (v['port'] as num).toInt() : int.tryParse('${v['port']}') ?? 0;
    final secret = (v['secret'] ?? '').toString().trim().toLowerCase();
    if (!_validHost(host) || port <= 0 || port > 65535 || !_validSecret(secret)) return null;
    return MtProxy(host: host, port: port, secret: secret);
  }

  /// 解析 `tg://proxy?server=&port=&secret=`、`https://t.me/proxy?...` 或 `host:port:secret`。
  static MtProxy? parseLink(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return null;
    final q = s.indexOf('?');
    if (q >= 0) {
      final params = <String, String>{};
      for (final kv in s.substring(q + 1).split('&')) {
        final i = kv.indexOf('=');
        if (i <= 0) continue;
        try {
          params[Uri.decodeComponent(kv.substring(0, i))] = Uri.decodeComponent(kv.substring(i + 1));
        } catch (_) {
          params[kv.substring(0, i)] = kv.substring(i + 1);
        }
      }
      return fromJson({
        'host': params['server'] ?? '',
        'port': params['port'] ?? '',
        'secret': params['secret'] ?? '',
      });
    }
    // host:port:secret（也接受 host|port|secret）
    final sep = s.contains(':') ? ':' : (s.contains('|') ? '|' : '');
    if (sep.isEmpty) return null;
    s = s.replaceAll('|', ':');
    final parts = s.split(':');
    if (parts.length != 3) return null;
    return fromJson({'host': parts[0], 'port': parts[1], 'secret': parts[2]});
  }

  static bool _validHost(String h) =>
      h.isNotEmpty && h.length <= 255 && !h.contains(RegExp(r'\s')) && !h.contains('/');

  static bool _validSecret(String s) =>
      s.length >= 32 && s.length <= 256 && s.length.isEven && RegExp(r'^[0-9a-f]+$').hasMatch(s);
}

class ProxyTestResult {
  ProxyTestResult({required this.proxy, required this.ok, required this.ms, this.error = ''});

  final MtProxy proxy;
  final bool ok;
  final int ms;
  final String error;
}

/// 「免代理直连」三步自检（仿 Pexiov NetworkScreen 的检查结果列表）。
class DirectStep {
  DirectStep(this.title);

  final String title;
  String detail = '';

  /// wait / run / ok / fail
  String state = 'wait';
}

/// 自动网络路由控制器（与音乐项目同思路：优先直连，连不上自动免代理，静默完成）：
/// - 启动时一律先走**直连**（不把上次缓存的代理直接套到账号）；
/// - 监听账号的 TDLib 连接状态：持续连接中 / 等待网络约 4.5 秒仍连不上，
///   后台静默拉取公开 MTProxy 节点，用 `testProxy` 实测并选最快线路，
///   通过 `addProxy` / `enableProxy` 应用到账号，全程不弹窗、不需要用户操作；
/// - 已登录账号在登录就绪后自动补应用当前线路；下次启动重新从直连开始；
/// - 设置页只展示当前状态与诊断信息，可配置备用自定义节点（默认公共列表）。
class DirectConnectController extends ChangeNotifier {
  DirectConnectController(this._state) {
    final cfg = _state.config;
    manual = cfg['direct_proxy_manual'] ?? '';
    best = MtProxy.fromJson(cfg['direct_proxy_best']);
    bestMs = int.tryParse(cfg['direct_proxy_best_ms'] ?? '');
    testedAt = cfg['direct_proxy_tested_at'] ?? '';
  }

  final AppState _state;

  /// 公开、自动更新、经真实连接验证的 MTProxy 列表（纯文本，每行一个 tg:// 或 t.me 链接）。
  static const List<String> sources = [
    'https://raw.githubusercontent.com/0xRadikal/Free-Telegram-Proxy/main/top100.txt',
    'https://raw.githubusercontent.com/0xRadikal/Free-Telegram-Proxy/main/faketls/tg.txt',
    'https://raw.githubusercontent.com/SoliSpirit/mtproto/master/verified.txt',
  ];

  /// 每批的候选节点数量（单批内并发测试）。
  static const int _batch = 4;

  /// 最多测试的候选数量，避免一直测下去。
  static const int _maxCandidates = 16;

  /// 本次启动是否已因直连不可用而切到免代理线路（不持久化：每次启动都重新优先直连）。
  bool fallbackActive = false;

  /// 直连连续不健康多久后触发自动回退。
  static const Duration directGrace = Duration(milliseconds: 4500);

  /// 自动回退失败后的重试间隔。
  static const Duration retryInterval = Duration(seconds: 25);

  String manual = '';
  MtProxy? best;
  int? bestMs;
  String testedAt = '';

  Timer? _connectTimer;
  Timer? _retryTimer;
  bool _running = false;
  String _phase = 'idle'; // idle / fetching / testing / applying / done / error
  String _error = '';
  int _tested = 0;
  int _total = 0;
  int _runToken = 0;
  bool _disposed = false;
  List<DirectStep> _steps = [];
  List<ProxyTestResult> _results = [];

  TdAccount? _probe;
  final Set<String> _appliedKeys = {};

  bool get running => _running;
  String get phase => _phase;
  String get error => _error;
  int get tested => _tested;
  int get total => _total;
  List<DirectStep> get steps => List.unmodifiable(_steps);
  List<ProxyTestResult> get results => List.unmodifiable(_results);

  /// connecting / probing / direct / proxy / error
  String get routeState {
    if (fallbackActive) return 'proxy';
    if (_running) return 'probing';
    if (_phase == 'error') return 'error';
    return 'direct';
  }

  String get statusText {
    if (fallbackActive) {
      if (best != null) {
        final ms = bestMs == null ? '' : ' · 约 $bestMs ms';
        return '直连不可用，已自动启用免代理线路：${best!.display} · ${best!.protocolLabel}$ms';
      }
      return '已自动启用免代理线路';
    }
    if (_running) {
      switch (_phase) {
        case 'fetching':
          return '直连不可用，正在后台获取公共 MTProxy 节点…';
        case 'testing':
          return _total > 0 ? '直连不可用，正在后台实测免代理线路 $_tested/$_total…' : '直连不可用，正在后台实测免代理线路…';
        case 'applying':
          return '直连不可用，正在后台启用免代理线路…';
        default:
          return '直连不可用，正在后台切换免代理线路…';
      }
    }
    if (_phase == 'error') {
      return '直连不可用，暂时没有可用的免代理线路${retryTimerActive ? '，稍后自动重试' : ''}';
    }
    return '优先直连：当前直接连接 Telegram；连不上时自动在后台启用免代理线路';
  }

  bool get retryTimerActive => _retryTimer?.isActive ?? false;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  // ─────────────── 自动路由：优先直连，失败静默回退 ───────────────

  /// 账号状态变化时调用（由 AppState._onAccountChanged 转发）。
  void onAccountChanged() {
    if (_disposed || _state.demo || fallbackActive || _running) return;
    final acc = _state.account;
    if (acc == null || acc.demo || acc.handle <= 0) return;
    if (acc.authState == 'closed' || acc.authState == 'error') return;
    final cs = acc.connectionState;
    final healthy = cs == 'connectionStateReady' || cs == 'connectionStateUpdating';
    final bad = cs == 'connectionStateConnecting' || cs == 'connectionStateWaitingForNetwork';
    if (healthy) {
      _cancelConnectTimer();
      _retryTimer?.cancel();
      _retryTimer = null;
      return;
    }
    if (!bad) return;
    if (_connectTimer != null && _connectTimer!.isActive) return;
    _connectTimer = Timer(directGrace, () {
      _connectTimer = null;
      if (_disposed || fallbackActive || _running) return;
      final cur = _state.account;
      if (cur == null || cur.demo || cur.handle <= 0) return;
      final c = cur.connectionState;
      if (c != 'connectionStateConnecting' && c != 'connectionStateWaitingForNetwork') return;
      _state.core.log('auto route: direct unavailable (${cur.key} $c), probing mtproxy silently');
      unawaited(runCheck());
    });
  }

  void _cancelConnectTimer() {
    _connectTimer?.cancel();
    _connectTimer = null;
  }

  void _scheduleRetry() {
    if (_disposed || _state.demo || fallbackActive) return;
    _retryTimer?.cancel();
    _retryTimer = Timer(retryInterval, () {
      _retryTimer = null;
      if (_disposed || fallbackActive || _running) return;
      final acc = _state.account;
      if (acc == null || acc.demo || acc.handle <= 0) return;
      final cs = acc.connectionState;
      if (cs != 'connectionStateConnecting' && cs != 'connectionStateWaitingForNetwork') return;
      _state.core.log('auto route: retry mtproxy fallback');
      unawaited(runCheck());
    });
  }

  /// 启动账号时强制恢复直连（清掉 TDLib 数据库里可能残留的上次代理启用状态）。
  /// TDLib client 刚创建时偶发来不及响应 `disableProxy`，短延迟重试几次，确保不沿用旧代理。
  Future<void> resetToDirect(TdAccount acc) async {
    if (acc.demo || acc.handle <= 0) return;
    String lastErr = '';
    for (var attempt = 0; attempt < 3; attempt++) {
      if (acc.handle <= 0 || acc.authState == 'closed') return;
      try {
        await acc.invoke('disableProxy', null, const Duration(seconds: 2));
        _appliedKeys.remove(acc.key);
        _state.core.log('auto route: start with direct (disableProxy ${acc.key}, attempt ${attempt + 1})');
        return;
      } catch (e) {
        lastErr = '$e';
        // 启动阶段的 TDLib 还没就绪时等一会再试；不改用任何代理，保持优先直连。
        await Future<void>.delayed(Duration(milliseconds: 900 * (attempt + 1)));
      }
    }
    _state.core.log('auto route: start direct reset failed ${acc.key}: $lastErr');
  }

  /// 把当前已选中的免代理线路应用到指定账号（用于回退期间新启动/刚就绪的账号）。
  Future<void> applyActiveToAccount(TdAccount acc) async {
    if (!fallbackActive || acc.demo || acc.handle <= 0) return;
    final p = best;
    if (p == null) return;
    try {
      await applyProxy(acc, p);
      _appliedKeys.add(acc.key);
      _state.core.log('auto route: applied to ${acc.key}: ${p.display}');
    } catch (e) {
      _state.core.log('auto route: apply to ${acc.key} failed: $e');
    }
  }

  // ─────────────── 自定义节点 ───────────────

  /// 保存自定义 MTProxy；传空字符串恢复使用内置公共列表。格式错误返回 false。
  Future<bool> setManual(String raw) async {
    final s = raw.trim();
    if (s.isNotEmpty && MtProxy.parseLink(s) == null) return false;
    _state.setSetting('direct_proxy_manual', s);
    manual = s;
    _notify();
    if (fallbackActive) await runCheck();
    return true;
  }

  /// 重新拉列表并实测（设置页手动重测 / 自动回退共用）。
  Future<void> runCheck() async {
    final token = ++_runToken;
    _running = true;
    _phase = 'fetching';
    _error = '';
    _tested = 0;
    _total = 0;
    _results = [];
    _steps = [
      DirectStep('获取 MTProxy 节点列表')..state = 'run',
      DirectStep('TDLib testProxy 实测连通性'),
      DirectStep('应用到账号'),
    ];
    _steps[0].detail = '正在获取…';
    _notify();

    try {
      // 1. 候选列表：手工 > 公共列表
      final candidates = <MtProxy>[];
      final manualProxy = MtProxy.parseLink(manual);
      if (manualProxy != null) {
        candidates.add(manualProxy);
        _finishStep(0, 'ok', '使用自定义节点 ${manualProxy.display}');
      } else {
        final fetched = await _fetchCandidates();
        for (final p in fetched) {
          if (!candidates.any((e) => e.key == p.key)) candidates.add(p);
        }
        if (candidates.isEmpty) {
          _finishStep(0, 'fail', '公共列表获取失败或为空');
          _fail('无法获取公共 MTProxy 节点列表，请检查网络，或填写自定义 MTProxy');
          return;
        }
        _finishStep(0, 'ok', '共 ${candidates.length} 个节点，取前 ${math.min(candidates.length, _maxCandidates)} 个测速');
      }
      if (token != _runToken) return;

      // 2. 测速：每批并行，出现可用节点且凑够 2 个即停
      _phase = 'testing';
      _total = math.min(candidates.length, _maxCandidates);
      _steps[1].state = 'run';
      _steps[1].detail = '0/$_total';
      _notify();

      final tester = _resolveTester();
      ProxyTestResult? fastest;
      var okCount = 0;
      for (var i = 0; i < _total; i += _batch) {
        if (token != _runToken) return;
        final end = math.min(i + _batch, _total);
        final batch = candidates.sublist(i, end);
        final res = await Future.wait(batch.map((p) => tester != null ? _probeTdlib(tester, p) : _probeTcp(p)));
        if (token != _runToken) return;
        _results.addAll(res);
        _tested = _results.length;
        for (final r in res) {
          if (r.ok) {
            okCount++;
            if (fastest == null || r.ms < fastest.ms) fastest = r;
          }
        }
        _sortResults();
        _steps[1].detail = '已测 $_tested/$_total，可用 $okCount 个';
        _notify();
        if (okCount >= 2) break;
      }

      if (token != _runToken) return;
      if (fastest == null) {
        _finishStep(1, 'fail', '$_tested 个节点全部不可用');
        _fail('未找到可用的免代理节点 · 公开节点可能暂时失效，请稍后重试或填写自定义 MTProxy');
        return;
      }
      _finishStep(1, 'ok', '最快 ${fastest.proxy.display} · ${fastest.ms} ms · ${fastest.proxy.protocolLabel}');

      // 3. 应用
      _phase = 'applying';
      _steps[2].state = 'run';
      _steps[2].detail = '正在应用…';
      _notify();
      best = fastest.proxy;
      bestMs = fastest.ms;
      testedAt = DateTime.now().toIso8601String();
      _state.setSetting('direct_proxy_best', jsonEncode(best!.toJson()));
      _state.setSetting('direct_proxy_best_ms', '$bestMs');
      _state.setSetting('direct_proxy_tested_at', testedAt);

      if (_state.demo) {
        fallbackActive = true;
        _finishStep(2, 'ok', '演示模式：已完成真实测速，登录后自动应用');
      } else {
        var applied = 0;
        final fails = <String>[];
        // 优先直连失败后：对当前所有非演示账号尝试应用（未登录但有有效 api_id 的账号通常也可 addProxy）
        for (final acc in _state.accounts) {
          if (acc.demo || acc.handle <= 0) continue;
          try {
            await applyProxy(acc, best!);
            _appliedKeys.add(acc.key);
            applied++;
          } catch (e) {
            fails.add('${acc.key}：$e');
          }
        }
        fallbackActive = true;
        _retryTimer?.cancel();
        _retryTimer = null;
        if (applied > 0) {
          _finishStep(2, 'ok', '已静默对 $applied 个账号启用免代理线路');
          if (fails.isNotEmpty) _steps[2].detail += ' · ${fails.first} 登录就绪后自动补应用';
        } else {
          _finishStep(2, 'ok', '线路已保存，账号登录就绪后自动应用');
          _steps[2].detail = fails.isEmpty ? '暂无已登录账号，登录后自动应用' : '${fails.first}，登录就绪后自动应用';
        }
        _state.core.log('auto route: switched to mtproxy ${best!.display} ${bestMs}ms applied=$applied fails=${fails.length}');
      }
      _phase = 'done';
      _state.setSetting('direct_proxy_enabled', 'false'); // 自动路由不持久化启用状态，下次启动仍优先直连
      _state.core.log('direct proxy done: ${best!.display} ${bestMs}ms results=$okCount/${_results.length}');
    } catch (e) {
      if (token == _runToken) _fail('免代理检测出错：$e');
    } finally {
      if (token == _runToken) {
        _running = false;
        _notify();
      }
    }
  }

  void _finishStep(int i, String state, String detail) {
    if (i >= _steps.length) return;
    _steps[i].state = state;
    _steps[i].detail = detail;
    _notify();
  }

  void _fail(String msg) {
    _phase = 'error';
    _error = msg;
    _running = false;
    _state.core.log('direct proxy failed: $msg');
    _scheduleRetry();
    _notify();
  }

  void _sortResults() {
    _results.sort((a, b) {
      if (a.ok != b.ok) return a.ok ? -1 : 1;
      return a.ms.compareTo(b.ms);
    });
  }

  // ─────────────── 节点列表 ───────────────

  Future<List<MtProxy>> _fetchCandidates() async {
    final texts = await Future.wait(sources.map((u) => _httpGet(u).catchError((_) => '')));
    final out = <MtProxy>[];
    final seen = <String>{};
    for (final text in texts) {
      if (text.isEmpty) continue;
      for (final line in const LineSplitter().convert(text)) {
        final p = MtProxy.parseLink(line);
        if (p == null || !seen.add(p.key)) continue;
        out.add(p);
      }
    }
    // FakeTLS 节点优先（更难被识别阻断），其余保持原顺序
    final fake = out.where((p) => p.isFakeTls).toList();
    final other = out.where((p) => !p.isFakeTls).toList();
    return [...fake, ...other];
  }

  Future<String> _httpGet(String url) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 10));
      req.headers.set(HttpHeaders.userAgentHeader, 'Nagigram/${AppVersion.display}');
      final res = await req.close().timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) {
        await res.drain<void>();
        throw HttpException('HTTP ${res.statusCode}', uri: Uri.parse(url));
      }
      return await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 12));
    } finally {
      client.close(force: true);
    }
  }

  // ─────────────── testProxy ───────────────

  TdAccount? _resolveTester() {
    final cur = _state.account;
    if (cur != null && !cur.demo && cur.handle > 0 && cur.authState != 'closed' && cur.authState != 'error') {
      return cur;
    }
    final existing = _probe;
    if (existing != null && existing.handle > 0) return existing;
    // 演示/尚未登录：用一个临时 TDLib client 做真实的 testProxy（不需要登录）
    final probe = TdAccount(_state.core)..key = '_netprobe';
    final h = probe.startProbe();
    if (h <= 0) {
      _state.core.log('netprobe create failed: ${_state.core.lastError()}');
      return null;
    }
    _probe = probe;
    _state.registerProbe(probe);
    _state.core.log('netprobe created handle=$h');
    return probe;
  }

  Future<ProxyTestResult> _probeTdlib(TdAccount tester, MtProxy p) async {
    final sw = Stopwatch()..start();
    try {
      final res = await tester.invoke(
        'testProxy',
        {'proxy': p.toTdlib(), 'dc_id': 2, 'timeout': 4.5},
        const Duration(seconds: 8),
      );
      sw.stop();
      if (res['@type'] == 'ok') return ProxyTestResult(proxy: p, ok: true, ms: sw.elapsedMilliseconds);
      return ProxyTestResult(
        proxy: p,
        ok: false,
        ms: sw.elapsedMilliseconds,
        error: (res['message'] as String?) ?? '不可用',
      );
    } catch (e) {
      sw.stop();
      return ProxyTestResult(proxy: p, ok: false, ms: sw.elapsedMilliseconds, error: '$e');
    }
  }

  /// TDLib 不可用时的兜底：仅测 TCP 连通性（不能验证 MTProxy 握手）。
  Future<ProxyTestResult> _probeTcp(MtProxy p) async {
    final sw = Stopwatch()..start();
    try {
      final sock = await Socket.connect(p.host, p.port, timeout: const Duration(seconds: 3));
      sock.destroy();
      sw.stop();
      return ProxyTestResult(proxy: p, ok: true, ms: sw.elapsedMilliseconds);
    } catch (e) {
      sw.stop();
      return ProxyTestResult(proxy: p, ok: false, ms: sw.elapsedMilliseconds, error: 'TCP 不可达');
    }
  }

  // ─────────────── 应用 / 恢复 ───────────────

  /// 对单个已登录账号启用代理：已有同节点则 enableProxy，否则 addProxy(enable: true)。
  Future<void> applyProxy(TdAccount acc, MtProxy p) async {
    if (acc.demo || acc.handle <= 0) return;
    int? existing;
    try {
      final res = await acc.invoke('getProxies', null, const Duration(seconds: 6));
      final list = res['proxies'];
      if (list is List) {
        for (final raw in list) {
          if (raw is! Map) continue;
          final t = raw['type'];
          final port = raw['port'] is num ? (raw['port'] as num).toInt() : -1;
          if (raw['server'] == p.host &&
              port == p.port &&
              t is Map &&
              t['secret'] == p.secret &&
              raw['id'] is num) {
            existing = (raw['id'] as num).toInt();
            break;
          }
        }
      }
    } catch (_) {}
    if (existing != null) {
      await acc.invokeChecked('enableProxy', {'proxy_id': existing}, const Duration(seconds: 8));
    } else {
      await acc.invokeChecked('addProxy', {'proxy': p.toTdlib(), 'enable': true}, const Duration(seconds: 8));
    }
  }

  /// 账号刚登录成功时补一次应用（自动回退期间登录就绪的账号）。
  void maybeApplyOnReady() {
    if (!fallbackActive || _state.demo || best == null) return;
    for (final acc in _state.accounts) {
      if (!acc.isReady || acc.handle <= 0 || _appliedKeys.contains(acc.key)) continue;
      _appliedKeys.add(acc.key);
      unawaited(applyActiveToAccount(acc));
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _runToken++;
    _cancelConnectTimer();
    _retryTimer?.cancel();
    _retryTimer = null;
    super.dispose();
  }
}