/// 内置 Telegram API 凭据（应用级身份，不是用户账号密码）。
///
/// 当前临时使用 TDLib 官方示例凭据：公开示例 ID 在服务端有限流，只适合测试和临时过渡。
/// 用户自有凭据获批后，只需要替换这里的 id / hash 并重新构建三端，
/// 不需要改登录流程或让用户重新填写。
class BuiltinApi {
  static const int id = 94575;
  static const String hash = 'a3406de8d171bb422bb6ddf3bbd800e2';
}