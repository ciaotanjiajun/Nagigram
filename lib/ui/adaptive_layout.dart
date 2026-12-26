import 'dart:io';

import 'package:flutter/widgets.dart';

/// 判断当前窗口是否应使用手机单栏布局。
///
/// 除宽度小于 760 的窄屏外，Android 手机横屏的逻辑宽度常超过 760，
/// 但逻辑高度很矮（约 360–460），此时如果仍走桌面左侧导航两栏，
/// 左侧导航与聊天头部会因可用高度不足而重叠。这里把「矮横屏」也归入单栏。
bool useCompactSinglePane(BuildContext context, BoxConstraints constraints) {
  if (constraints.maxWidth < 760) return true;
  if (Platform.isAndroid &&
      constraints.maxWidth > constraints.maxHeight &&
      constraints.maxHeight < 520) {
    return true;
  }
  return false;
}

/// 是否为高度很矮的手机横屏。
bool isShortLandscape(BuildContext context, BoxConstraints constraints) {
  return Platform.isAndroid &&
      constraints.maxWidth > constraints.maxHeight &&
      constraints.maxHeight < 520;
}