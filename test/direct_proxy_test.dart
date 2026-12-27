import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/direct_proxy.dart';

void main() {
  group('MTProxy 候选解析', () {
    test('去重并把 FakeTLS 节点排在前面', () {
      final parsed = DirectConnectController.parseCandidates([
        'tg://proxy?server=plain.example&port=443&secret=0123456789abcdef0123456789abcdef\n'
            'tg://proxy?server=fake.example&port=443&secret=ee0123456789abcdef0123456789abcdef7777772e636c6f7564666c6172652e636f6d',
        'tg://proxy?server=plain.example&port=443&secret=0123456789abcdef0123456789abcdef',
      ]);
      expect(parsed.map((p) => p.host).toList(), ['fake.example', 'plain.example']);
      expect(parsed.first.isFakeTls, isTrue);
      expect(parsed.last.isFakeTls, isFalse);
    });

    test('内置节点快照可用且全部能解析成 FakeTLS 节点', () {
      final seeds = DirectConnectController.builtinSeeds();
      expect(seeds.length, greaterThanOrEqualTo(8));
      expect(seeds.every((p) => p.isFakeTls), isTrue);
      expect(seeds.map((p) => p.key).toSet().length, seeds.length);
    });

    test('公共列表包含国内更容易直连的镜像源', () {
      expect(
        DirectConnectController.sources.any((u) => u.contains('jsdelivr.net')),
        isTrue,
      );
      expect(
        DirectConnectController.sources.any((u) => u.contains('gh-proxy.com')),
        isTrue,
      );
    });
  });
}