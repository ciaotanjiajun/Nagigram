import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/sha256.dart';

void main() {
  group('SHA-256', () {
    test('matches standard vectors', () {
      expect(
        sha256Hex(const []),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
      expect(
        sha256Hex(utf8.encode('abc')),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(
        sha256Hex(utf8.encode('hello')),
        '2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824',
      );
    });

    test('streams buffered and chunked input identically', () {
      final data = List<int>.generate(100000, (i) => i % 251);
      final whole = sha256Hex(data);
      final digest = Sha256Digest();
      for (var i = 0; i < data.length; i += 777) {
        final end = (i + 777).clamp(0, data.length);
        digest.add(data.sublist(i, end));
      }
      expect(digest.close(), whole);
    });

    test('hashes a file chunk by chunk', () async {
      final dir = await Directory.systemTemp.createTemp('nagigram-sha256-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final file = File('${dir.path}${Platform.pathSeparator}sample.bin');
      final data = List<int>.generate(80000, (i) => (i * 7) % 256);
      file.writeAsBytesSync(data);
      expect(await sha256File(file), sha256Hex(data));
    });
  });
}