import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/ui/theme.dart';

void main() {
  group('品牌主题规范', () {
    test('默认种子色为品牌紫 #8B5CF6', () {
      expect(kBrandSeed, const Color(0xFF8B5CF6));
    });

    for (final brightness in Brightness.values) {
      final label = brightness == Brightness.light ? '浅色' : '深色';

      test('$label 默认主题与 tonalSpot 生成结果一致', () {
        final theme = buildAppTheme(brightness);
        final expected = ColorScheme.fromSeed(
          seedColor: const Color(0xFF8B5CF6),
          brightness: brightness,
          dynamicSchemeVariant: DynamicSchemeVariant.tonalSpot,
        );
        expect(theme.colorScheme, equals(expected));
        expect(theme.colorScheme.primary, expected.primary);
        expect(theme.colorScheme.surface, expected.surface);
        expect(theme.useMaterial3, isTrue);
      });

      test('$label 自定义种子色也走 tonalSpot 生成', () {
        const custom = Color(0xFF10A37F);
        final theme = buildAppTheme(brightness, seedColor: custom);
        final expected = ColorScheme.fromSeed(
          seedColor: custom,
          brightness: brightness,
          dynamicSchemeVariant: DynamicSchemeVariant.tonalSpot,
        );
        expect(theme.colorScheme, equals(expected));
      });
    }

    test('动态取色关闭或取色失败回退品牌紫，开启且取到强调色用系统种子', () {
      const system = Color(0xFF4285F4);
      expect(
        resolveThemeSeed(dynamicColor: false, systemAccent: system),
        kBrandSeed,
      );
      expect(resolveThemeSeed(dynamicColor: false), kBrandSeed);
      expect(
        resolveThemeSeed(dynamicColor: true, systemAccent: null),
        kBrandSeed,
      );
      expect(
        resolveThemeSeed(dynamicColor: true, systemAccent: system),
        system,
      );
    });
  });
}