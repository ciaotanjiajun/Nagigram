import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/storage_stats.dart';

void main() {
  test('mediaStorageStatsFromTd aggregates every chat by file type', () {
    final stats = mediaStorageStatsFromTd({
      '@type': 'storageStatistics',
      'size': 1500,
      'count': 6,
      'by_chat': [
        {
          'chat_id': 1,
          'by_file_type': [
            {
              'file_type': {'@type': 'fileTypeVideo'},
              'size': 500,
              'count': 1,
            },
            {
              'file_type': {'@type': 'fileTypeVideoNote'},
              'size': 100,
              'count': 1,
            },
            {
              'file_type': {'@type': 'fileTypePhoto'},
              'size': 300,
              'count': 1,
            },
          ],
        },
        {
          'chat_id': 0,
          'by_file_type': [
            {
              'file_type': {'@type': 'fileTypeDocument'},
              'size': 400,
              'count': 1,
            },
            {
              'file_type': {'@type': 'fileTypeVoiceNote'},
              'size': 120,
              'count': 1,
            },
            {
              'file_type': {'@type': 'fileTypeAudio'},
              'size': 80,
              'count': 1,
            },
          ],
        },
      ],
    });
    expect(stats.videoBytes, 600);
    expect(stats.docBytes, 400);
    expect(stats.voiceBytes, 120);
    expect(stats.audioBytes, 80);
    expect(stats.imageBytes, 300);
  });

  test('topLevelDirName keeps first path segment under root', () {
    expect(
      topLevelDirName('/data/user/0/app/files', '/data/user/0/app/files/td'),
      'td',
    );
    expect(
      topLevelDirName(r'C:\Nagigram\data\\', r'C:\Nagigram\data\accounts\1'),
      'accounts',
    );
    expect(topLevelDirName('/root', '/root'), '其它文件');
  });
}