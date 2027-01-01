import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('所有 PopupMenuButton 均关闭展开动画', () {
    final dir = Directory('lib/ui');
    final files = dir.listSync().whereType<File>().where(
      (file) => file.path.endsWith('.dart'),
    );
    var checked = 0;
    for (final file in files) {
      final source = file.readAsStringSync();
      var start = 0;
      while (true) {
        final index = source.indexOf('PopupMenuButton<', start);
        if (index < 0) break;
        checked++;
        final tail = source
            .substring(index, (index + 400).clamp(0, source.length))
            .replaceAll(RegExp(r'\s+'), ' ');
        expect(
          tail,
          contains('popUpAnimationStyle: AnimationStyle.noAnimation'),
          reason: '${file.path} 的 PopupMenuButton 缺少无动画配置',
        );
        start = index + 1;
      }
    }
    expect(checked, greaterThanOrEqualTo(2));
  });

  test('所有 showMenu 均关闭展开动画', () {
    final dir = Directory('lib/ui');
    final files = dir.listSync().whereType<File>().where(
      (file) => file.path.endsWith('.dart'),
    );
    var checked = 0;
    for (final file in files) {
      final source = file.readAsStringSync();
      var start = 0;
      while (true) {
        final index = source.indexOf('showMenu<', start);
        if (index < 0) break;
        checked++;
        final tail = source
            .substring(index, (index + 400).clamp(0, source.length))
            .replaceAll(RegExp(r'\s+'), ' ');
        expect(
          tail,
          contains('popUpAnimationStyle: AnimationStyle.noAnimation'),
          reason: '${file.path} 的 showMenu 缺少无动画配置',
        );
        start = index + 1;
      }
    }
    expect(checked, greaterThanOrEqualTo(1));
  });

  test('AnimationStyle.noAnimation 可关闭弹出菜单过渡', () {
    expect(AnimationStyle.noAnimation.duration, Duration.zero);
    expect(AnimationStyle.noAnimation.reverseDuration, Duration.zero);
  });
}
