import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/models.dart';

void main() {
  group('TgMessage 音频消息', () {
    test('解析 messageAudio 的标题、歌手、时长与本地路径', () {
      final m = TgMessage.fromRaw({
        'id': 31,
        'chat_id': 7,
        'is_outgoing': false,
        'date': 1700000500,
        'content': {
          '@type': 'messageAudio',
          'caption': {'@type': 'formattedText', 'text': '', 'entities': []},
          'audio': {
            '@type': 'audio',
            'duration': 186,
            'title': '云端漫步',
            'performer': 'Nagigram Demo',
            'file_name': 'cloud-walk.mp3',
            'audio': {
              'id': 501,
              'size': 4325376,
              'local': {
                'is_downloading_completed': true,
                'path': r'C:\data\cloud-walk.mp3',
              },
            },
          },
        },
      });
      expect(m.isAudio, isTrue);
      expect(m.audioFileId, 501);
      expect(m.audioTitle, '云端漫步');
      expect(m.audioPerformer, 'Nagigram Demo');
      expect(m.audioFileName, 'cloud-walk.mp3');
      expect(m.audioDuration, 186);
      expect(m.audioSize, 4325376);
      expect(m.audioPath, r'C:\data\cloud-walk.mp3');
      expect(m.audioLabel, '云端漫步');
      expect(m.audioSubtitle, 'Nagigram Demo');
      expect(m.translatableText, isEmpty);
      expect(m.actionPreview, '[音频] 云端漫步');
      expect(m.canEditText, isFalse);
    });

    test('缺少标题时回退文件名与占位标题', () {
      TgMessage parse({String title = '', String fileName = ''}) =>
          TgMessage.fromRaw({
            'id': 32,
            'chat_id': 7,
            'is_outgoing': false,
            'date': 1700000600,
            'content': {
              '@type': 'messageAudio',
              'audio': {
                '@type': 'audio',
                'duration': 60,
                'title': title,
                'performer': '',
                'file_name': fileName,
                'audio': {'id': 502, 'size': 1024},
              },
            },
          });

      final named = parse(fileName: 'night-flight.mp3');
      expect(named.audioLabel, 'night-flight.mp3');
      expect(named.audioSubtitle, isEmpty);

      final unnamed = parse();
      expect(unnamed.audioLabel, '未命名音频');
      expect(unnamed.audioSubtitle, isEmpty);
    });

    test('没有音频文件信息时不伪装成音频消息', () {
      final m = TgMessage.fromRaw({
        'id': 33,
        'chat_id': 7,
        'is_outgoing': false,
        'date': 1700000700,
        'content': {
          '@type': 'messageAudio',
          'audio': {
            '@type': 'audio',
            'duration': 60,
            'title': '无效音频',
            'audio': {'id': 0, 'size': 0},
          },
        },
      });
      expect(m.isAudio, isFalse);
      expect(m.audioLabel, '无效音频');
      expect(m.text, '[音频]');
    });
  });
}
