import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/models.dart';

void main() {
  group('formatTdUserStatus', () {
    final now = DateTime(2026, 12, 30, 10, 10);

    test('在线与最近上线档位', () {
      expect(formatTdUserStatus({'@type': 'userStatusOnline'}, now: now), '在线');
      expect(
        formatTdUserStatus({'@type': 'userStatusRecently'}, now: now),
        '最近曾上线',
      );
      expect(
        formatTdUserStatus({'@type': 'userStatusLastWeek'}, now: now),
        '最近一周内曾上线',
      );
      expect(
        formatTdUserStatus({'@type': 'userStatusLastMonth'}, now: now),
        '最近一月内曾上线',
      );
    });

    test('精确上线时间按日期格式显示', () {
      final wasOnline = DateTime(2026, 12, 14, 9, 30).millisecondsSinceEpoch ~/ 1000;
      expect(
        formatTdUserStatus(
          {'@type': 'userStatusOffline', 'was_online': wasOnline},
          now: now,
        ),
        '最近上线于 12/14/26',
      );
    });

    test('当天上线显示时分', () {
      final wasOnline = DateTime(2026, 12, 30, 8, 5).millisecondsSinceEpoch ~/ 1000;
      expect(
        formatTdUserStatus(
          {'@type': 'userStatusOffline', 'was_online': wasOnline},
          now: now,
        ),
        '最近上线于 08:05',
      );
    });

    test('空状态不显示副标题', () {
      expect(formatTdUserStatus({'@type': 'userStatusEmpty'}, now: now), '');
      expect(formatTdUserStatus(null, now: now), '');
    });
  });
}
