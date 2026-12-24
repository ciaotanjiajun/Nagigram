/// 目标语言代码 → 界面显示名（避免 chat_view / timeline_page 互相依赖）。
class TranslatorLabels {
  static String labelOf(String code) {
    const map = <String, String>{
      'zh-CN': '简体中文',
      'zh-TW': '繁體中文',
      'en': 'English',
      'ja': '日本語',
      'ko': '한국어',
      'ru': 'Русский',
      'fr': 'Français',
      'de': 'Deutsch',
      'es': 'Español',
    };
    return map[code] ?? code;
  }
}