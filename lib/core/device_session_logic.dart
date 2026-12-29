/// 设备管理页「自动终止旧会话」可选周期，单位天，与 TDLib 1–366 天限制一致。
const List<int> inactiveSessionTtlOptions = <int>[30, 90, 180, 365];

/// 解析 `getActiveSessions` 返回的 `inactive_session_ttl_days`，越界时回退。
int parseInactiveSessionTtl(dynamic raw, {int fallback = 180}) {
  final days = raw is num ? raw.toInt() : int.tryParse('${raw ?? ''}') ?? 0;
  if (days >= 1 && days <= 366) return days;
  return fallback >= 1 && fallback <= 366 ? fallback : 180;
}

/// 把自动终止旧会话的天数转为界面文案，例如 180 → 「6 个月」。
String inactiveSessionTtlLabel(int days) {
  if (days == 365 || days == 366) return '1 年';
  if (days == 180) return '6 个月';
  if (days == 90) return '3 个月';
  if (days == 30) return '1 个月';
  if (days % 30 == 0 && days > 30) return '${days ~/ 30} 个月';
  return '$days 天';
}
