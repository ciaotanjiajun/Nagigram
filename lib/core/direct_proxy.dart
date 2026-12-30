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

  Map<String, dynamic> toJson() => {
    'host': host,
    'port': port,
    'secret': secret,
  };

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
    final port = v['port'] is num
        ? (v['port'] as num).toInt()
        : int.tryParse('${v['port']}') ?? 0;
    final secret = (v['secret'] ?? '').toString().trim().toLowerCase();
    if (!_validHost(host) || port <= 0 || port > 65535 || !_validSecret(secret))
      return null;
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
          params[Uri.decodeComponent(kv.substring(0, i))] = Uri.decodeComponent(
            kv.substring(i + 1),
          );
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
      h.isNotEmpty &&
      h.length <= 255 &&
      !h.contains(RegExp(r'\s')) &&
      !h.contains('/');

  static bool _validSecret(String s) =>
      s.length >= 32 &&
      s.length <= 256 &&
      s.length.isEven &&
      RegExp(r'^[0-9a-f]+$').hasMatch(s);
}

class ProxyTestResult {
  ProxyTestResult({
    required this.proxy,
    required this.ok,
    required this.ms,
    this.error = '',
  });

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

/// 自动网络路由控制器（免代理线路：启动直接复用上次可用 MTProxy，缺失或失效时静默测速切换）：
/// - 启动不再先尝试直连：已保存可用线路直接复用，没有缓存则立刻后台测速公共 MTProxy 节点；
/// - 监听账号连接状态：复用线路或新线路连接超时后，自动重新拉取并实测可用线路，全程不弹窗；
/// - 已登录账号在登录就绪后自动补应用当前线路；下次启动直接复用最近一次可用线路；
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
  /// 同时包含 GitHub raw 与国内网络更容易直连的镜像；全部并发拉取，谁先可用就用谁。
  static const List<String> sources = [
    'https://raw.githubusercontent.com/0xRadikal/Free-Telegram-Proxy/main/top100.txt',
    'https://raw.githubusercontent.com/0xRadikal/Free-Telegram-Proxy/main/faketls/tg.txt',
    'https://raw.githubusercontent.com/SoliSpirit/mtproto/master/verified.txt',
    'https://cdn.jsdelivr.net/gh/0xRadikal/Free-Telegram-Proxy@main/top100.txt',
    'https://fastly.jsdelivr.net/gh/0xRadikal/Free-Telegram-Proxy@main/top100.txt',
    'https://gh-proxy.com/https://raw.githubusercontent.com/0xRadikal/Free-Telegram-Proxy/main/top100.txt',
  ];

  /// 内置节点快照：当所有远端列表都拉不到时至少还有可测速的候选，
  /// 避免无代理环境下卡在「公共列表获取失败」。
  static const List<String> builtinSeedLinks = [
    'tg://proxy?server=201.51.25.214&port=443&secret=eeaefff5eff19784d7ccdc3da4e3f746f572323438302e7275',
    'tg://proxy?server=18.203.83.89&port=49006&secret=ee71930045b72061b0f735dd53cffa23637777772e706c61792e676f6f676c652e636f6d',
    'tg://proxy?server=66.63.162.192&port=9443&secret=eeaf476670f9161514e051899e390297aa7777772e636c6f7564666c6172652e636f6d',
    'tg://proxy?server=185.99.135.31&port=4430&secret=ee6f5287d83bff30ca701993886bb4acd67777772e636c6f7564666c6172652e636f6d',
    'tg://proxy?server=85.17.89.193&port=443&secret=ee76f6583e6b509d946c56287a9ca59dc362726f7773696e672e79616e6465782e636f6d',
    'tg://proxy?server=82.39.154.188&port=8880&secret=eef706629a776e7fda0a10e5cceaecb5007777772e676f6f676c652e636f6d',
    'tg://proxy?server=37.114.37.93&port=443&secret=ee100bf723c989ac93cf96a44e108fe87e6769746875622e636f6d',
    'tg://proxy?server=85.93.6.151&port=443&secret=eebaed438d54fe5055290134740fe38b467777772e6769746875622e636f6d',
    'tg://proxy?server=proxy.zabuza.ir&port=443&secret=eefadf23ea243b00589feccf3b7f02b8bb7777772e636c6f7564666c6172652e636f6d',
    'tg://proxy?server=190.2.144.63&port=443&secret=eea3c15217ac9f487f3a9c2a1cab661ebb7777772e676f6f676c652e636f6d',
    'tg://proxy?server=51.158.213.119&port=443&secret=ee2a4905e52c0b5fa1b009ec835de0e9b6616d73322e746c67666173742e636f6d',
    'tg://proxy?server=166.0.28.182&port=443&secret=ee91c2a0aabb2de7154e28b743607b92b074672e64616e766f726b2e7375',
    'tg://proxy?server=104.250.239.16&port=12347&secret=ee0791ecfea02ec47e40f8d4583e4a7e767777772e6d6963726f736f66742e636f6d',
    'tg://proxy?server=cdn.turboass.live&port=443&secret=ee51116f4018a2b3dfc9bda286c52afe9f656467652e747572626f6173732e6c697665',
    'tg://proxy?server=194.110.210.199&port=8080&secret=eeeed33a330f3d6a581c33d41186dfc8667777772e676f6f676c652e636f6d',
    'tg://proxy?server=198.44.56.46&port=443&secret=ee623145300dc62f48ed2f253070371de07777772e636c6f7564666c6172652e636f6d',
  ];

  /// 每批的候选节点数量（单批内并发测试）。
  static const int _batch = 6;

  /// 最多测试的候选数量，避免一直测下去。
  static const int _maxCandidates = 18;

  /// 本次启动是否已因直连不可用而切到免代理线路（兼容原自动路由状态；不持久化）。
  bool fallbackActive = false;

  /// 启动时正在复用上次可用线路（不持久化）：给代理握手留出更长时间，
  /// 超过上限仍未就绪才重新跑全网测速，避免把正在连接的缓存线路打断。
  bool _cachedActive = false;

  /// 免代理线路连接不健康多久后触发自动回退重测。
  static const Duration directGrace = Duration(milliseconds: 2200);

  /// 自动回退失败后的重试间隔。
  static const Duration retryInterval = Duration(seconds: 15);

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

  final List<TdAccount> _probes = [];
  final Set<String> _appliedKeys = {};

  bool get running => _running;
  String get phase => _phase;
  String get error => _error;
  int get tested => _tested;
  int get total => _total;
  List<DirectStep> get steps => List.unmodifiable(_steps);
  List<ProxyTestResult> get results => List.unmodifiable(_results);

  /// connecting / probing / proxy / error
  String get routeState {
    if (fallbackActive || (_cachedActive && best != null)) return 'proxy';
    if (_running) return 'probing';
    if (_phase == 'error') return 'error';
    return 'connecting';
  }

  String get statusText {
    if (fallbackActive) {
      if (best != null) {
        final ms = bestMs == null ? '' : ' · 约 $bestMs ms';
        return '已自动启用免代理线路：${best!.display} · ${best!.protocolLabel}$ms';
      }
      return '已自动启用免代理线路';
    }
    if (_cachedActive && best != null) {
      final ms = bestMs == null ? '' : ' · 约 $bestMs ms';
      return '正在复用上次可用免代理线路：${best!.display} · ${best!.protocolLabel}$ms';
    }
    if (_running) {
      switch (_phase) {
        case 'fetching':
          return '正在后台获取公共 MTProxy 节点…';
        case 'testing':
          return _total > 0 ? '正在后台实测免代理线路 $_tested/$_total…' : '正在后台实测免代理线路…';
        case 'applying':
          return '正在后台启用免代理线路…';
        default:
          return '正在后台切换免代理线路…';
      }
    }
    if (_phase == 'error') {
      return '暂时没有可用的免代理线路${retryTimerActive ? '，稍后自动重试' : ''}';
    }
    return '正在准备自动免代理线路';
  }

  bool get retryTimerActive => _retryTimer?.isActive ?? false;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  // ─────────────── 自动路由：复用缓存线路，失效静默重测 ───────────────

  /// 账号状态变化时调用（由 AppState._onAccountChanged 转发）。
  void onAccountChanged() {
    if (_disposed || _state.demo || fallbackActive || _running) return;
    final acc = _state.account;
    if (acc == null || acc.demo || acc.handle <= 0) return;
    if (acc.authState == 'closed' || acc.authState == 'error') return;
    final cs = acc.connectionState;
    final healthy =
        cs == 'connectionStateReady' || cs == 'connectionStateUpdating';
    final bad =
        cs == 'connectionStateConnecting' ||
        cs == 'connectionStateWaitingForNetwork';
    if (healthy) {
      _cancelConnectTimer();
      _retryTimer?.cancel();
      _retryTimer = null;
      return;
    }
    if (!bad) return;
    if (_connectTimer != null && _connectTimer!.isActive) return;
    final grace = _cachedActive ? const Duration(seconds: 4) : directGrace;
    _connectTimer = Timer(grace, () {
      _connectTimer = null;
      if (_disposed || fallbackActive || _running) return;
      final cur = _state.account;
      if (cur == null || cur.demo || cur.handle <= 0) return;
      final c = cur.connectionState;
      if (c != 'connectionStateConnecting' &&
          c != 'connectionStateWaitingForNetwork')
        return;
      _cachedActive = false;
      _state.core.log(
        'auto route: route unavailable (${cur.key} $c), probing mtproxy silently',
      );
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
      if (cs != 'connectionStateConnecting' &&
          cs != 'connectionStateWaitingForNetwork')
        return;
      _state.core.log('auto route: retry mtproxy fallback');
      unawaited(runCheck());
    });
  }

  /// 启动时复用上次验证可用的线路：Rust 端已从磁盘载入同一节点并在 start() 里直接连接，
  /// 这里只标记「正在复用缓存路线」，不要再发 enableProxy 触发一次重复重连。
  void prepareCachedStart(TdAccount acc) {
    if (best == null || acc.demo || acc.handle <= 0) return;
    _cachedActive = true;
    _appliedKeys.add(acc.key);
    _state.core.log('auto route: reuse cached ${best!.display} for ${acc.key}');
  }

  /// 启动时没有可用缓存线路：不先等待直连，立刻在后台测速并启用免代理线路。
  void startAutoRouteOnBoot(TdAccount acc) {
    if (_disposed || _state.demo || acc.demo || acc.handle <= 0) return;
    if (fallbackActive || _running) return;
    _cachedActive = false;
    _state.core.log(
      'auto route: no cached proxy for ${acc.key}, probing mtproxy',
    );
    unawaited(runCheck());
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
      DirectStep('本地核心 testProxy 实测连通性'),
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
        final seedOnly = candidates.isEmpty;
        if (seedOnly) {
          for (final link in builtinSeedLinks) {
            final p = MtProxy.parseLink(link);
            if (p != null && !candidates.any((e) => e.key == p.key)) {
              candidates.add(p);
            }
          }
        } else if (candidates.length < _maxCandidates) {
          // 远程列表偏旧时补入内置快照，增加首批可用线路数量。
          for (final link in builtinSeedLinks) {
            if (candidates.length >= _maxCandidates) break;
            final p = MtProxy.parseLink(link);
            if (p != null && !candidates.any((e) => e.key == p.key)) {
              candidates.add(p);
            }
          }
        }
        if (candidates.isEmpty) {
          _finishStep(0, 'fail', '公共列表获取失败或为空');
          _fail('无法获取公共 MTProxy 节点列表，请检查网络，或填写自定义 MTProxy');
          return;
        }
        final first = math.min(candidates.length, _maxCandidates);
        if (seedOnly) {
          _finishStep(
            0,
            'ok',
            '公共列表不可达，改用内置节点快照 ${candidates.length} 个，取前 $first 个测速',
          );
        } else {
          _finishStep(0, 'ok', '共 ${candidates.length} 个节点，取前 $first 个测速');
        }
      }
      if (token != _runToken) return;

      // 2. 测速：每批并行，首批出现可用节点立即选定并进入应用
      _phase = 'testing';
      _total = math.min(candidates.length, _maxCandidates);
      _steps[1].state = 'run';
      _steps[1].detail = '0/$_total';
      _notify();

      ProxyTestResult? fastest;
      var okCount = 0;
      for (var i = 0; i < _total; i += _batch) {
        if (token != _runToken) return;
        final end = math.min(i + _batch, _total);
        final batch = candidates.sublist(i, end);
        final testers = List<TdAccount?>.generate(
          batch.length,
          (j) => _testerFor((i + j) % _batch),
        );
        final res = await Future.wait([
          for (var j = 0; j < batch.length; j++)
            testers[j] != null
                ? _probeTdlib(testers[j]!, batch[j])
                : _probeTcp(batch[j]),
        ]);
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
        if (okCount >= 1) break;
      }

      if (token != _runToken) return;
      if (fastest == null) {
        _finishStep(1, 'fail', '$_tested 个节点全部不可用');
        _fail('未找到可用的免代理节点 · 公开节点可能暂时失效，请稍后重试或填写自定义 MTProxy');
        return;
      }
      _finishStep(
        1,
        'ok',
        '最快 ${fastest.proxy.display} · ${fastest.ms} ms · ${fastest.proxy.protocolLabel}',
      );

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
        // 对当前所有非演示账号尝试应用（未登录但有有效 api_id 的账号通常也可 addProxy）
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
        if (applied == 0 &&
            fails.isNotEmpty &&
            _state.accounts.any((a) => !a.demo && a.handle > 0)) {
          _finishStep(2, 'fail', fails.first);
          _fail('免代理线路连接失败，稍后自动重试：${fails.first}');
          return;
        }
        fallbackActive = true;
        _retryTimer?.cancel();
        _retryTimer = null;
        if (applied > 0) {
          _finishStep(2, 'ok', '已静默对 $applied 个账号启用免代理线路');
          if (fails.isNotEmpty)
            _steps[2].detail += ' · ${fails.first} 登录就绪后自动补应用';
        } else {
          _finishStep(2, 'ok', '线路已保存，账号登录就绪后自动应用');
          _steps[2].detail = fails.isEmpty
              ? '暂无已登录账号，登录后自动应用'
              : '${fails.first}，登录就绪后自动应用';
        }
        _state.core.log(
          'auto route: switched to mtproxy ${best!.display} ${bestMs}ms applied=$applied fails=${fails.length}',
        );
      }
      _phase = 'done';
      _state.setSetting(
        'direct_proxy_enabled',
        'false',
      ); // 自动路由直接复用缓存线路，不依赖历史手动启用状态
      _state.core.log(
        'direct proxy done: ${best!.display} ${bestMs}ms results=$okCount/${_results.length}',
      );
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

  /// 把若干份 MTProxy 文本解析成去重候选，FakeTLS 节点排在最前。
  /// 独立成纯函数，方便对镜像文本与内置节点快照做单元测试。
  static List<MtProxy> parseCandidates(Iterable<String> texts) {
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
    final fake = out.where((p) => p.isFakeTls).toList();
    final other = out.where((p) => !p.isFakeTls).toList();
    return [...fake, ...other];
  }

  /// 内置节点快照解析结果；所有远端列表都不可达时用它兜底。
  static List<MtProxy> builtinSeeds() =>
      parseCandidates([builtinSeedLinks.join('\n')]);

  Future<List<MtProxy>> _fetchCandidates() async {
    // 所有镜像并发拉取，任意一个先返回可用候选就立即进入测速；
    // 不等待最慢的源（此前 Future.wait 会被单个 7 秒超时的源拖住）。
    final completer = Completer<List<MtProxy>>();
    final texts = <String>[];
    var pending = sources.length;
    Timer? settle;
    Timer? cap;

    void finish() {
      if (completer.isCompleted) return;
      settle?.cancel();
      cap?.cancel();
      completer.complete(parseCandidates(texts));
    }

    cap = Timer(const Duration(seconds: 4), finish);
    for (final url in sources) {
      unawaited(
        _httpGet(url)
            .then((text) {
              if (completer.isCompleted || text.trim().isEmpty) return;
              texts.add(text);
              if (parseCandidates([text]).isNotEmpty) {
                // 首个可用源到达后再给其他快速镜像 220ms 合并结果，随后立刻开测。
                settle ??= Timer(const Duration(milliseconds: 220), finish);
              }
            })
            .catchError((_) {})
            .whenComplete(() {
              pending--;
              if (pending <= 0) finish();
            }),
      );
    }
    return completer.future;
  }

  Future<String> _httpGet(String url) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 2200);
    try {
      final req = await client
          .getUrl(Uri.parse(url))
          .timeout(const Duration(milliseconds: 2800));
      req.headers.set(
        HttpHeaders.userAgentHeader,
        'Nagigram/${AppVersion.display}',
      );
      final res = await req.close().timeout(const Duration(milliseconds: 3500));
      if (res.statusCode != 200) {
        await res.drain<void>();
        throw HttpException('HTTP ${res.statusCode}', uri: Uri.parse(url));
      }
      return await res
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(milliseconds: 3500));
    } finally {
      client.close(force: true);
    }
  }

  // ─────────────── testProxy ───────────────

  TdAccount? _testerFor(int slot) {
    // 测速一律用独立的临时账号线程池：不占用已登录账号正在启动/重连的线程，
    // 4 个并发槽位让同一批的 4 个代理真正并行握手测速。
    final index = slot.abs() % _batch;
    while (_probes.length <= index) {
      final i = _probes.length;
      final probe = TdAccount(_state.core)..key = '_netprobe_$i';
      final h = probe.startProbe();
      if (h <= 0) {
        _state.core.log('netprobe create failed: ${_state.core.lastError()}');
        return null;
      }
      _probes.add(probe);
      _state.registerProbe(probe);
      _state.core.log('netprobe created slot=$i handle=$h');
    }
    final probe = _probes[index];
    if (probe.handle <= 0 ||
        probe.authState == 'closed' ||
        probe.authState == 'error') {
      final h = probe.startProbe();
      if (h <= 0) {
        _state.core.log('netprobe recreate failed: ${_state.core.lastError()}');
        return null;
      }
    }
    return probe;
  }

  Future<ProxyTestResult> _probeTdlib(TdAccount tester, MtProxy p) async {
    final sw = Stopwatch()..start();
    try {
      final res = await tester.invoke('testProxy', {
        'proxy': p.toTdlib(),
        'dc_id': 2,
        'timeout': 3.0,
      }, const Duration(seconds: 5));
      sw.stop();
      if (res['@type'] == 'ok')
        return ProxyTestResult(proxy: p, ok: true, ms: sw.elapsedMilliseconds);
      return ProxyTestResult(
        proxy: p,
        ok: false,
        ms: sw.elapsedMilliseconds,
        error: (res['message'] as String?) ?? '不可用',
      );
    } catch (e) {
      sw.stop();
      return ProxyTestResult(
        proxy: p,
        ok: false,
        ms: sw.elapsedMilliseconds,
        error: '$e',
      );
    }
  }

  /// TDLib 不可用时的兜底：仅测 TCP 连通性（不能验证 MTProxy 握手）。
  Future<ProxyTestResult> _probeTcp(MtProxy p) async {
    final sw = Stopwatch()..start();
    try {
      final sock = await Socket.connect(
        p.host,
        p.port,
        timeout: const Duration(seconds: 3),
      );
      sock.destroy();
      sw.stop();
      return ProxyTestResult(proxy: p, ok: true, ms: sw.elapsedMilliseconds);
    } catch (e) {
      sw.stop();
      return ProxyTestResult(
        proxy: p,
        ok: false,
        ms: sw.elapsedMilliseconds,
        error: 'TCP 不可达',
      );
    }
  }

  // ─────────────── 应用 / 恢复 ───────────────

  /// 对单个已登录账号启用代理：已有同节点则 enableProxy，否则 addProxy(enable: true)。
  Future<void> applyProxy(TdAccount acc, MtProxy p) async {
    if (acc.demo || acc.handle <= 0) return;
    int? existing;
    try {
      final res = await acc.invoke(
        'getProxies',
        null,
        const Duration(seconds: 6),
      );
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
      await acc.invokeChecked('enableProxy', {
        'proxy_id': existing,
      }, const Duration(seconds: 9));
    } else {
      await acc.invokeChecked('addProxy', {
        'proxy': p.toTdlib(),
        'enable': true,
      }, const Duration(seconds: 9));
    }
  }

  /// 账号刚登录成功时补一次应用（自动回退期间登录就绪的账号）。
  void maybeApplyOnReady() {
    if (!fallbackActive || _state.demo || best == null) return;
    for (final acc in _state.accounts) {
      if (!acc.isReady || acc.handle <= 0 || _appliedKeys.contains(acc.key))
        continue;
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
    for (final p in _probes) {
      if (p.handle > 0) p.disposeAccount();
    }
    _probes.clear();
    super.dispose();
  }
}
