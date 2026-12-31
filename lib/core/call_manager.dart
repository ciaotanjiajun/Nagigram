import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'call_models.dart';
import 'td_account.dart';

/// 一对一通话控制器：把 Rust 协议层、纯 Rust WebRTC 媒体引擎与界面状态串起来。
class CallManager extends ChangeNotifier {
  CallManager(this.account) {
    _callSub = account.callUpdates.listen(_onCallUpdate);
    _sigSub = account.callSignaling.listen(_onCallSignaling);
    _engineSub = account.callEngineEvents.listen(_onEngineEvent);
  }

  final TdAccount account;

  StreamSubscription<TgCall>? _callSub;
  StreamSubscription<TgCallSignaling>? _sigSub;
  StreamSubscription<TgCallEngineEvent>? _engineSub;

  TgCall? currentCall;
  bool outgoingExchangeStarted = false;
  bool connectedStarted = false;
  bool _engineConnectReady = false;
  bool connected = false;
  bool muted = false;
  final List<List<int>> _pendingIncomingSignaling = <List<int>>[];
  String? lastError;
  String status = '';

  /// 远端视频的最新一帧，供通话页直接绘制。
  ui.Image? videoImage;
  bool _videoFrameBusy = false;
  bool _disposed = false;

  bool get hasActiveCall => currentCall != null && !currentCall!.isEnded;
  bool get isIncomingRinging =>
      currentCall != null && currentCall!.isIncoming && currentCall!.state == 'requested';

  String get displayStatus {
    final call = currentCall;
    if (call == null) return '';
    if (lastError != null && lastError!.isNotEmpty) return lastError!;
    if (call.isEnded) return '通话已结束';
    switch (call.state) {
      case 'waiting':
        return '正在呼叫…';
      case 'requested':
        return '来电';
      case 'accepted':
        return call.outgoing ? '正在建立加密连接…' : '正在接听…';
      case 'active':
        return connected ? '已连接' : '正在连接媒体…';
      case 'discarded':
        return '通话已结束';
      default:
        return call.state;
    }
  }

  /// 接管一个已经在账号层存在的通话（例如点开全局来电横幅）。
  void adoptCall(TgCall call) {
    currentCall = call;
    notifyListeners();
  }

  Future<bool> ensureEngineReady() async {    final ok = await account.callEngineAvailable();
    if (!ok) {
      lastError = (account.lastError ?? '').isEmpty ? '当前平台暂不支持通话媒体引擎' : account.lastError;
      notifyListeners();
      return false;
    }
    return true;
  }

  Future<bool> _ensureCallPermissions({required bool video}) async {
    if (!Platform.isAndroid) return true;
    try {
      final ok = await const MethodChannel(
        'nagigram/platform',
      ).invokeMethod<bool>('ensureCallPermissions', {'video': video});
      if (ok == true) return true;
      lastError = video ? '需要麦克风与相机权限才能视频通话' : '需要麦克风权限才能通话';
    } on PlatformException catch (e) {
      lastError = (e.message ?? '').trim().isEmpty ? '申请通话权限失败' : e.message!.trim();
    } catch (_) {
      lastError = '申请通话权限失败';
    }
    notifyListeners();
    return false;
  }

  Future<TgCall?> startCall(int userId, {bool video = false}) async {
    if (hasActiveCall) {
      lastError = '当前已有通话进行中';
      notifyListeners();
      return null;
    }
    lastError = null;
    muted = false;
    if (!await ensureEngineReady()) return null;
    if (!await _ensureCallPermissions(video: video)) return null;
    final dh = await account.callEngineDhConfig();
    if (dh == null) {
      lastError = (account.lastError ?? '').isEmpty ? '获取通话密钥参数失败' : account.lastError;
      notifyListeners();
      return null;
    }
    final g = _asInt(dh['g']);
    final pHex = (dh['p_hex'] ?? '').toString();
    final randomHex = (dh['random_hex'] ?? '').toString();
    if (!await account.callEngineCreateCall(userId)) {
      lastError = (account.lastError ?? '').isEmpty ? '创建通话引擎失败' : account.lastError;
      notifyListeners();
      return null;
    }
    final gAHash = await account.callEngineInitExchange(
      userId,
      g: g,
      pHex: pHex,
      randomHex: randomHex,
    );
    if (gAHash == null) {
      await account.callEngineStop(userId);
      lastError = (account.lastError ?? '').isEmpty ? '生成通话公钥失败' : account.lastError;
      notifyListeners();
      return null;
    }
    final call = await account.startCall(userId, video: video, gAHashHex: gAHash);
    if (call == null) {
      await account.callEngineStop(userId);
      lastError = (account.lastError ?? '').isEmpty ? '发起通话失败' : account.lastError;
      notifyListeners();
      return null;
    }
    outgoingExchangeStarted = false;
    connectedStarted = false;
    _engineConnectReady = false;
    _pendingIncomingSignaling.clear();
    connected = false;
    currentCall = call;
    status = displayStatus;
    notifyListeners();
    return call;
  }

  Future<TgCall?> acceptCall([TgCall? call]) async {
    final target = call ?? currentCall;
    if (target == null || !target.isIncoming) return null;
    lastError = null;
    muted = false;
    outgoingExchangeStarted = false;
    connectedStarted = false;
    _engineConnectReady = false;
    _pendingIncomingSignaling.clear();
    if (!await ensureEngineReady()) return null;
    if (!await _ensureCallPermissions(video: target.video)) return null;
    final dh = await account.callEngineDhConfig();
    if (dh == null) {
      lastError = (account.lastError ?? '').isEmpty ? '获取通话密钥参数失败' : account.lastError;
      notifyListeners();
      return null;
    }
    if (!await account.callEngineCreateCall(target.userId)) {
      lastError = (account.lastError ?? '').isEmpty ? '创建通话引擎失败' : account.lastError;
      notifyListeners();
      return null;
    }
    final gB = await account.callEngineInitExchange(
      target.userId,
      g: _asInt(dh['g']),
      pHex: (dh['p_hex'] ?? '').toString(),
      randomHex: (dh['random_hex'] ?? '').toString(),
      gAHashHex: target.gAHashHex,
    );
    if (gB == null) {
      await account.callEngineStop(target.userId);
      lastError = (account.lastError ?? '').isEmpty ? '生成接听公钥失败' : account.lastError;
      notifyListeners();
      return null;
    }
    final accepted = await account.acceptCall(target.id, gBHex: gB);
    if (accepted == null) {
      await account.callEngineStop(target.userId);
      lastError = (account.lastError ?? '').isEmpty ? '接听通话失败' : account.lastError;
      notifyListeners();
      return null;
    }
    currentCall = accepted;
    status = displayStatus;
    if (accepted.isActive && !connectedStarted) {
      unawaited(_exchangeAsCalleeAndConnect(accepted));
    }
    notifyListeners();
    return accepted;
  }

  Future<void> rejectCall([TgCall? call]) async {
    final target = call ?? currentCall;
    if (target == null) return;
    await account.discardCall(target.id, reason: 'hangup', video: target.video);
    await account.callEngineStop(target.userId);
    _resetCall();
    notifyListeners();
  }

  Future<void> hangup() async {
    final call = currentCall;
    if (call == null) return;
    final duration = call.started > 0
        ? DateTime.now().millisecondsSinceEpoch ~/ 1000 - call.started
        : 0;
    await account.discardCall(
      call.id,
      reason: connected ? 'hangup' : 'hangup',
      duration: duration > 0 ? duration : 0,
      video: call.video,
    );
    await account.callEngineStop(call.userId);
    _resetCall();
    notifyListeners();
  }

  Future<bool> toggleMute() async {
    final call = currentCall;
    if (call == null || !call.isActive) return false;
    final next = !muted;
    if (await account.callEngineMute(call.userId, next)) {
      muted = next;
      notifyListeners();
      return true;
    }
    lastError = (account.lastError ?? '').isEmpty ? '切换静音失败' : account.lastError;
    notifyListeners();
    return false;
  }

  void _resetCall() {
    currentCall = null;
    outgoingExchangeStarted = false;
    connectedStarted = false;
    _engineConnectReady = false;
    _pendingIncomingSignaling.clear();
    connected = false;
    muted = false;
    status = '';
    videoImage?.dispose();
    videoImage = null;
  }

  void _onCallUpdate(TgCall call) {
    final cur = currentCall;
    if (cur != null && cur.id != call.id) {
      // 已有通话时，新来电直接回绝，避免两个通话同时占用媒体引擎。
      if (call.isIncoming) {
        unawaited(account.discardCall(call.id, reason: 'busy', video: call.video));
      }
      return;
    }
    if (cur == null && !call.isIncoming && !call.outgoing) return;
    currentCall = call;
    if (call.isEnded) {
      connected = false;
    }
    status = displayStatus;
    notifyListeners();
    if (call.isEnded) {
      unawaited(account.callEngineStop(call.userId));
      return;
    }
    if (call.outgoing && call.state == 'accepted' && !outgoingExchangeStarted) {
      unawaited(_confirmAsCaller(call));
    } else if (call.outgoing && call.state == 'active' && !connectedStarted) {
      unawaited(_connect(call));
    } else if (!call.outgoing && call.state == 'active' && !connectedStarted) {
      unawaited(_exchangeAsCalleeAndConnect(call));
    }
  }

  Future<void> _confirmAsCaller(TgCall call) async {
    outgoingExchangeStarted = true;
    if (call.gBHex.isEmpty) {
      lastError = '对方通话公钥尚未到达';
      notifyListeners();
      return;
    }
    final auth = await account.callEngineExchangeKeys(call.userId, call.gBHex);
    if (auth == null) {
      lastError = (account.lastError ?? '').isEmpty ? '计算通话密钥失败' : account.lastError;
      notifyListeners();
      return;
    }
    final gA = (auth['g_a_or_b_hex'] ?? '').toString();
    final fp = _asInt(auth['key_fingerprint']);
    final confirmed = await account.confirmCall(
      call.id,
      gA,
      keyFingerprint: fp,
    );
    if (confirmed == null) {
      lastError = (account.lastError ?? '').isEmpty ? '确认通话失败' : account.lastError;
      notifyListeners();
    }
  }

  Future<void> _exchangeAsCalleeAndConnect(TgCall call) async {
    connectedStarted = true;
    if (call.gAOrBHex.isEmpty) {
      lastError = '主叫通话公钥缺失';
      notifyListeners();
      return;
    }
    final auth = await account.callEngineExchangeKeys(
      call.userId,
      call.gAOrBHex,
      keyFingerprint: call.keyFingerprint,
    );
    if (auth == null) {
      lastError = (account.lastError ?? '').isEmpty ? '核对通话密钥失败' : account.lastError;
      notifyListeners();
      return;
    }
    await _connect(call);
  }

  Future<void> _connect(TgCall call) async {
    connectedStarted = true;
    if (!await account.callEngineSetAudio(call.userId, video: call.video)) {
      lastError = (account.lastError ?? '').isEmpty ? '打开麦克风或扬声器失败' : account.lastError;
      notifyListeners();
      return;
    }
    if (!await account.callEngineConnect(
      call.userId,
      call.connections,
      p2pAllowed: true,
    )) {
      lastError = (account.lastError ?? '').isEmpty ? '连接通话媒体服务器失败' : account.lastError;
      notifyListeners();
      return;
    }
    _engineConnectReady = true;
    unawaited(_flushPendingSignaling(call.userId));
    status = displayStatus;
    notifyListeners();
  }

  Future<void> _flushPendingSignaling(int userId) async {
    if (_pendingIncomingSignaling.isEmpty) return;
    final queued = List<List<int>>.from(_pendingIncomingSignaling);
    _pendingIncomingSignaling.clear();
    for (final data in queued) {
      if (!_engineConnectReady) return;
      await account.callEngineSendSignaling(userId, data);
    }
  }

  void _onCallSignaling(TgCallSignaling sig) {
    final call = currentCall;
    if (call == null || call.id != sig.callId || sig.data.isEmpty) return;
    if (!outgoingExchangeStarted && !connectedStarted) return;
    if (!_engineConnectReady) {
      _pendingIncomingSignaling.add(List<int>.from(sig.data));
      if (_pendingIncomingSignaling.length > 80) {
        _pendingIncomingSignaling.removeAt(0);
      }
      return;
    }
    unawaited(account.callEngineSendSignaling(call.userId, sig.data));
  }

  void _onEngineEvent(TgCallEngineEvent event) {
    final call = currentCall;
    if (call == null || call.userId != event.userId) return;
    if (event.event == 'signaling') {
      if (event.data.isNotEmpty) {
        unawaited(account.sendCallRawSignaling(call.id, event.data));
      }
      return;
    }
    if (event.event == 'frame') {
      if (call.video) _handleVideoFrame(event);
      return;
    }
    if (event.event == 'connection') {
      if (event.state == 1) {
        connected = true;
        lastError = null;
      } else if (event.state == 2 || event.state == 3) {
        connected = false;
        lastError = event.state == 2 ? '通话连接失败' : '通话连接超时';
      } else if (event.state == 4) {
        connected = false;
      }
      status = displayStatus;
      notifyListeners();
    }
  }

  void _handleVideoFrame(TgCallEngineEvent event) {
    final pixels = event.pixels;
    if (pixels == null || event.width <= 0 || event.height <= 0) return;
    if (event.width * event.height * 4 > pixels.length) return;
    if (_videoFrameBusy || _disposed) return;
    _videoFrameBusy = true;
    ui.decodeImageFromPixels(
      pixels,
      event.width,
      event.height,
      ui.PixelFormat.rgba8888,
      (image) {
        _videoFrameBusy = false;
        if (_disposed) {
          image.dispose();
          return;
        }
        final old = videoImage;
        videoImage = image;
        old?.dispose();
        notifyListeners();
      },
    );
  }

  @override
  void dispose() {
    _disposed = true;
    videoImage?.dispose();
    videoImage = null;
    _callSub?.cancel();
    _sigSub?.cancel();
    _engineSub?.cancel();
    super.dispose();
  }
}

int _asInt(Object? v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v) ?? 0;
  return 0;
}
