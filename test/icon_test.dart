import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

// Telegram 官方 logo（viewBox 0 0 240 240）三段路径，逐字取自官方 SVG。
const officialFold =
    'M81.229,128.772l14.237,39.406s1.78,3.687,3.686,3.687,30.255-29.492,'
    '30.255-29.492l31.525-60.89L81.737,118.6Z';
const officialTail =
    'M100.106,138.878l-2.733,29.046s-1.144,8.9,7.754,0,17.415-15.763,'
    '17.415-15.763';
const officialWing =
    'M81.486,130.178,52.2,120.636s-3.5-1.42-2.373-4.64c.232-.664.7-1.229,'
    '2.1-2.2,6.489-4.523,120.106-45.36,120.106-45.36s3.208-1.081,5.1-.362a'
    '2.766,2.766,0,0,1,1.885,2.055,9.357,9.357,0,0,1,.254,2.585c-.009.752'
    '-.1,1.449-.169,2.542-.692,11.165-21.4,94.493-21.4,94.493s-1.239,4.876'
    '-5.678,5.043A8.13,8.13,0,0,1,146.1,172.5c-8.711-7.493-38.819-27.727'
    '-45.472-32.177a1.27,1.27,0,0,1-.546-.9c-.093-.469.417-1.05.417-1.05s'
    '52.426-46.6,53.821-51.492c.108-.379-.3-.566-.848-.4-3.482,1.281-63.844'
    ',39.4-70.506,43.607A3.21,3.21,0,0,1,81.486,130.178Z';
const officialPlaneCenter = (x: 114.27, y: 121.20);
// 官方纸飞机路径相对 viewBox 圆心 (120,120) 的最远着色半径，240 坐标系单位。
const officialMaxRadius = 82.8;
// 官方纸飞机外接框宽度，240 坐标系单位（对应母版 48.4% 宽）。
const officialPlaneWidth = 129.6;

class IconMetrics {
  const IconMetrics({
    required this.width,
    required this.height,
    required this.minX,
    required this.maxX,
    required this.minY,
    required this.maxY,
    required this.backgroundPixels,
    required this.foregroundPixels,
    required this.inkPixels,
    required this.inkSumX,
    required this.inkSumY,
  });

  final int width;
  final int height;
  final int minX;
  final int maxX;
  final int minY;
  final int maxY;
  final int backgroundPixels;
  final int foregroundPixels;
  final int inkPixels;
  final int inkSumX;
  final int inkSumY;

  double get boxWidth => maxX - minX + 1;
  double get boxHeight => maxY - minY + 1;
  double get centerX => (minX + maxX + 1) / 2 / width;
  double get centerY => (minY + maxY + 1) / 2 / height;

  /// 实际着色面积的质心（视觉重量中心），用于校验光学居中而非只看外接框。
  double get centroidX => inkPixels == 0 ? 0.5 : inkSumX / inkPixels / width;
  double get centroidY => inkPixels == 0 ? 0.5 : inkSumY / inkPixels / height;
}

Future<IconMetrics> measureIcon(String path) async {
  final bytes = File(path).readAsBytesSync();
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  final image = frame.image;
  final imageWidth = image.width;
  final imageHeight = image.height;
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  expect(data, isNotNull);
  final ByteData pixels = data!;
  var minX = imageWidth, maxX = -1, minY = imageHeight, maxY = -1;
  var bgCount = 0, fgCount = 0;
  var inkPixels = 0, inkSumX = 0, inkSumY = 0;
  for (var y = 0; y < imageHeight; y++) {
    for (var x = 0; x < imageWidth; x++) {
      final i = (y * imageWidth + x) * 4;
      final r = pixels.getUint8(i);
      final g = pixels.getUint8(i + 1);
      final b = pixels.getUint8(i + 2);
      final a = pixels.getUint8(i + 3);
      if (a > 240 && r == 234 && g == 221 && b == 255) bgCount++;
      if (a >= 250 && r == 98 && g == 91 && b == 113) fgCount++;
      // rawRgba 是预乘透明度；只统计完全不透明的像素，避免把圆角底色的半透明抗锯齿边误判为前景。
      if (a >= 250 &&
          r < 200 &&
          (r - g).abs() < 40 &&
          (g - b).abs() < 55 &&
          b < 220) {
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
        inkPixels++;
        inkSumX += x;
        inkSumY += y;
      }
    }
  }
  image.dispose();
  return IconMetrics(
    width: imageWidth,
    height: imageHeight,
    minX: minX,
    maxX: maxX,
    minY: minY,
    maxY: maxY,
    backgroundPixels: bgCount,
    foregroundPixels: fgCount,
    inkPixels: inkPixels,
    inkSumX: inkSumX,
    inkSumY: inkSumY,
  );
}

double _attr(String xml, String name) {
  final match = RegExp('android:$name="(-?[0-9.]+)"').firstMatch(xml);
  expect(match, isNotNull, reason: '缺少 android:$name');
  return double.parse(match!.group(1)!);
}

List<String> _pathDataList(String xml) => RegExp('android:pathData="([^"]+)"')
    .allMatches(xml)
    .map((m) => m.group(1)!)
    .toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('1024 图标小幅左移修正偏右，尺寸在 48%–50% 且视觉质心居中', () async {
    final metrics = await measureIcon('assets/app_icon.png');
    expect(metrics.width, 1024);
    expect(metrics.height, 1024);
    expect(metrics.minX, greaterThanOrEqualTo(0));
    expect(metrics.maxX, lessThan(1024));
    final widthRatio = metrics.boxWidth / metrics.width;
    final heightRatio = metrics.boxHeight / metrics.height;
    final longestRatio = widthRatio > heightRatio ? widthRatio : heightRatio;
    expect(widthRatio, inInclusiveRange(0.48, 0.50));
    expect(longestRatio, inInclusiveRange(0.48, 0.50));
    expect(heightRatio, inInclusiveRange(0.38, 0.42));
    // 官方路径右侧主翼视觉重量更大，整组左移 1.8 个 viewBox 单位（画布 0.75%）：
// 外接框中心约 47.2%，未加权像素质心约 51.6%，加权视觉质心约 52.1%，在轮廓与视觉重量之间折中。
    expect(metrics.centerX, inInclusiveRange(0.468, 0.476));
    expect((metrics.centerY - 0.5).abs(), lessThanOrEqualTo(0.006));
    expect((metrics.centroidX - 0.5).abs(), lessThanOrEqualTo(0.025));
    expect((metrics.centroidY - 0.5).abs(), lessThanOrEqualTo(0.01));
    // 背景 #EADDFF 与前景主色 #625B71 保持不变。
    expect(metrics.backgroundPixels, greaterThan(1024 * 1024 ~/ 2));
    expect(metrics.foregroundPixels, greaterThan(1024 * 1024 ~/ 20));
  });

  test('Android 自适应前景与单色层保留官方路径、等比缩放和相对位置', () {
    const dir = 'android/app/src/main/res/drawable';
    for (final file in ['ic_launcher_foreground.xml', 'ic_launcher_monochrome.xml']) {
      final xml = File('$dir/$file').readAsStringSync();
      expect(xml, contains('android:viewportWidth="240"'));
      expect(xml, contains('android:viewportHeight="240"'));
      expect(_pathDataList(xml), [officialFold, officialTail, officialWing]);
      final sx = _attr(xml, 'scaleX');
      final sy = _attr(xml, 'scaleY');
      final tx = _attr(xml, 'translateX');
      final ty = _attr(xml, 'translateY');
      expect(sx, closeTo(sy, 0.0001), reason: '只允许整组等比缩放');
      // 108dp 前景层只有中央 72dp 可见，前景按 72/108 缩小后才能与母版同比例；
      // 并且和母版一样在绕画布圆心缩放的基础上左移 1.8 个 viewBox 单位修正视觉中心。
      expect(sx, closeTo(0.895 * 72 / 108, 0.001));
      expect(tx, closeTo(120 * (1 - sx) - 1.8, 0.01));
      expect(ty, closeTo(120 * (1 - sy), 0.01));
      final visibleCenterX = (sx * officialPlaneCenter.x + tx - 40) / 160;
      final visibleCenterY = (sy * officialPlaneCenter.y + ty - 40) / 160;
      expect(visibleCenterX, inInclusiveRange(0.462, 0.474));
      expect(visibleCenterY, inInclusiveRange(0.49, 0.52));
      // 108dp 画布的安全区为直径 66dp 的圆，缩放后前景最远点不能超出 33dp 半径。
      expect(sx * officialMaxRadius * 108 / 240, lessThanOrEqualTo(33.0));
      // 纸飞机占可见 72dp 图标宽度应保持母版的 48%–50%，机头不贴遮罩边缘。
      final visibleWidthRatio = sx * officialPlaneWidth * 108 / 240 / 72;
      expect(visibleWidthRatio, inInclusiveRange(0.48, 0.50));
      expect(xml, isNot(contains('android:rotation')));
    }
    final colors = File('android/app/src/main/res/values/colors.xml').readAsStringSync();
    expect(colors, contains('#FFEADDFF'));
    expect(colors, contains('#FF625B71'));
  });

  test('Android 传统图标、Windows 图标与打包源母版已同步导出', () async {
    const densities = {'mdpi': 48, 'hdpi': 72, 'xhdpi': 96, 'xxhdpi': 144, 'xxxhdpi': 192};
    for (final entry in densities.entries) {
      final icon = File('android/app/src/main/res/mipmap-${entry.key}/ic_launcher.png');
      final round = File('android/app/src/main/res/mipmap-${entry.key}/ic_launcher_round.png');
      expect(icon.existsSync(), isTrue);
      expect(round.existsSync(), isTrue);
      final bytes = icon.readAsBytesSync();
      expect(bytes.length, greaterThan(0));
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      expect(frame.image.width, entry.value);
      expect(frame.image.height, entry.value);
      frame.image.dispose();
    }
    final legacy = await measureIcon('android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png');
    expect((legacy.centerX - 0.464).abs(), lessThanOrEqualTo(0.015));
    expect((legacy.centerY - 0.5).abs(), lessThanOrEqualTo(0.015));
    final ico = File('windows/runner/resources/app_icon.ico');
    expect(ico.existsSync(), isTrue);
    expect(ico.readAsBytesSync().sublist(0, 4), [0, 0, 1, 0]);
    expect(File('../_setup/build/icon_master/icon_master.png').existsSync(), isTrue);
  });

  test('Android 通知栏小图标使用与软件图标相同的纸飞机路径', () {
    final xml = File('android/app/src/main/res/drawable/ic_notification.xml')
        .readAsStringSync();
    expect(xml, contains('android:viewportWidth="24"'));
    expect(xml, contains('android:viewportHeight="24"'));
    expect(_pathDataList(xml), [officialFold, officialTail, officialWing]);
    expect(xml, isNot(contains('M2.01,21L23,12')));
    expect(xml, contains('android:fillColor="#FFFFFFFF"'));
  });
}