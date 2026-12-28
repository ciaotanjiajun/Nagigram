import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/media_send.dart';
import 'package:telegram_client/core/models.dart';

void main() {
  test('attachment actions map to dedicated TDLib media kinds', () {
    expect(localMediaKindFromAction('photo'), LocalMediaKind.photo);
    expect(localMediaKindFromAction('video'), LocalMediaKind.video);
    expect(localMediaKindFromAction('voice'), LocalMediaKind.voice);
    expect(localMediaKindFromAction('audio'), LocalMediaKind.audio);
    expect(localMediaKindFromAction('file'), LocalMediaKind.file);
    expect(localMediaKindLabel(LocalMediaKind.video), '视频');
    expect(localMediaKindLabel(LocalMediaKind.voice), '语音');
    expect(localMediaKindLabel(LocalMediaKind.audio), '音频');
    expect(pickerKindForMedia(LocalMediaKind.photo), 'image');
    expect(pickerKindForMedia(LocalMediaKind.video), 'video');
    expect(pickerKindForMedia(LocalMediaKind.voice), 'audio');
    expect(pickerKindForMedia(LocalMediaKind.audio), 'audio');
    expect(pickerKindForMedia(LocalMediaKind.file), 'file');
  });

  test('video input uses inputMessageVideo and keeps caption', () {
    final content = localMediaInputContent(
      kind: LocalMediaKind.video,
      localFile: {'@type': 'inputFileLocal', 'path': '/tmp/clip.mp4'},
      fileName: 'clip.mp4',
      caption: ' 海边日落 ',
      durationSeconds: 15,
      width: 1920,
      height: 1080,
    );
    expect(content['@type'], 'inputMessageVideo');
    final video = content['video'] as Map<String, dynamic>;
    expect(video['@type'], 'inputVideo');
    expect(video['video'], {
      '@type': 'inputFileLocal',
      'path': '/tmp/clip.mp4',
    });
    expect(video['duration'], 15);
    expect(video['width'], 1920);
    expect(video['height'], 1080);
    expect(video['supports_streaming'], isTrue);
    final caption = content['caption'] as Map<String, dynamic>;
    expect(caption['text'], '海边日落');
  });

  test('audio input uses inputMessageAudio with file title', () {
    final content = localMediaInputContent(
      kind: LocalMediaKind.audio,
      localFile: {'@type': 'inputFileLocal', 'path': r'C:\music\夜曲.flac'},
      fileName: r'C:\music\夜曲.flac',
      caption: '',
    );
    expect(content['@type'], 'inputMessageAudio');
    final audio = content['audio'] as Map<String, dynamic>;
    expect(audio['@type'], 'inputAudio');
    expect(audio['audio'], {
      '@type': 'inputFileLocal',
      'path': r'C:\music\夜曲.flac',
    });
    expect(audio['title'], '夜曲');
    expect(audio['performer'], '');
    expect((content['caption'] as Map)['text'], '');
  });

  test('voice input uses inputMessageVoiceNote with duration and caption', () {
    final content = localMediaInputContent(
      kind: LocalMediaKind.voice,
      localFile: {'@type': 'inputFileLocal', 'path': '/tmp/voice.m4a'},
      fileName: 'voice.m4a',
      caption: '  录音说明 ',
      durationSeconds: 7,
    );
    expect(content['@type'], 'inputMessageVoiceNote');
    final note = content['voice_note'] as Map<String, dynamic>;
    expect(note['@type'], 'inputVoiceNote');
    expect(note['voice_note'], {
      '@type': 'inputFileLocal',
      'path': '/tmp/voice.m4a',
    });
    expect(note['duration'], 7);
    expect(note['waveform'], '');
    expect((content['caption'] as Map)['text'], '录音说明');
    expect(content['self_destruct_type'], isNull);

    final fallback = localMediaInputContent(
      kind: LocalMediaKind.voice,
      localFile: {'@type': 'inputFileLocal', 'path': '/tmp/voice.m4a'},
    );
    expect((fallback['voice_note'] as Map)['duration'], 1);
  });

  test('photo and file keep existing TDLib payload types', () {
    final photo = localMediaInputContent(
      kind: LocalMediaKind.photo,
      localFile: {'@type': 'inputFileLocal', 'path': '/tmp/a.png'},
    );
    expect(photo['@type'], 'inputMessagePhoto');
    expect((photo['photo'] as Map)['@type'], 'inputPhoto');

    final file = localMediaInputContent(
      kind: LocalMediaKind.file,
      localFile: {'@type': 'inputFileLocal', 'path': '/tmp/a.zip'},
      fileName: 'a.zip',
      caption: '压缩包',
    );
    expect(file['@type'], 'inputMessageDocument');
    expect((file['document'] as Map)['@type'], 'inputDocument');
    expect(((file['caption'] as Map)['text']), '压缩包');
  });

  test('mediaTitleFromFileName strips directories and extension', () {
    expect(mediaTitleFromFileName('demo.mp3'), 'demo');
    expect(mediaTitleFromFileName(r'C:\music\demo.mp3'), 'demo');
    expect(mediaTitleFromFileName('noext'), 'noext');
    expect(mediaTitleFromFileName('.hidden'), '.hidden');
  });

  test('messageVoiceNote content update fills duration and local path', () {
    final message = TgMessage.fromRaw({
      'id': 905,
      'chat_id': 12,
      'is_outgoing': true,
      'date': 1767000000,
      'content': {
        '@type': 'messageVoiceNote',
        'voice_note': {
          'duration': 0,
          'waveform': '',
          'voice': {
            'id': 9,
            'size': 0,
            'local': {'path': '', 'is_downloading_completed': false},
          },
        },
        'caption': {'text': '', 'entities': []},
      },
    });
    expect(message.isVoice, isTrue);
    expect(message.voiceDuration, 0);
    message.updateFromContent({
      '@type': 'messageVoiceNote',
      'voice_note': {
        'duration': 12,
        'waveform': '',
        'voice': {
          'id': 9,
          'size': 4096,
          'local': {'path': '/tmp/voice.m4a', 'is_downloading_completed': true},
        },
      },
      'caption': {'text': '', 'entities': []},
    });
    expect(message.voiceDuration, 12);
    expect(message.voiceSize, 4096);
    expect(message.voicePath, '/tmp/voice.m4a');
  });

  test('messageVideo content update fills duration and metadata', () {
    final message = TgMessage.fromRaw({
      'id': 901,
      'chat_id': 12,
      'is_outgoing': true,
      'date': 1767000000,
      'content': {
        '@type': 'messageVideo',
        'video': {
          'duration': 0,
          'width': 0,
          'height': 0,
          'file_name': 'clip.mp4',
          'video': {
            'id': 7,
            'size': 1024,
            'local': {
              'path': '/tmp/clip.mp4',
              'is_downloading_completed': true,
            },
          },
        },
        'caption': {'text': '', 'entities': []},
      },
    });
    expect(message.videoDuration, 0);
    message.updateFromContent({
      '@type': 'messageVideo',
      'video': {
        'duration': 18,
        'width': 1280,
        'height': 720,
        'file_name': 'clip.mp4',
        'video': {
          'id': 7,
          'size': 2048,
          'local': {'path': '/tmp/clip.mp4', 'is_downloading_completed': true},
        },
      },
      'caption': {'text': '', 'entities': []},
    });
    expect(message.videoDuration, 18);
    expect(message.videoSize, 2048);
    expect(message.videoName, 'clip.mp4');
    expect(message.videoPath, '/tmp/clip.mp4');
  });
}
