// 开发用：把 QrCode 矩阵打印成 0/1 文本，供外部解码器（如 Python OpenCV）校验编码正确性。
// 用法：dart run tool/qr_check.dart "tg://login?token=..."
import 'dart:io';

import 'package:telegram_client/core/qr_code.dart';

void main(List<String> args) {
  final text = args.isNotEmpty ? args.join(' ') : 'tg://login?token=TmFnaWdyYW1fRGVtb19RckxvZ2luX1Rva2VuXzIwMjYxMjI0';
  final qr = QrCode.encodeText(text);
  stdout.writeln('version=${qr.version} size=${qr.size} mask=${qr.mask} chars=${text.length}');
  stdout.writeln('text=$text');
  for (final row in qr.modules) {
    stdout.writeln(row.map((d) => d ? '1' : '0').join());
  }
}