import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel, rootBundle;

import 'builtin_api.dart';
import 'app_version.dart';
import 'desktop_host.dart';
import 'digest.dart';
import 'device_identity.dart';
import 'link_text.dart';
import 'link_translation.dart';
import 'language_detect.dart';
import 'models.dart';
import 'rust_core.dart';
import 'td_account.dart';
import 'translation_providers.dart';
import 'translator.dart';
import 'update_checker.dart';

/// 应用级状态：Rust 核心 + 配置 + 多账号（每个账号一个 TdAccount / TDLib client）。
class AppState extends ChangeNotifier {
  AppState._(this.core, this.dataDir, this.config);

  final RustCore core;
  final String dataDir;
  final Map<String, String> config;

  /// 已添加的账号（顺序即切换列表顺序），持久化在 config 的 account_keys。
  final List<TdAccount> accounts = [];

  /// 应用内检查更新控制器。
  late final UpdateChecker updates;

  /// 当前激活账号的 key，持久化在 config 的 active_account。
  String activeKey = 'main';

  bool booting = true;
  bool demo = false;

  /// 当前账号（activeKey 对应的 TdAccount）。
  TdAccount? get account {
    if (accounts.isEmpty) return null;
    for (final a in accounts) {
      if (a.key == activeKey) return a;
    }
    return accounts.first;
  }

  // ─────────────── boot ───────────────

  static const MethodChannel _platformChannel = MethodChannel(
    'nagigram/platform',
  );

  /// 各平台默认数据目录：
  /// Windows %LOCALAPPDATA%、Linux XDG_DATA_HOME（默认 ~/.local/share）、Android 应用 files 目录。
  static String defaultDataDir(String name, {String? androidFilesDir}) {
    final sep = Platform.pathSeparator;
    if (Platform.isWindows) {
      final base =
          Platform.environment['LOCALAPPDATA'] ?? Directory.current.path;
      return '$base$sep$name';
    }
    if (Platform.isAndroid) {
      final base = (androidFilesDir != null && androidFilesDir.isNotEmpty)
          ? androidFilesDir
          : '${Directory.systemTemp.parent.path}${sep}files';
      return '$base$sep$name';
    }
    final xdg = Platform.environment['XDG_DATA_HOME'];
    final home = Platform.environment['HOME'] ?? Directory.current.path;
    final share = 'share';
    final base = (xdg != null && xdg.trim().isNotEmpty)
        ? xdg.trim()
        : '$home$sep.local$sep$share';
    return '$base$sep$name';
  }

  static Future<AppState> boot() async {
    final env = Platform.environment;
    // NAGIGRAM_DEMO=1 演示主界面；NAGIGRAM_DEMO=qr 停在登录页用于预览扫码登录；旧变量 TELEGRAM_DEMO 兼容
    final demoEnv =
        (env['NAGIGRAM_DEMO'] ??
                env['RINAGIGRAM_DEMO'] ??
                env['TELEGRAM_DEMO'] ??
                '')
            .trim();
    final isDemo = demoEnv == '1' || demoEnv == 'qr';
    final demoQrPreview = demoEnv == 'qr';
    final envDir = env['TG_DATA_DIR'];
    final defaultName = isDemo ? 'NagigramDemo' : 'Nagigram';
    String? androidFilesDir;
    String? androidLibDir;
    if (Platform.isAndroid) {
      try {
        androidFilesDir = await _platformChannel.invokeMethod<String>(
          'filesDir',
        );
        androidLibDir = await _platformChannel.invokeMethod<String>(
          'nativeLibraryDir',
        );
      } catch (_) {}
    }
    final dataDir = (envDir != null && envDir.trim().isNotEmpty)
        ? envDir.trim()
        : defaultDataDir(defaultName, androidFilesDir: androidFilesDir);
    final core = RustCore.load();
    if (androidLibDir != null && androidLibDir.isNotEmpty) {
      core.setLibDir(androidLibDir);
    }
    final rc = core.init(dataDir);
    if (rc != 0) {
      throw StateError('telegram_core 初始化失败 · 错误码 $rc');
    }
    final identity = await DeviceIdentity.load();
    core.setClientIdentity(
      identity.deviceModel,
      identity.systemVersion,
      identity.applicationVersion,
    );
    final state = AppState._(core, dataDir, core.getConfig());
    state.demo = isDemo;
    // 更新渠道是用户偏好：首次启动按当前构建渠道落盘一次，之后升级到正式版
    // 也继续沿用它，不再随安装包的构建渠道改变。
    final storedUpdateChannel = state.config['update_channel'];
    final initialUpdateChannel = resolveInitialUpdateChannel(
      stored: storedUpdateChannel,
      isDebugBuild: AppVersion.isDebug,
      lastSeenUpdateVersion: state.config['app_update_seen'],
    );
    if (storedUpdateChannel != initialUpdateChannel) {
      state.setSetting('update_channel', initialUpdateChannel);
    }
    state.updates = UpdateChecker(
      updateDir: dataDir,
      channel: initialUpdateChannel,
    );
    state.updates.parallelDownload =
        state.config['download_acceleration'] == 'true';
    state.updates.addListener(state._onUpdateChanged);
    core.startPolling(state._onCoreEvent);
    if (state.demo) {
      if (state.config['adblock_rules'] == null) {
        state.setSetting('adblock_rules', '代开发票\n加微信');
        state.setSetting('adblock_enabled', 'true');
      }
      if (state.config['target_lang'] == null) {
        state.setSetting('target_lang', 'zh-CN');
      }
      final keys = state._savedKeys();
      for (final k in keys) {
        final acc = TdAccount(core)..key = k;
        acc.demoDataDir = dataDir;
        acc.initDemo(
          variant: k == 'main' ? 0 : 1,
          loginPreview: demoQrPreview && k == 'main',
        );
        if (k == 'main') {
          await _prepareDemoAssets(acc, dataDir);
        }
        state._attachAccount(acc);
      }
      state._restoreActiveKey(keys);
      state._persistAccounts();
    } else if (state.hasApi) {
      final keys = state._savedKeys();
      for (final k in keys) {
        state.activeKey = k;
        state._startAccount(k);
      }
      state._restoreActiveKey(keys);
      state._persistAccounts();
    }
    state.booting = false;
    unawaited(DesktopHost.instance.setCloseToTray(state.desktopCloseToTray));
    core.log(
      'boot done demo=${state.demo} hasApi=${state.hasApi} tdlib=${core.tdlibAvailable} accounts=${state.accounts.length} active=${state.activeKey}',
    );
    return state;
  }

  void _onUpdateChanged() => notifyListeners();

  List<String> _savedKeys() {
    final raw = config['account_keys'] ?? '';
    final keys = raw
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (keys.isEmpty) return ['main'];
    return keys;
  }

  void _restoreActiveKey(List<String> keys) {
    final saved = config['active_account'];
    activeKey = (saved != null && keys.contains(saved)) ? saved : keys.first;
  }

  void _persistAccounts() {
    setSetting('account_keys', accounts.map((a) => a.key).join(','));
    setSetting('active_account', activeKey);
  }

  void _onCoreEvent(int handle, Map<String, dynamic> data) {
    for (final acc in accounts) {
      if (acc.handle == handle) {
        acc.handleEvent(data);
        return;
      }
    }
  }

  /// 演示模式：把打包进 assets 的示例素材（图片 / 贴纸 / 语音）写到数据目录，
  /// 让图片、贴纸、语音消息都走真实的本地文件渲染 / 播放路径。
  static Future<void> _prepareDemoAssets(TdAccount acc, String dataDir) async {
    final outDir = Directory('$dataDir${Platform.pathSeparator}demo');
    try {
      outDir.createSync(recursive: true);
    } catch (_) {}
    Future<String> copyAsset(String asset, String name) async {
      try {
        final data = await rootBundle.load(asset);
        final file = File('${outDir.path}${Platform.pathSeparator}$name');
        file.writeAsBytesSync(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          flush: true,
        );
        return file.path;
      } catch (_) {
        return '';
      }
    }

    final photo = await copyAsset('assets/demo_photo.jpg', 'demo_photo.jpg');
    if (photo.isNotEmpty) {
      acc.demoPhotoPath = photo;
      for (final m in acc.messagesOf(3)) {
        if (m.isPhoto) {
          m.photoPath = photo;
          break;
        }
      }
    }
    final sticker = await copyAsset(
      'assets/demo_sticker.png',
      'demo_sticker.png',
    );
    if (sticker.isNotEmpty) {
      acc.demoStickerPath = sticker;
      for (final list in acc.messages.values) {
        for (final m in list) {
          if (m.isSticker && m.stickerPath.isEmpty) m.stickerPath = sticker;
        }
      }
    }
    final voice = await copyAsset('assets/demo_voice.wav', 'demo_voice.wav');
    if (voice.isNotEmpty) acc.demoVoicePath = voice;
  }

  void _attachAccount(TdAccount acc) {
    acc.accelerateDownloads = downloadAcceleration;
    if (!demo) {
      acc.onDesktopMessage = (m, chat) => _notifyDesktopMessage(m, chat, acc);
    }
    accounts.add(acc);
    acc.addListener(_onAccountChanged);
  }

  /// Windows / Linux 桌面宿主收到新消息时显示系统通知，按通知管理页偏好过滤。
  void _notifyDesktopMessage(TgMessage m, TgChat? chat, TdAccount account) {
    if (demo || !DesktopHost.isDesktop || !notificationsEnabled) return;
    if (chat != null) {
      if (chat.isMuted) return;
      if (chat.isPrivate && !notifyPrivate) return;
      if (chat.isGroup && !notifyGroups) return;
      if (chat.isChannel && !notifyChannels) return;
    }
    final name = chat?.title.trim() ?? '';
    final title = name.isNotEmpty ? name : 'Nagigram';
    var body = '收到一条新消息';
    if (notifyPreview && (chat?.showsNotificationPreview ?? true)) {
      final text = m.text.trim();
      if (text.isNotEmpty) {
        body = text;
      } else if (m.isPhoto) {
        body = '[图片]';
      } else if (m.isVideo) {
        body = '[视频]';
      } else if (m.isVoice) {
        body = '[语音]';
      } else if (m.isSticker) {
        body = '[贴纸]';
      } else if (m.isDocument && m.docName.isNotEmpty) {
        body = '[文件] ${m.docName}';
      }
      if (body.length > 180) {
        body = '${body.substring(0, 177)}…';
      }
    }
    final avatarPath = _existingAvatarPath(chat);
    if (avatarPath.isNotEmpty) {
      unawaited(
        DesktopHost.instance.showNotification(
          chatId: m.chatId,
          title: title,
          body: body,
          avatarPath: avatarPath,
        ),
      );
      return;
    }
    if (chat != null && chat.photoFileId > 0) {
      unawaited(
        _notifyDesktopWhenAvatarReady(account, chat, m.chatId, title, body),
      );
      return;
    }
    unawaited(
      DesktopHost.instance.showNotification(
        chatId: m.chatId,
        title: title,
        body: body,
      ),
    );
  }

  String _existingAvatarPath(TgChat? chat) {
    final path = chat?.photoPath ?? '';
    if (path.isEmpty) return '';
    try {
      return File(path).existsSync() ? path : '';
    } catch (_) {
      return '';
    }
  }

  Future<void> _notifyDesktopWhenAvatarReady(
    TdAccount account,
    TgChat chat,
    int chatId,
    String title,
    String body,
  ) async {
    unawaited(account.downloadAvatar(chat));
    var avatarPath = '';
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 150));
      avatarPath = _existingAvatarPath(chat);
      if (avatarPath.isNotEmpty) break;
    }
    await DesktopHost.instance.showNotification(
      chatId: chatId,
      title: title,
      body: body,
      avatarPath: avatarPath,
    );
  }

  void _onAccountChanged() {
    notifyListeners();
  }

  /// 把账号从内存里摘掉并销毁底层 TDLib client（不删除本地数据）。
  Future<void> _disposeAccount(TdAccount acc) async {
    acc.removeListener(_onAccountChanged);
    accounts.remove(acc);
    acc.disposeAccount();
    notifyListeners();
  }

  /// 用配置里的 api 凭据启动一个账号（真实模式）。
  TdAccount _startAccount(String key) {
    final acc = TdAccount(
      core,
      cacheDir:
          '$dataDir${Platform.pathSeparator}accounts${Platform.pathSeparator}$key',
    )..key = key;
    _attachAccount(acc);
    acc.start(apiId, apiHash, key);
    if (acc.handle <= 0) {
      acc.setInitError(core.lastError());
    }
    notifyListeners();
    return acc;
  }

  Future<void> _createAccount([String? key]) async {
    if (!hasApi) return;
    final k = key ?? activeKey;
    activeKey = k;
    _startAccount(k);
    if (!_savedKeys().contains(k)) {
      _persistAccounts();
    } else {
      setSetting('active_account', activeKey);
    }
    notifyListeners();
  }

  String _nextKey() {
    var n = 2;
    while (true) {
      final k = 'acc$n';
      if (!accounts.any((a) => a.key == k)) return k;
      n++;
    }
  }

  // ─────────────── 多账号 ───────────────

  /// 切换当前账号（界面按 activeKey 重建当前账号的数据页）。
  void switchAccount(String key) {
    if (key == activeKey) return;
    var found = false;
    for (final a in accounts) {
      if (a.key == key) found = true;
    }
    if (!found) return;
    activeKey = key;
    setSetting('active_account', key);
    core.log('switch account $key');
    notifyListeners();
  }

  /// 添加账号：演示模式直接以「工作号」示例数据登录；真实模式新建一个 TDLib client 并切到登录页。
  Future<void> addAccount() async {
    final key = _nextKey();
    if (demo) {
      final acc = TdAccount(core)..key = key;
      acc.demoDataDir = dataDir;
      acc.initDemo(variant: 1);
      _attachAccount(acc);
      activeKey = key;
      _persistAccounts();
      core.log('add demo account $key');
      notifyListeners();
      return;
    }
    if (!hasApi) return;
    activeKey = key;
    _startAccount(key);
    _persistAccounts();
    core.log('add account $key');
    notifyListeners();
  }

  /// 添加账号进行到一半时放弃：仅在当前账号未登录且存在其它已登录账号时可用。
  bool get canCancelAdd {
    final acc = account;
    if (acc == null || acc.isReady || accounts.length <= 1) return false;
    return accounts.any((a) => a.key != acc.key && a.isReady);
  }

  Future<void> cancelAddAccount() async {
    final acc = account;
    if (acc == null || acc.isReady || accounts.length <= 1) return;
    TdAccount? fallback;
    for (final a in accounts) {
      if (a.key != acc.key && a.isReady) {
        fallback = a;
        break;
      }
    }
    fallback ??= accounts.firstWhere((a) => a.key != acc.key);
    await _disposeAccount(acc);
    activeKey = fallback.key;
    _persistAccounts();
    core.log('cancel add account ${acc.key}');
    notifyListeners();
  }

  /// 从本机移除账号（不注销服务器会话、不删本地缓存）；至少保留一个账号。
  Future<void> removeAccount(String key) async {
    if (accounts.length <= 1) return;
    TdAccount? target;
    for (final a in accounts) {
      if (a.key == key) target = a;
    }
    if (target == null) return;
    final wasActive = target.key == activeKey;
    await _disposeAccount(target);
    if (wasActive || account == null) {
      activeKey = accounts.first.key;
    }
    _persistAccounts();
    core.log('remove account $key');
    notifyListeners();
  }

  // ─────────────── 登录 / 登出 ───────────────

  /// 退出登录：logOut → 销毁旧 client → 新建 client（同目录数据库已登出，会回到手机号登录）。
  Future<void> logout() async {
    final acc = account;
    if (acc == null || demo) return;
    final key = acc.key;
    await acc.logout();
    await _disposeAccount(acc);
    await _createAccount(key);
  }

  /// 登录页「重新开始」/ closed 状态时重建当前账号的 client。
  Future<void> restartAccount() async {
    final acc = account;
    if (acc == null) {
      await _createAccount(activeKey);
      return;
    }
    final key = acc.key;
    await _disposeAccount(acc);
    await _createAccount(key);
  }

  /// 登录页：改用扫码登录（TDLib requestQrCodeAuthentication）。
  Future<void> startQrLogin() async {
    var acc = account;
    if (acc == null) return;
    core.log('start qr login key=${acc.key} state=${acc.authState}');
    if (!demo && acc.authState != 'wait_phone') {
      // 无论当前停在 closed、error 还是其它中间态，先回到待输入手机号状态再请求扫码
      core.log('start qr login: reset from ${acc.authState}');
      await restartAccount();
      for (var i = 0; i < 120; i++) {
        acc = account;
        if (acc != null && acc.authState == 'wait_phone') break;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      acc = account;
      if (acc == null) return;
    }
    await acc.requestQrLogin();
  }

  /// 登录页：从扫码登录回到手机号登录。
  /// 真实模式下 TDLib 进入 wait_other 后必须 logOut 清掉待确认的扫码状态，
  /// 再重建 client 才会回到 wait_phone。
  Future<void> leaveQrLogin() async {
    final acc = account;
    if (acc == null) return;
    core.log('leave qr login key=${acc.key} demo=$demo');
    if (demo) {
      acc.cancelDemoQrLogin();
      return;
    }
    await logout();
  }

  /// 演示模式：模拟手机端扫码并确认，直接进入已登录状态。
  void confirmDemoQrLogin() {
    final acc = account;
    if (acc == null || !demo) return;
    acc.confirmDemoQrLogin();
    core.log('demo qr login confirmed');
  }

  @override
  void dispose() {
    core.stopPolling();
    updates.removeListener(_onUpdateChanged);
    updates.dispose();
    for (final acc in accounts) {
      acc.removeListener(_onAccountChanged);
      acc.disposeAccount();
    }
    accounts.clear();
    super.dispose();
  }

  // ─────────────── config getters ───────────────

  /// Telegram 应用级身份使用内置凭据；旧版本 config.kv 里的 api_id / api_hash 不再参与启动，
  /// 避免升级后仍被旧的无效凭据拦住。
  int get apiId => BuiltinApi.id;
  String get apiHash => BuiltinApi.hash;
  bool get hasApi => apiId > 0 && apiHash.isNotEmpty;

  /// 某个账号上次登录用的手机号（main 兼容旧键 phone）。
  String phoneFor(String key) =>
      config['phone_$key'] ?? (key == 'main' ? (config['phone'] ?? '') : '');

  /// system / light / dark
  String get themeMode => config['theme_mode'] ?? 'system';
  bool get dynamicColor => config['dynamic_color'] == 'true';
  String get targetLang => config['target_lang'] ?? 'zh-CN';
  bool get autoTranslate => config['auto_translate'] == 'true';

  /// 自动翻译只处理纯非目标语言文本；目标语言及夹杂目标语言的文本跳过。
  bool shouldAutoTranslateText(String text) {
    return AutoTranslateLanguage.shouldAutoTranslate(
      text: text,
      targetLang: targetLang,
    );
  }

  /// 翻译展示样式：both = 显示原文和翻译；translation = 只显示译文。
  /// 旧版本没有该键时保持原来的「原文 + 译文」展示。
  String get translationDisplay =>
      config['translation_display'] == 'translation' ? 'translation' : 'both';
  bool get adblockEnabled => config['adblock_enabled'] == 'true';
  List<String> get adblockRules => (config['adblock_rules'] ?? '')
      .split('\n')
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();
  String get translateEndpoint => config['translate_endpoint'] ?? '';

  /// 翻译服务商：google / deepl / microsoft / yandex / lingocloud / youdao / sogou / baidu。
  String get translateProvider =>
      config['translate_provider'] ?? Translator.google;

  /// 需要密钥的服务商凭据（配置键为 translate_<field.key>）。
  Map<String, String> get translateCredentials {
    final out = <String, String>{};
    for (final p in translationProviders) {
      for (final f in p.fields) {
        out[f.key] = config['translate_${f.key}'] ?? '';
      }
    }
    return out;
  }

  /// 发消息前自动翻译：译文目标语言（默认英语）。
  bool get translateBeforeSend => config['translate_before_send'] == 'true';
  String get outgoingLang => config['outgoing_lang'] ?? 'en';

  /// 更新渠道：正式版只接收正式 Release，测试版接收 Pre-release。
  String get updateChannel => updates.channel;
  bool get updateNotifications => config['update_notifications'] != 'false';

  Future<void> setUpdateChannel(String value) async {
    final next = value == updateChannelBeta
        ? updateChannelBeta
        : updateChannelStable;
    if (next == updates.channel) return;
    setSetting('update_channel', next);
    await updates.setChannel(next);
  }

  /// 安装更新前把当前渠道写入配置：即使此前用的是首次启动默认值，
  /// 新版本启动后也会继续沿用用户当时所在的渠道。
  void persistUpdateChannel() {
    final current = updates.channel == updateChannelBeta
        ? updateChannelBeta
        : updateChannelStable;
    if (config['update_channel'] != current) {
      setSetting('update_channel', current);
    }
  }

  Future<String?> startUpdate() {
    persistUpdateChannel();
    return updates.startUpdate();
  }

  void setUpdateNotifications(bool value) =>
      setBoolSetting('update_notifications', value);

  /// 上次启动弹窗提示过的版本，同一版本只提示一次。
  String get updateSeenVersion => config['app_update_seen'] ?? '';

  void markUpdateSeen(String version) => setSetting('app_update_seen', version);

  /// 消息通知总开关与分类开关。目前用于保存偏好并为 Android 本地通知/FCM 预留统一配置。
  bool get notificationsEnabled => config['notifications_enabled'] != 'false';
  bool get notifyPrivate => config['notify_private'] != 'false';
  bool get notifyGroups => config['notify_groups'] != 'false';
  bool get notifyChannels => config['notify_channels'] != 'false';
  bool get notifyPreview => config['notify_preview'] != 'false';
  bool get notifySound => config['notify_sound'] != 'false';
  bool get notifyVibrate => config['notify_vibrate'] != 'false';

  /// 桌面端关闭主窗口后是否隐藏到托盘继续运行。
  bool get desktopCloseToTray => config['desktop_close_to_tray'] != 'false';
  void setDesktopCloseToTray(bool value) {
    setBoolSetting('desktop_close_to_tray', value);
    unawaited(DesktopHost.instance.setCloseToTray(value));
  }

  bool get downloadAcceleration => config['download_acceleration'] == 'true';

  void setDownloadAcceleration(bool value) {
    setBoolSetting('download_acceleration', value);
    updates.parallelDownload = value;
    for (final acc in accounts) {
      acc.accelerateDownloads = value;
    }
    notifyListeners();
  }

  void setSetting(String key, String value) {
    final rc = core.configSet(key, value);
    if (rc == 0) {
      config[key] = value;
      notifyListeners();
    } else {
      core.log('config_set $key failed rc=$rc');
    }
  }

  void setBoolSetting(String key, bool value) =>
      setSetting(key, value ? 'true' : 'false');

  // ─────────────── 应用锁 ───────────────

  int _lockTick = 0;
  int get lockTick => _lockTick;

  bool get appLockEnabled => (config['app_lock_hash'] ?? '').isNotEmpty;
  bool get appLockBiometric => config['app_lock_biometric'] == 'true';
  int get appLockPinLength {
    final v = int.tryParse(config['app_lock_length'] ?? '');
    return (v != null && v >= 4 && v <= 8) ? v : 4;
  }

  /// 0 表示切换到后台后立即锁定；其他数值为分钟后锁定。
  int get appLockTimeoutSeconds {
    final v = int.tryParse(config['app_lock_timeout'] ?? '');
    return (v != null && v >= 0) ? v : 0;
  }

  String _lockHashOf(String pin) => sha256Hex('nagigram-lock:$pin');

  void setAppLockPin(String pin) {
    setSetting('app_lock_hash', _lockHashOf(pin));
    setSetting('app_lock_length', '${pin.length}');
  }

  bool verifyAppLockPin(String pin) =>
      appLockEnabled && _lockHashOf(pin) == (config['app_lock_hash'] ?? '');

  void clearAppLock() {
    setSetting('app_lock_hash', '');
    setSetting('app_lock_biometric', 'false');
  }

  void setAppLockBiometric(bool value) =>
      setBoolSetting('app_lock_biometric', value);

  void setAppLockTimeoutSeconds(int seconds) =>
      setSetting('app_lock_timeout', '${seconds < 0 ? 0 : seconds}');

  void requestLockNow() {
    _lockTick++;
    notifyListeners();
  }

  // ─────────────── features ───────────────

  bool isBlocked(String text) {
    if (!adblockEnabled || text.isEmpty) return false;
    return core.adblockCheck(text);
  }

  Future<String> translate(
    String text, {
    String? targetLang,
    String? provider,
  }) {
    return Translator.translate(
      text: text,
      targetLang: targetLang ?? this.targetLang,
      endpoint: translateEndpoint,
      provider: provider ?? translateProvider,
      credentials: translateCredentials,
    );
  }

  Future<LinkedTranslation> translateRich(
    String text, {
    List<TextLink> links = const [],
    String? targetLang,
    String? provider,
  }) {
    return Translator.translateRich(
      text: text,
      links: links,
      targetLang: targetLang ?? this.targetLang,
      endpoint: translateEndpoint,
      provider: provider ?? translateProvider,
      credentials: translateCredentials,
    );
  }
}
