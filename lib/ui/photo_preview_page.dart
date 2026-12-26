import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

Future<void> openPhotoPreview(BuildContext context, String path) {
  return Navigator.of(context, rootNavigator: true).push(
    PageRouteBuilder<void>(
      opaque: true,
      barrierColor: Colors.black,
      transitionDuration: const Duration(milliseconds: 200),
      reverseTransitionDuration: const Duration(milliseconds: 160),
      pageBuilder: (_, __, ___) => PhotoPreviewPage(path: path),
      transitionsBuilder: (_, animation, __, child) => FadeTransition(
        opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
        child: child,
      ),
    ),
  );
}

class PhotoPreviewPage extends StatefulWidget {
  const PhotoPreviewPage({super.key, required this.path});

  final String path;

  @override
  State<PhotoPreviewPage> createState() => _PhotoPreviewPageState();
}

class _PhotoPreviewPageState extends State<PhotoPreviewPage> {
  static const double _maxScale = 5;

  final TransformationController _controller = TransformationController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  double get _scale => _controller.value.getMaxScaleOnAxis();

  void _toggleZoom() {
    if (_scale > 1.02) {
      _controller.value = Matrix4.identity();
    } else {
      _controller.value = Matrix4.diagonal3Values(2.4, 2.4, 1);
    }
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final current = _scale;
    final factor = event.scrollDelta.dy < 0 ? 1.12 : 1 / 1.12;
    final next = (current * factor).clamp(1.0, _maxScale).toDouble();
    if ((next - current).abs() < 0.001) return;
    _controller.value = Matrix4.diagonal3Values(next, next, 1);
  }

  @override
  Widget build(BuildContext context) {
    final file = File(widget.path);
    final exists = file.existsSync();
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Positioned.fill(
            child: Listener(
              onPointerSignal: _handlePointerSignal,
              child: InteractiveViewer(
                transformationController: _controller,
                minScale: 1,
                maxScale: _maxScale,
                boundaryMargin: const EdgeInsets.all(96),
                clipBehavior: Clip.none,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onDoubleTap: _toggleZoom,
                  child: SizedBox.expand(
                    child: exists
                        ? Image.file(
                            file,
                            fit: BoxFit.contain,
                            errorBuilder: (_, __, ___) => const _PreviewMessage(
                              icon: Icons.broken_image_outlined,
                              label: '图片加载失败',
                            ),
                          )
                        : const _PreviewMessage(
                            icon: Icons.image_not_supported_outlined,
                            label: '图片文件不存在',
                          ),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: Row(
                  children: [
                    const Spacer(),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.of(context).maybePop(),
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.black.withValues(alpha: 0.5),
                        foregroundColor: Colors.white,
                      ),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 18,
            child: SafeArea(
              top: false,
              child: IgnorePointer(
                child: Text(
                  '双指捏合或滚轮缩放 · 拖动查看 · 双击复位',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.white.withValues(alpha: 0.72),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PreviewMessage extends StatelessWidget {
  const _PreviewMessage({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 42, color: Colors.white70),
          const SizedBox(height: 10),
          Text(label, style: const TextStyle(fontSize: 14, color: Colors.white70)),
        ],
      ),
    );
  }
}