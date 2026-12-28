import 'dart:async';

import 'package:flutter/material.dart';

import '../core/local_file_picker.dart';
import '../core/voice_recorder.dart';

/// 录制语音的底部弹窗：授权后开始录音，计时并返回 M4A 文件。
Future<PickedLocalFile?> showVoiceRecordSheet(BuildContext context) {
  return showModalBottomSheet<PickedLocalFile?>(
    context: context,
    showDragHandle: false,
    enableDrag: false,
    isDismissible: false,
    builder: (_) => const _VoiceRecordSheet(),
  );
}

class _VoiceRecordSheet extends StatefulWidget {
  const _VoiceRecordSheet();

  @override
  State<_VoiceRecordSheet> createState() => _VoiceRecordSheetState();
}

class _VoiceRecordSheetState extends State<_VoiceRecordSheet> {
  static const int _maxSeconds = 60 * 60;

  Timer? _timer;
  DateTime? _startedAt;
  bool _recording = false;
  bool _stopping = false;
  bool _cancelled = false;
  bool _completed = false;
  String? _error;
  int _seconds = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_prepare());
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (_recording && !_stopping && !_completed) {
      unawaited(VoiceRecorder.cancel());
    }
    super.dispose();
  }

  Future<void> _prepare() async {
    if (_stopping || _completed) return;
    _timer?.cancel();
    setState(() {
      _error = null;
      _recording = false;
      _seconds = 0;
    });
    try {
      await VoiceRecorder.start();
      if (!mounted || _cancelled) {
        await VoiceRecorder.cancel();
        return;
      }
      _startedAt = DateTime.now();
      _recording = true;
      _timer = Timer.periodic(const Duration(milliseconds: 200), (_) {
        if (!mounted || _startedAt == null) return;
        final elapsed = DateTime.now().difference(_startedAt!).inMilliseconds;
        final seconds = elapsed ~/ 1000;
        if (seconds != _seconds) {
          setState(() => _seconds = seconds);
        }
        if (seconds >= _maxSeconds && !_stopping) {
          unawaited(_finish());
        }
      });
      setState(() {});
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _recording = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _finish() async {
    if (_stopping || !_recording) return;
    _timer?.cancel();
    setState(() => _stopping = true);
    try {
      final picked = await VoiceRecorder.stop();
      if (!mounted) return;
      _completed = true;
      Navigator.of(context).pop(picked);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _stopping = false;
        _recording = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _cancel() async {
    if (_stopping) return;
    _timer?.cancel();
    _cancelled = true;
    _completed = true;
    if (_recording) {
      setState(() => _stopping = true);
      await VoiceRecorder.cancel();
    }
    if (mounted) Navigator.of(context).pop();
  }

  String _formatClock(int seconds) {
    final m = (seconds ~/ 60).toString().padLeft(2, '0');
    final s = (seconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 18, 22, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(Icons.mic_rounded, size: 22, color: scheme.primary),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    '录制语音',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                  ),
                ),
                IconButton(
                  tooltip: '取消录音',
                  onPressed: _stopping ? null : _cancel,
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Column(
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      size: 34,
                      color: scheme.error,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13.5, color: scheme.error),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: _prepare,
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('重试'),
                    ),
                  ],
                ),
              )
            else ...[
              Container(
                width: 82,
                height: 82,
                decoration: BoxDecoration(
                  color: _recording
                      ? scheme.errorContainer
                      : scheme.surfaceContainerHighest,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.mic_rounded,
                  size: 38,
                  color: _recording ? scheme.error : scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                _recording ? _formatClock(_seconds) : '正在准备麦克风…',
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _recording ? '录音将在完成后作为语音消息发送' : '首次录音需要允许麦克风权限',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _stopping ? null : _cancel,
                      icon: const Icon(Icons.delete_outline_rounded, size: 18),
                      label: const Text('取消'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _recording && !_stopping ? _finish : null,
                      icon: _stopping
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.send_rounded, size: 18),
                      label: Text(_stopping ? '处理中…' : '完成并发送'),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
