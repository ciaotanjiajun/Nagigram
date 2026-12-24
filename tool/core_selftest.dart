// Rust 核心自检：加载 telegram_core.dll + tdjson.dll，跑通配置、广告词、账号生命周期。
// 运行：cd src && dart run tool/core_selftest.dart
import 'dart:io';

import 'package:telegram_client/core/rust_core.dart';

Future<void> main() async {
  var pass = 0;
  var fail = 0;
  void check(String name, bool ok, [String extra = '']) {
    if (ok) {
      pass++;
      stdout.writeln('PASS  $name ${extra.isEmpty ? '' : '($extra)'}');
    } else {
      fail++;
      stdout.writeln('FAIL  $name ${extra.isEmpty ? '' : '($extra)'}');
    }
  }

  // 自检时把部署目录加到 LoadLibrary 搜索路径
  final core = RustCore.load();
  stdout.writeln('core version=${core.version}');
  check('core version', core.version == '0.1.0');

  final dataDir = Directory.systemTemp.createTempSync('tg_core_selftest_').path;
  final rc = core.init(dataDir);
  check('tg_init', rc == 0, 'rc=$rc');
  check('tdlib available', core.tdlibAvailable, core.lastError());

  check('config set api', core.configSet('api_id', '12345') == 0);
  check('config set rules', core.configSet('adblock_rules', '广告\nspam') == 0);
  check('config set enabled', core.configSet('adblock_enabled', 'true') == 0);
  final cfg = core.getConfig();
  check('config roundtrip', cfg['api_id'] == '12345' && cfg['adblock_rules'] == '广告\nspam' && cfg['adblock_enabled'] == 'true', '$cfg');

  check('adblock hit cn', core.adblockCheck('这是一条广告消息'));
  check('adblock hit case-insensitive', core.adblockCheck('BUY SPAM NOW'));
  check('adblock pass', !core.adblockCheck('正常聊天内容'));

  // 用假凭据创建账号：TDLib 应能创建客户端并回报错误（不会崩溃）
  final handle = core.accountCreate(123456, '0123456789abcdef0123456789abcdef', 'selftest');
  check('account create handle', handle > 0, 'handle=$handle');
  if (handle > 0) {
    final events = <Map<String, dynamic>>[];
    core.startPolling((h, d) {
      if (h == handle) events.add(d);
    }, intervalMs: 20);
    final sw = Stopwatch()..start();
    while (sw.elapsedMilliseconds < 4000 && events.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    core.stopPolling();
    final hasAuth = events.any((e) => e['@type'] == 'updateAuthorizationState');
    final hasError = events.any((e) => e['@type'] == 'error');
    check('account events received', events.isNotEmpty, 'events=${events.length}');
    check('auth state event', hasAuth, events.take(2).toList().toString());
    check('invalid api error surfaced', hasError, events.where((e) => e['@type'] == 'error').toList().toString());
    final drc = core.accountDestroy(handle);
    check('account destroy', drc == 0, 'rc=$drc');
    check('account count 0', core.accountCount == 0);
  }

  Directory(dataDir).deleteSync(recursive: true);
  stdout.writeln('\nRESULT pass=$pass fail=$fail');
  exit(fail == 0 ? 0 : 1);
}