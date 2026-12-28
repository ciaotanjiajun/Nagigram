/// 应用版本口径（CalVer · 日期版，与音乐仓库 Music 一致）
///
/// 规则：
/// - **正式版**（[channel] = `release`）：版本号只有日期，如 `2026.12.24`
/// - **测试版**（[channel] = `debug`）：日期后追加 `.N`，表示当天第 N 版，如 `2026.12.24.1`
///
/// pubspec 的 `version:` 写 `<日期>+<YYYYMMDD*100 + 序号>`（rease = +0，debug = +N），
/// 由 `_setup\set_version.ps1 -Channel release|debug [-Pre N]` 统一写入本文件、pubspec.yaml 与
/// `_setup\version.txt`（打包脚本据此命名 zip）。
class AppVersion {
  /// 发布通道：`release` 正式版 / `debug` 测试版
  static const String channel = 'release';

  /// 版本日期：`YYYY.MM.DD`
  static const String date = '2026.12.29';

  /// 当天版本序号（仅测试版生效）：1 = 当天第 1 版，2 = 当天第 2 版…
  static const int pre = 0;

  static const bool isDebug = channel == 'debug';

  /// 完整版本号：正式版 = 日期；测试版 = 日期 + `.<当天第几版>`
  static const String full = isDebug ? '$date.$pre' : date;

  /// 用户可见版本号（与 [full] 同值）
  static const String display = full;
}