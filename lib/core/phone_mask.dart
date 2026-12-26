/// 手机号脱敏：界面上只展示号段前三位与后四位，中间用星号遮挡。
String maskPhone(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  if (trimmed.contains('*')) {
    if (trimmed.startsWith('+86 ')) {
      return trimmed.substring(4).trim();
    }
    return trimmed;
  }
  final digits = trimmed.replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.isEmpty) return '';
  if (digits.length <= 4) return digits;
  if (digits.length <= 7) {
    return '${digits.substring(0, 2)}****${digits.substring(digits.length - 2)}';
  }
  if (digits.startsWith('86') && digits.length == 13) {
    return '${digits.substring(2, 5)}****${digits.substring(digits.length - 4)}';
  }
  if (digits.length == 11) {
    return '${digits.substring(0, 3)}****${digits.substring(digits.length - 4)}';
  }
  return '${digits.substring(0, 3)}****${digits.substring(digits.length - 4)}';
}