import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/call_models.dart';

void main() {
  test('TgCall 解析连接列表与通话状态', () {
    final call = TgCall.fromRaw({
      'id': 9007199254740993,
      'access_hash': 42,
      'user_id': 10086,
      'video': true,
      'outgoing': true,
      'state': 'active',
      'key_fingerprint': 123456789,
      'started': 1700000000,
      'connections': [
        {
          '@type': 'callConnectionWebrtc',
          'id': 7,
          'ip': '149.154.175.10',
          'ipv6': '',
          'port': 19302,
          'turn': true,
          'stun': false,
          'username': 'u',
          'password': 'p',
        },
        {
          '@type': 'callConnection',
          'id': 8,
          'ip': '1.2.3.4',
          'ipv6': '',
          'port': 443,
          'tcp': true,
          'peer_tag': 'aabb',
        },
      ],
    });
    expect(call.id, 9007199254740993);
    expect(call.accessHash, 42);
    expect(call.userId, 10086);
    expect(call.video, isTrue);
    expect(call.isActive, isTrue);
    expect(call.isIncoming, isFalse);
    expect(call.connections.length, 2);
    expect(call.connections.first.turn, isTrue);
    expect(call.connections.first.port, 19302);
    expect(call.connections.last.tcp, isTrue);
    expect(call.connections.last.peerTag, 'aabb');
  });

  test('TgCall 识别来电状态', () {
    final call = TgCall.fromRaw({
      'id': 1,
      'user_id': 2,
      'state': 'requested',
      'outgoing': false,
    });
    expect(call.isIncoming, isTrue);
    expect(call.isEnded, isFalse);
  });

  test('TgCall 识别已结束状态', () {
    final call = TgCall.fromRaw({'id': 1, 'state': 'discarded'});
    expect(call.isEnded, isTrue);
  });

  test('TgCallSignaling 携带外部媒体引擎原始信令字节', () {
    final sig = TgCallSignaling(callId: 7, payload: '', data: [1, 2, 255]);
    expect(sig.callId, 7);
    expect(sig.payload, isEmpty);
    expect(sig.data, [1, 2, 255]);
  });
}
