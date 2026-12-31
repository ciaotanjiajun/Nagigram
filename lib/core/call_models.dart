/// 一对一通话的状态与信令模型，对应 Rust 核心的 `call` 与 `updateCall`。
class TgCallConnection {
  TgCallConnection({
    required this.id,
    required this.ip,
    required this.ipv6,
    required this.port,
    this.turn = false,
    this.stun = false,
    this.tcp = false,
    this.username = '',
    this.password = '',
    this.peerTag = '',
  });

  final int id;
  final String ip;
  final String ipv6;
  final int port;
  final bool turn;
  final bool stun;
  final bool tcp;
  final String username;
  final String password;
  final String peerTag;

  factory TgCallConnection.fromRaw(Map<String, dynamic> raw) {
    return TgCallConnection(
      id: _toInt(raw['id']),
      ip: (raw['ip'] ?? '').toString(),
      ipv6: (raw['ipv6'] ?? '').toString(),
      port: _toInt(raw['port']),
      turn: raw['turn'] == true,
      stun: raw['stun'] == true,
      tcp: raw['tcp'] == true,
      username: (raw['username'] ?? '').toString(),
      password: (raw['password'] ?? '').toString(),
      peerTag: (raw['peer_tag'] ?? '').toString(),
    );
  }
}

class TgCall {
  TgCall({
    required this.id,
    required this.accessHash,
    required this.userId,
    required this.video,
    required this.outgoing,
    required this.state,
    required this.keyFingerprint,
    required this.started,
    required this.connections,
  });

  final int id;
  final int accessHash;
  final int userId;
  final bool video;
  final bool outgoing;

  /// waiting / requested / accepted / active / discarded
  final String state;
  final int keyFingerprint;
  final int started;
  final List<TgCallConnection> connections;

  bool get isIncoming => !outgoing && state == 'requested';
  bool get isActive => state == 'active';
  bool get isEnded => state == 'discarded';

  factory TgCall.fromRaw(Map<String, dynamic> raw) {
    final conns = <TgCallConnection>[];
    final list = raw['connections'];
    if (list is List) {
      for (final item in list) {
        if (item is Map) {
          conns.add(TgCallConnection.fromRaw(Map<String, dynamic>.from(item)));
        }
      }
    }
    return TgCall(
      id: _toInt(raw['id']),
      accessHash: _toInt(raw['access_hash']),
      userId: _toInt(raw['user_id']),
      video: raw['video'] == true,
      outgoing: raw['outgoing'] == true,
      state: (raw['state'] ?? 'waiting').toString(),
      keyFingerprint: _toInt(raw['key_fingerprint']),
      started: _toInt(raw['started']),
      connections: conns,
    );
  }
}

class TgCallSignaling {
  TgCallSignaling({
    required this.callId,
    required this.payload,
    this.data = const <int>[],
  });

  final int callId;
  final String payload;

  /// 外部媒体引擎模式下的原始信令字节，已由引擎完成加密与解密。
  final List<int> data;
}

int _toInt(Object? v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v) ?? 0;
  return 0;
}
