import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/models.dart';

Map<String, dynamic> _voiceContent({Map<String, dynamic>? recognition}) => {
  '@type': 'messageVoiceNote',
  'voice_note': {
    'duration': 5,
    'voice': {
      'id': 123,
      'size': 2048,
      'local': {'is_downloading_completed': false, 'path': ''},
    },
    if (recognition != null) 'speech_recognition_result': recognition,
  },
  'caption': {'text': ''},
};

void main() {
  test('fromRaw 解析语音转写 pending 与文本结果', () {
    final pending = TgMessage.fromRaw({
      'id': 1,
      'chat_id': 2,
      'is_outgoing': false,
      'date': 100,
      'content': _voiceContent(
        recognition: {
          '@type': 'speechRecognitionResultPending',
          'partial_text': '你好',
        },
      ),
    });
    expect(pending.isVoice, isTrue);
    expect(pending.speechRecognitionPending, isTrue);
    expect(pending.speechRecognitionText, '你好');

    final done = TgMessage.fromRaw({
      'id': 3,
      'chat_id': 2,
      'is_outgoing': false,
      'date': 100,
      'content': _voiceContent(
        recognition: {
          '@type': 'speechRecognitionResultText',
          'text': '你好，这是语音转文字。',
        },
      ),
    });
    expect(done.speechRecognitionPending, isFalse);
    expect(done.speechRecognitionText, '你好，这是语音转文字。');
  });

  test('updateFromContent 更新识别结果与错误', () {
    final m = TgMessage(
      id: 1,
      chatId: 2,
      isOutgoing: false,
      date: 100,
      text: '[语音]',
      isVoice: true,
      voiceFileId: 123,
      voiceDuration: 5,
      voiceSize: 2048,
    );
    m.updateFromContent(
      _voiceContent(
        recognition: {'@type': 'speechRecognitionResultText', 'text': '更新后的内容'},
      ),
    );
    expect(m.speechRecognitionText, '更新后的内容');
    expect(m.speechRecognitionPending, isFalse);

    m.updateFromContent(
      _voiceContent(
        recognition: {
          '@type': 'speechRecognitionResultError',
          'error': {'code': 400, 'message': 'MSG_VOICE_TOO_LONG'},
        },
      ),
    );
    expect(m.speechRecognitionPending, isFalse);
    expect(m.speechRecognitionError, contains('过长'));
  });
}
