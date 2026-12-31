import 'dart:async';

import 'package:flutter/material.dart';

import '../core/call_manager.dart';
import '../core/td_account.dart';
import 'touch_feedback.dart';

/// 一对一语音与视频通话页面。
class CallPage extends StatefulWidget {
  const CallPage({
    super.key,
    required this.account,
    this.userId,
    this.callId,
    this.video = false,
  });

  final TdAccount account;
  final int? userId;
  final int? callId;
  final bool video;

  @override
  State<CallPage> createState() => _CallPageState();
}

class _CallPageState extends State<CallPage> {
  late final CallManager _manager;
  Timer? _ticker;
  bool _started = false;
  bool _popScheduled = false;

  @override
  void initState() {
    super.initState();
    _manager = CallManager(widget.account)..addListener(_onChanged);
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _manager.connected) setState(() {});
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.callId != null) {
        final call = widget.account.calls[widget.callId!];
        if (call != null) _manager.adoptCall(call);
      } else if (widget.userId != null) {
        unawaited(_startOutgoing());
      }
    });
  }

  Future<void> _startOutgoing() async {
    if (_started) return;
    _started = true;
    await _manager.startCall(widget.userId!, video: widget.video);
    if (mounted) setState(() {});
  }

  void _onChanged() {
    if (!mounted) return;
    if (_manager.currentCall == null && _started && !_popScheduled) {
      _schedulePop();
    }
    if (_manager.currentCall?.isEnded == true && !_popScheduled) {
      _schedulePop();
    }
    setState(() {});
  }

  void _schedulePop() {
    _popScheduled = true;
    Future<void>.delayed(const Duration(milliseconds: 900), () {
      if (mounted && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _manager.removeListener(_onChanged);
    _manager.dispose();
    super.dispose();
  }

  String _displayName() {
    final call = _manager.currentCall;
    final userId = call?.userId ?? widget.userId;
    if (userId == null) return '通话';
    final user = widget.account.users[userId];
    final name = user?.name.trim() ?? '';
    return name.isNotEmpty ? name : '未知联系人';
  }

  String _initial(String name) {
    if (name.isEmpty) return '?';
    return String.fromCharCode(name.runes.first);
  }

  String _durationLabel() {
    final call = _manager.currentCall;
    if (call == null || !call.isActive) return '';
    final start = call.started > 0
        ? call.started
        : DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final elapsed = DateTime.now().millisecondsSinceEpoch ~/ 1000 - start;
    final sec = elapsed < 0 ? 0 : elapsed;
    final m = (sec ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    if (sec >= 3600) {
      final h = (sec ~/ 3600).toString().padLeft(2, '0');
      return '$h:$m:$s';
    }
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final call = _manager.currentCall;
    final name = _displayName();
    final incomingRinging = call?.isIncoming == true && call?.state == 'requested';
    final active = call?.isActive == true;
    final showAccept = incomingRinging;
    final status = _manager.displayStatus;
    final videoFrame = _manager.videoImage;
    final ring = incomingRinging && call != null && !call.video
        ? '语音来电'
        : incomingRinging && call != null && call.video
            ? '视频来电'
            : '${widget.video || call?.video == true ? "视频通话" : "语音通话"}';
    final timer = _durationLabel();

    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: scheme.surface,
        body: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                scheme.primaryContainer,
                scheme.surface,
                scheme.surface,
              ],
            ),
          ),
          child: SafeArea(
            child: Column(
              children: [
                const SizedBox(height: 28),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: '收起',
                        onPressed: call == null || call.isEnded
                            ? null
                            : () {},
                        icon: const Icon(Icons.keyboard_arrow_down_rounded),
                      ),
                      const Spacer(),
                      if (widget.video || call?.video == true)
                        Icon(
                          Icons.videocam_rounded,
                          color: scheme.onSurfaceVariant,
                        ),
                    ],
                  ),
                ),
                if (videoFrame != null) ...[
                  const SizedBox(height: 8),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(22),
                        child: ColoredBox(
                          color: Colors.black,
                          child: RawImage(
                            image: videoFrame,
                            fit: BoxFit.contain,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                ] else ...[
                  const Spacer(flex: 2),
                  Container(
                    width: 116,
                    height: 116,
                    decoration: BoxDecoration(
                      color: scheme.primary,
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      _initial(name),
                      style: TextStyle(
                        fontSize: 46,
                        fontWeight: FontWeight.w700,
                        color: scheme.onPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 22),
                ],
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 28),
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  ring,
                  style: TextStyle(
                    fontSize: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  status,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: _manager.lastError != null
                        ? scheme.error
                        : scheme.onSurface,
                  ),
                ),
                if (timer.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    timer,
                    style: TextStyle(
                      fontSize: 16,
                      fontFeatures: const [FontFeature.tabularFigures()],
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const Spacer(flex: 3),
                Padding(
                  padding: const EdgeInsets.fromLTRB(36, 0, 36, 48),
                  child: showAccept
                      ? Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            _roundButton(
                              icon: Icons.call_end_rounded,
                              label: '拒绝',
                              background: scheme.error,
                              foreground: scheme.onError,
                              onTap: () async {
                                await _manager.rejectCall();
                                if (mounted && Navigator.of(context).canPop()) {
                                  Navigator.of(context).pop();
                                }
                              },
                            ),
                            _roundButton(
                              icon: Icons.call_rounded,
                              label: '接听',
                              background: const Color(0xFF1FA855),
                              foreground: Colors.white,
                              onTap: () => _manager.acceptCall(),
                            ),
                          ],
                        )
                      : Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            _roundButton(
                              icon: _manager.muted
                                  ? Icons.mic_off_rounded
                                  : Icons.mic_rounded,
                              label: _manager.muted ? '已静音' : '静音',
                              background: _manager.muted
                                  ? scheme.primary
                                  : scheme.surfaceContainerHighest,
                              foreground: _manager.muted
                                  ? scheme.onPrimary
                                  : scheme.onSurface,
                              onTap: active ? _manager.toggleMute : null,
                            ),
                            _roundButton(
                              icon: Icons.call_end_rounded,
                              label: '挂断',
                              background: scheme.error,
                              foreground: scheme.onError,
                              onTap: () async {
                                await _manager.hangup();
                              },
                            ),
                          ],
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _roundButton({
    required IconData icon,
    required String label,
    required Color background,
    required Color foreground,
    VoidCallback? onTap,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: background,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: TouchFeedback.onTap(onTap),
            child: SizedBox(
              width: 68,
              height: 68,
              child: Icon(icon, size: 30, color: foreground),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Text(label, style: const TextStyle(fontSize: 13)),
      ],
    );
  }
}
