import '../core/translator.dart';

/// 目标语言代码 → 界面显示名（避免 chat_view / timeline_page 互相依赖）。
class TranslatorLabels {
  static String labelOf(String code) {
    return Translator.languages[code] ?? code;
  }
}