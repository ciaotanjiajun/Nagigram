import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/downloads_store.dart';

void main() {
  test('desktop download folder follows Telegram Desktop', () {
    expect(DownloadsStore.desktopFolderName, 'Telegram Desktop');
  });

  test('Android download folder follows Telegram mobile', () {
    expect(DownloadsStore.androidFolderName, 'Telegram');
    final source = File(
      'android/app/src/main/kotlin/im/rinagi/telegram_client/MainActivity.kt',
    ).readAsStringSync();
    expect(source.contains(r'"${Environment.DIRECTORY_DOWNLOADS}/Telegram"'), isTrue);
    expect(source.contains(r'savedPath = "Download/Telegram/$safeName"'), isTrue);
    expect(source.contains('/Telegram Desktop'), isFalse);
  });
}