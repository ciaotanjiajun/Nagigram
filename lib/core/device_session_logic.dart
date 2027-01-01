/// 设备管理页「自动终止旧会话」可选周期，单位天，与 TDLib 1–366 天限制一致。
const List<int> inactiveSessionTtlOptions = <int>[30, 90, 180, 365];

/// 把服务端返回的近似天数归一化为界面标准档位。
///
/// Telegram 的「6 个月」会返回 183 天（其他月份档位也可能因大小月略有偏差），
/// 直接展示就会冒出「183 天」这种和 6 个月并排的怪选项。
int normalizeInactiveSessionTtl(int days) {
  if (days == 365 || days == 366) return 365;
  if (days >= 180 && days <= 184) return 180;
  if (days >= 89 && days <= 92) return 90;
  if (days >= 29 && days <= 31) return 30;
  return days;
}

/// 解析 `getActiveSessions` 返回的 `inactive_session_ttl_days`，越界时回退。
int parseInactiveSessionTtl(dynamic raw, {int fallback = 180}) {
  final days = raw is num ? raw.toInt() : int.tryParse('${raw ?? ''}') ?? 0;
  if (days >= 1 && days <= 366) return normalizeInactiveSessionTtl(days);
  return fallback >= 1 && fallback <= 366 ? fallback : 180;
}

/// 把自动终止旧会话的天数转为界面文案，例如 183 → 「6 个月」。
String inactiveSessionTtlLabel(int days) {
  final normalized = normalizeInactiveSessionTtl(days);
  if (normalized == 365) return '1 年';
  if (normalized == 180) return '6 个月';
  if (normalized == 90) return '3 个月';
  if (normalized == 30) return '1 个月';
  if (normalized % 30 == 0 && normalized > 30) return '${normalized ~/ 30} 个月';
  return '$days 天';
}
