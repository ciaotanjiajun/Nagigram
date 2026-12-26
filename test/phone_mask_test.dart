import 'package:flutter_test/flutter_test.dart';

import 'package:telegram_client/core/phone_mask.dart';

void main() {
  test('maskPhone 隐藏中国大陆手机号中间位', () {
    expect(maskPhone('8619282245842'), '192****5842');
    expect(maskPhone('+8613800138000'), '138****8000');
    expect(maskPhone('13800138000'), '138****8000');
  });

  test('maskPhone 已脱敏或空值保持安全输出', () {
    expect(maskPhone(''), '');
    expect(maskPhone('+86 138****0000'), '138****0000');
    expect(maskPhone('138****0000'), '138****0000');
    expect(maskPhone('1234'), '1234');
    expect(maskPhone('1234567'), '12****67');
    expect(maskPhone('4915112345678'), '491****5678');
  });
}