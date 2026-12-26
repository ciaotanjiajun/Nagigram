/// 翻译服务商说明；凭据配置字段映射到 AppState 的 `translate_<key>` 配置项。
class TranslationProviderField {
  const TranslationProviderField({
    required this.key,
    required this.label,
    required this.hint,
    this.secret = false,
  });

  final String key;
  final String label;
  final String hint;
  final bool secret;
}

class TranslationProviderSpec {
  const TranslationProviderSpec({
    required this.id,
    required this.name,
    required this.summary,
    this.fields = const [],
  });

  final String id;
  final String name;
  final String summary;
  final List<TranslationProviderField> fields;

  bool get needsConfig => fields.isNotEmpty;
}

const List<TranslationProviderSpec> translationProviders = [
  TranslationProviderSpec(
    id: 'google',
    name: 'Google 翻译',
    summary: '免费直连 · 支持语言最多',
  ),
  TranslationProviderSpec(
    id: 'deepl',
    name: 'DeepL 翻译',
    summary: '免费直连 · 长句更自然',
  ),
  TranslationProviderSpec(
    id: 'microsoft',
    name: 'Microsoft 翻译',
    summary: '免费直连 · 微软在线引擎',
  ),
  TranslationProviderSpec(
    id: 'yandex',
    name: 'Yandex 翻译',
    summary: '免费直连 · 小语种友好',
  ),
  TranslationProviderSpec(
    id: 'lingocloud',
    name: 'Lingocloud 彩云小译',
    summary: '需填写 Token · 官方提供免费额度',
    fields: [
      TranslationProviderField(
        key: 'lingocloud_token',
        label: '访问令牌',
        hint: '在彩云科技开放平台申请 Token',
        secret: true,
      ),
    ],
  ),
  TranslationProviderSpec(
    id: 'youdao',
    name: 'YouDao 有道翻译',
    summary: '需填写应用 ID 与密钥 · 官方提供免费额度',
    fields: [
      TranslationProviderField(
        key: 'youdao_app_id',
        label: '应用 ID',
        hint: '有道智云开放平台的应用 ID',
      ),
      TranslationProviderField(
        key: 'youdao_app_secret',
        label: '应用密钥',
        hint: '有道智云开放平台的应用密钥',
        secret: true,
      ),
    ],
  ),
  TranslationProviderSpec(
    id: 'sogou',
    name: 'Sogou 搜狗翻译',
    summary: '免费直连 · 搜狗在线引擎',
  ),
  TranslationProviderSpec(
    id: 'baidu',
    name: 'Baidu 百度翻译',
    summary: '需填写 App ID 与密钥 · 官方提供免费额度',
    fields: [
      TranslationProviderField(
        key: 'baidu_app_id',
        label: 'App ID',
        hint: '百度翻译开放平台的 App ID',
      ),
      TranslationProviderField(
        key: 'baidu_app_key',
        label: '密钥',
        hint: '百度翻译开放平台的密钥',
        secret: true,
      ),
    ],
  ),
];

TranslationProviderSpec translationProviderById(String id) {
  for (final p in translationProviders) {
    if (p.id == id) return p;
  }
  return translationProviders.first;
}