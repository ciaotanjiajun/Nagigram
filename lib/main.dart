import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'core/app_state.dart';
import 'core/system_accent.dart';
import 'core/telegram_link_service.dart';
import 'ui/app_lock_page.dart';
import 'ui/hashtag_search_page.dart';
import 'ui/home_page.dart';
import 'ui/login_page.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  AppState? state;
  String? fatal;
  try {
    await TelegramLinks.instance.init();
    state = await AppState.boot();
    final view = ui.PlatformDispatcher.instance.views.first;
    state.core.log(
      'view physical=${view.physicalSize.width}x${view.physicalSize.height} dpr=${view.devicePixelRatio} logical=${view.physicalSize.width / view.devicePixelRatio}x${view.physicalSize.height / view.devicePixelRatio}',
    );
  } catch (e) {
    fatal = e.toString();
  }
  runApp(TelegramApp(state: state, fatalError: fatal));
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
    _locked = state?.appLockEnabled ?? false;
    if (state == null) return;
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

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _titleTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    // 只在真正进入后台或最小化时上锁；失去焦点等短暂状态不触发，避免桌面端点一下别处就锁屏。
    if (lifecycle != AppLifecycleState.paused &&
        lifecycle != AppLifecycleState.hidden) {
      return;
    }
    final state = widget.state;
    if (state == null || !state.appLockEnabled || _locked) return;
    setState(() => _locked = true);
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
        final Widget home = acc != null &&
                (acc.authState == 'starting' || acc.authState == 'wait_tdlib')
            ? const _StartupSplash()
            : (acc == null || acc.authState != 'ready')
            ? LoginPage(key: ValueKey('login-${state.activeKey}'), state: state)
            : HomePage(key: ValueKey('home-${state.activeKey}'), state: state);
        final lockActive = state.appLockEnabled && _locked;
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
          builder: (context, child) {
            final content = child ?? const SizedBox.shrink();
            if (!lockActive) return content;
            return Stack(
              children: [
                content,
                Positioned.fill(
                  child: AppLockScreen(
                    state: state,
                    onUnlocked: () {
                      if (mounted) setState(() => _locked = false);
                    },
                  ),
                ),
              ],
            );
          },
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
