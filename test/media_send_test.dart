import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/media_send.dart';

void main() {
  test('attachment actions map to dedicated TDLib media kinds', () {
    expect(localMediaKindFromAction('photo'), LocalMediaKind.photo);
    expect(localMediaKindFromAction('video'), LocalMediaKind.video);
    expect(localMediaKindFromAction('audio'), LocalMediaKind.audio);
    expect(localMediaKindFromAction('file'), LocalMediaKind.file);
    expect(localMediaKindLabel(LocalMediaKind.video), '视频');
    expect(localMediaKindLabel(LocalMediaKind.audio), '音频');
    expect(pickerKindForMedia(LocalMediaKind.photo), 'image');
    expect(pickerKindForMedia(LocalMediaKind.video), 'video');
    expect(pickerKindForMedia(LocalMediaKind.audio), 'audio');
    expect(pickerKindForMedia(LocalMediaKind.file), 'file');
  });

  test('video input uses inputMessageVideo and keeps caption', () {
    final content = localMediaInputContent(
      kind: LocalMediaKind.video,
      localFile: {'@type': 'inputFileLocal', 'path': '/tmp/clip.mp4'},
      fileName: 'clip.mp4',
      caption: ' 海边日落 ',
    );
    expect(content['@type'], 'inputMessageVideo');
    final video = content['video'] as Map<String, dynamic>;
    expect(video['@type'], 'inputVideo');
    expect(video['video'], {
      '@type': 'inputFileLocal',
      'path': '/tmp/clip.mp4',
    });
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
}
