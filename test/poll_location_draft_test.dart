import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/local_cache.dart';
import 'package:telegram_client/core/models.dart';

Map<String, dynamic> _formatted(String text) => <String, dynamic>{
  '@type': 'formattedText',
  'text': text,
  'entities': <dynamic>[],
};

Map<String, dynamic> _pollContent({
  bool closed = false,
  int firstVotes = 3,
  int firstPercent = 60,
  bool firstChosen = true,
  bool secondChosen = false,
}) {
  return <String, dynamic>{
    '@type': 'messagePoll',
    'question': _formatted('午饭吃什么？'),
    'options': [
      {
        'text': _formatted('面'),
        'option': 'b3B0MQ==',
        'voter_count': firstVotes,
        'vote_percentage': firstPercent,
        'is_chosen': firstChosen,
        'is_correct': false,
      },
      {
        'text': _formatted('饭'),
        'option': 'b3B0Mg==',
        'voter_count': 2,
        'vote_percentage': 40,
        'is_chosen': secondChosen,
        'is_correct': true,
      },
    ],
    'total_voter_count': 5,
    'is_closed': closed,
    'is_anonymous': true,
    'type': {
      '@type': 'pollTypeQuiz',
      'correct_option_id': 1,
      'explanation': _formatted('这是解析'),
    },
  };
}

Map<String, dynamic> _rawMessage({
  required String type,
  required Map<String, dynamic> content,
}) {
  return <String, dynamic>{
    '@type': 'message',
    'id': 42,
    'chat_id': 100,
    'date': 1700000000,
    'is_outgoing': true,
    'content': {'@type': type, ...content},
  };
}

void main() {
  group('投票与测验模型', () {
    test('从 messagePoll 解析选项、票数与测验信息', () {
      final msg = TgMessage.fromRaw(
        _rawMessage(type: 'messagePoll', content: _pollContent()),
      );
      final poll = msg.poll;
      expect(msg.isPoll, isTrue);
      expect(poll, isNotNull);
      expect(poll!.question, '午饭吃什么？');
      expect(poll.options.length, 2);
      expect(poll.options[0].optionValue, 'b3B0MQ==');
      expect(poll.options[0].voterCount, 3);
      expect(poll.options[0].votePercentage, 60);
      expect(poll.options[0].isChosen, isTrue);
      expect(poll.options[1].isCorrect, isTrue);
      expect(poll.totalVoterCount, 5);
      expect(poll.isQuiz, isTrue);
      expect(poll.isClosed, isFalse);
      expect(poll.isAnonymous, isTrue);
      expect(poll.allowsMultipleAnswers, isFalse);
      expect(poll.correctOptionId, 1);
      expect(poll.explanation, '这是解析');
      expect(poll.chosenOptionValues, ['b3B0MQ==']);
    });

    test('updateFromContent 刷新投票结果与关闭状态', () {
      final msg = TgMessage.fromRaw(
        _rawMessage(type: 'messagePoll', content: _pollContent()),
      );
      msg.updateFromContent(<String, dynamic>{
        '@type': 'messagePoll',
        ..._pollContent(
          closed: true,
          firstVotes: 4,
          firstPercent: 50,
          firstChosen: false,
          secondChosen: true,
        ),
      });
      expect(msg.poll!.isClosed, isTrue);
      expect(msg.poll!.options[0].voterCount, 4);
      expect(msg.poll!.options[1].isChosen, isTrue);
      expect(msg.poll!.chosenOptionValues, ['b3B0Mg==']);
    });

    test('多选投票允许复选并显示已选选项', () {
      final content = _pollContent();
      content['type'] = {
        '@type': 'pollTypeRegular',
        'allow_multiple_answers': true,
      };
      content['options'] = [
        {
          'text': _formatted('A'),
          'option': 'QQ==',
          'voter_count': 1,
          'vote_percentage': 50,
          'is_chosen': true,
          'is_correct': false,
        },
        {
          'text': _formatted('B'),
          'option': 'Qg==',
          'voter_count': 1,
          'vote_percentage': 50,
          'is_chosen': true,
          'is_correct': false,
        },
      ];
      final msg = TgMessage.fromRaw(
        _rawMessage(type: 'messagePoll', content: content),
      );
      expect(msg.poll!.allowsMultipleAnswers, isTrue);
      expect(msg.poll!.isQuiz, isFalse);
      expect(msg.poll!.chosenOptionValues, ['QQ==', 'Qg==']);
    });
  });

  group('位置与地点消息', () {
    test('解析 messageLocation 坐标', () {
      final msg = TgMessage.fromRaw(
        _rawMessage(
          type: 'messageLocation',
          content: {
            'location': {'latitude': 39.9042, 'longitude': 116.4074},
          },
        ),
      );
      expect(msg.isAnyLocation, isTrue);
      expect(msg.isLocation, isTrue);
      expect(msg.isVenue, isFalse);
      expect(msg.latitude, closeTo(39.9042, 1e-6));
      expect(msg.longitude, closeTo(116.4074, 1e-6));
      expect(msg.actionPreview, '[位置]');
    });

    test('解析 messageVenue 名称、地址与坐标', () {
      final msg = TgMessage.fromRaw(
        _rawMessage(
          type: 'messageVenue',
          content: {
            'venue': {
              'title': '故宫博物院',
              'address': '北京市东城区景山前街4号',
              'provider': 'foursquare',
              'id': 'venue-1',
              'type': 'attraction',
              'location': {'latitude': 39.9163, 'longitude': 116.3972},
            },
          },
        ),
      );
      expect(msg.isVenue, isTrue);
      expect(msg.isLocation, isFalse);
      expect(msg.venueTitle, '故宫博物院');
      expect(msg.venueAddress, '北京市东城区景山前街4号');
      expect(msg.latitude, closeTo(39.9163, 1e-6));
      expect(msg.longitude, closeTo(116.3972, 1e-6));
      expect(msg.actionPreview, '[地点] 故宫博物院');
    });
  });

  group('草稿本地缓存', () {
    test('写入、读取、过滤空白并随缓存清理', () async {
      final dir = Directory.systemTemp.createTempSync('nagigram_drafts_test_');
      addTearDown(() {
        try {
          dir.deleteSync(recursive: true);
        } catch (_) {}
      });
      final store = LocalCacheStore(dir.path);
      expect(store.readDraftsSync(), isEmpty);

      store.writeDrafts({10: '第一行\n第二行', 20: '   ', 0: '无效会话', 30: '另一个草稿'});
      await store.flush();

      final raw = jsonDecode(File(store.draftsPath).readAsStringSync());
      expect(raw['v'], 1);
      expect((raw['drafts'] as Map).keys.toSet(), {'10', '30'});

      final restored = store.readDraftsSync();
      expect(restored[10], '第一行\n第二行');
      expect(restored[30], '另一个草稿');
      expect(restored.containsKey(20), isFalse);
      expect(restored.containsKey(0), isFalse);

      await store.clear();
      expect(File(store.draftsPath).existsSync(), isFalse);
      expect(store.readDraftsSync(), isEmpty);
    });

    test('损坏的草稿文件不会导致崩溃', () {
      final dir = Directory.systemTemp.createTempSync('nagigram_drafts_bad_');
      addTearDown(() {
        try {
          dir.deleteSync(recursive: true);
        } catch (_) {}
      });
      final store = LocalCacheStore(dir.path);
      File(store.draftsPath).writeAsStringSync('not json');
      expect(store.readDraftsSync(), isEmpty);
    });
  });
}
