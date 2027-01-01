import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'core/app_state.dart';
import 'core/system_accent.dart';
import 'core/telegram_link_service.dart';
import 'ui/hashtag_search_page.dart';
import 'ui/home_page.dart';
import 'ui/app_lock_page.dart';
import 'ui/login_page.dart';
import 'ui/theme.dart';

/// 把 Dart 未捕获异常追加写入数据目录 logs/crash.log；没有数据目录时静默跳过。
void _appendCrashLog(String? dataDir, String context, Object error, StackTrace? stack) {
  final dir = dataDir?.trim() ?? '';
  if (dir.isEmpty) return;
  try {
    final sep = Platform.pathSeparator;
    final logs = Directory('$dir${sep}logs');
    logs.createSync(recursive: true);
    final file = File('${logs.path}${sep}crash.log');
    if (file.existsSync() && file.lengthSync() > 512 * 1024) {
      file.writeAsStringSync('', flush: true);
    }
    final now = DateTime.now().toIso8601String();
    file.writeAsStringSync(
      '[$now] $context\n$error\n${stack ?? ''}\n\n',
      mode: FileMode.append,
      flush: true,
    );
  } catch (_) {}
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  AppState? state;
  String? fatal;
  String? dataDir;
  FlutterError.onError = (details) {
    _appendCrashLog(dataDir, 'FlutterError', details.exception, details.stack);
    FlutterError.presentError(details);
  };
  ui.PlatformDispatcher.instance.onError = (error, stack) {
    _appendCrashLog(dataDir, 'PlatformDispatcher', error, stack);
    // 已记录日志，返回 true 表示错误已处理，避免根 isolate 因异步异常被平台终止。
    return true;
  };
  await runZonedGuarded(() async {
    try {
      await TelegramLinks.instance.init();
      final booted = await AppState.boot();
      state = booted;
      dataDir = booted.dataDir;
      final view = ui.PlatformDispatcher.instance.views.first;
      booted.core.log(
        'view physical=${view.physicalSize.width}x${view.physicalSize.height} dpr=${view.devicePixelRatio} logical=${view.physicalSize.width / view.devicePixelRatio}x${view.physicalSize.height / view.devicePixelRatio}',
      );
    } catch (e, st) {
      fatal = e.toString();
      _appendCrashLog(dataDir, 'boot', e, st);
    }
    runApp(TelegramApp(state: state, fatalError: fatal));
  }, (error, stack) {
    _appendCrashLog(dataDir, 'runZoned', error, stack);
  });
}

class TelegramApp extends StatefulWidget {
  const TelegramApp({super.key, this.state, this.fatalError});

  final AppState? state;
  final String? fatalError;

  @override
  State<TelegramApp> createState() => _TelegramAppState();
}

class _TelegramAppState extends State<TelegramApp> with WidgetsBindingObserver {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  Timer? _titleTimer;
  Color? _systemSeed;
  bool _accentLoading = false;
  bool _accentLoaded = false;
  bool _locked = false;
  int _lockTick = 0;
  DateTime? _backgroundAt;
  AppState? _observedState;

  void _ensureDynamicAccent(AppState state) {
    if (!state.dynamicColor || _accentLoaded || _accentLoading) return;
    _accentLoading = true;
    loadSystemAccentColor().then((color) {
      if (!mounted) return;
      setState(() {
        _systemSeed = color;
        _accentLoaded = true;
        _accentLoading = false;
      });
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = widget.state;
    if (state == null) return;
    _observedState = state;
    _lockTick = state.lockTick;
    _locked = state.appLockEnabled;
    state.addListener(_onAppStateChanged);
    // 只有 Windows runner 需要运行时改标题；Linux 的标题由 GTK runner 设置，Android 无窗口标题。
    if (!Platform.isWindows) return;
    var tries = 0;
    // Flutter Windows runner 创建窗口后，把窗口标题从 runner 默认值改成 Nagigram
    _titleTimer = Timer.periodic(const Duration(milliseconds: 150), (t) {
      tries++;
      if (state.core.setWindowTitle('Nagigram') || tries >= 30) {
        t.cancel();
      }
    });
  }

  void _onAppStateChanged() {
    final state = widget.state;
    if (state == null || !mounted) return;
    if (state.lockTick != _lockTick) {
      _lockTick = state.lockTick;
      if (state.appLockEnabled && !_locked) {
        setState(() => _locked = true);
      }
      return;
    }
    if (!state.appLockEnabled && _locked) {
      setState(() => _locked = false);
    } else if (state.appLockEnabled && !_locked && _backgroundAt != null) {
      // 设置页刚开启锁定码后从后台返回时也立即锁定一次。
      setState(() => _locked = true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    final state = widget.state;
    if (state == null || !state.appLockEnabled) return;
    if (lifecycle == AppLifecycleState.paused ||
        lifecycle == AppLifecycleState.hidden) {
      _backgroundAt ??= DateTime.now();
    } else if (lifecycle == AppLifecycleState.resumed) {
      final at = _backgroundAt;
      _backgroundAt = null;
      if (at == null) return;
      final timeout = state.appLockTimeoutSeconds;
      if (timeout <= 0 ||
          DateTime.now().difference(at).inSeconds >= timeout) {
        if (!_locked && mounted) {
          setState(() => _locked = true);
        }
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _observedState?.removeListener(_onAppStateChanged);
    _titleTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    if (state == null) {
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.error_outline_rounded,
                    size: 52,
                    color: Colors.redAccent,
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    '启动失败',
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 10),
                  SelectableText(
                    widget.fatalError ?? '未知错误',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 13),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    Platform.isWindows
                        ? '请确认 telegram_core.dll 位于程序目录。'
                        : '请确认 libtelegram_core.so 位于程序 lib 目录。',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: Colors.black54,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return AnimatedBuilder(
      animation: state,
      builder: (context, _) {
        final themeMode = switch (state.themeMode) {
          'light' => ThemeMode.light,
          'dark' => ThemeMode.dark,
          _ => ThemeMode.system,
        };
        final acc = state.account;
        HashtagSearchLauncher.navigatorKey = _navigatorKey;
        HashtagSearchLauncher.account = acc;
        _ensureDynamicAccent(state);
        final seed = resolveThemeSeed(
          dynamicColor: state.dynamicColor,
          systemAccent: _systemSeed,
        );
        final showLock =
            _locked && state.appLockEnabled && acc != null && acc.authState == 'ready';
        final Widget home = acc != null &&
                (acc.authState == 'starting' || acc.authState == 'wait_tdlib')
            ? const _StartupSplash()
            : (acc == null || acc.authState != 'ready')
            ? LoginPage(key: ValueKey('login-${state.activeKey}'), state: state)
            : showLock
            ? AppLockScreen(
                key: const ValueKey('app-lock'),
                state: state,
                onUnlocked: () {
                  if (mounted) setState(() => _locked = false);
                },
              )
            : HomePage(key: ValueKey('home-${state.activeKey}'), state: state);
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          navigatorKey: _navigatorKey,
          title: 'Nagigram',
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: buildAppTheme(Brightness.light, seedColor: seed),
          darkTheme: buildAppTheme(Brightness.dark, seedColor: seed),
          themeMode: themeMode,
          home: home,
        );
      },
    );
  }
}

/// 启动恢复会话时的过渡页：在原生核心确认授权状态前不显示登录页，避免已登录用户每次启动看到登录界面闪一下。
class _StartupSplash extends StatelessWidget {
  const _StartupSplash();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: Image.asset(
                'assets/app_icon.png',
                width: 72,
                height: 72,
                fit: BoxFit.contain,
              ),
            ),
            const SizedBox(height: 18),
            Text(
              'Nagigram',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: 18),
            SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                strokeWidth: 2.4,
                color: scheme.primary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
