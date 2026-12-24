import 'package:flutter/material.dart';

import '../core/qr_code.dart';

/// 把一段文本渲染成二维码（纯 Flutter Canvas，零第三方依赖）。
/// 白底 + 深色模块，内置 4 模块宽的静区，保证扫码器在深浅主题下都能识别。
class QrCodeView extends StatelessWidget {
  const QrCodeView({
    super.key,
    required this.data,
    this.size = 240,
    this.darkColor = const Color(0xFF14142B),
  });

  final String data;
  final double size;
  final Color darkColor;

  @override
  Widget build(BuildContext context) {
    final qr = QrCode.encodeText(data);
    return Semantics(
      label: '登录二维码',
      image: true,
      child: SizedBox(
        width: size,
        height: size,
        child: CustomPaint(painter: _QrPainter(qr, darkColor)),
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.qr, this.darkColor);

  final QrCode qr;
  final Color darkColor;

  static const int _quiet = 4;

  @override
  void paint(Canvas canvas, Size size) {
    final n = qr.size + _quiet * 2;
    final cell = size.width / n;
    // 白底（带一点点圆角由外层容器负责，这里铺满即可）
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final paint = Paint()
      ..color = darkColor
      ..isAntiAlias = false;
    // 按行合并连续深色模块，一次画一条矩形，避免逐格绘制出现细缝
    for (int y = 0; y < qr.size; y++) {
      int x = 0;
      while (x < qr.size) {
        if (!qr.isDark(x, y)) {
          x++;
          continue;
        }
        final start = x;
        while (x < qr.size && qr.isDark(x, y)) {
          x++;
        }
        final left = (start + _quiet) * cell;
        final right = (x + _quiet) * cell;
        final top = (y + _quiet) * cell;
        final bottom = (y + _quiet + 1) * cell;
        canvas.drawRect(Rect.fromLTRB(left, top, right + 0.01, bottom + 0.01), paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrPainter oldDelegate) => oldDelegate.qr != qr || oldDelegate.darkColor != darkColor;
}