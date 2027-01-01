import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/device_session_logic.dart';

void main() {
  test('Telegram 返回的 183 天按 6 个月展示且不会多出重复档位', () {
    expect(normalizeInactiveSessionTtl(183), 180);
    expect(inactiveSessionTtlLabel(183), '6 个月');
    expect(inactiveSessionTtlLabel(180), '6 个月');
    expect(inactiveSessionTtlLabel(365), '1 年');
    expect(inactiveSessionTtlLabel(90), '3 个月');
    expect(inactiveSessionTtlLabel(30), '1 个月');
    expect(inactiveSessionTtlLabel(7), '7 天');
  });

  test('解析服务端 TTL 时把近似月份天数归一化', () {
    expect(parseInactiveSessionTtl(183), 180);
    expect(parseInactiveSessionTtl(30), 30);
    expect(parseInactiveSessionTtl(92), 90);
    expect(parseInactiveSessionTtl(0), 180);
  });
}
