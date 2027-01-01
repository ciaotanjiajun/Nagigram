import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/local_file_picker.dart';
import 'package:telegram_client/core/models.dart';
import 'package:telegram_client/core/td_account.dart';
import 'package:telegram_client/ui/chat_view.dart';
import 'package:telegram_client/ui/chats_page.dart';
import 'package:telegram_client/ui/forward_picker.dart';

void main() {
  group('消息操作菜单位置', () {
    test('长按靠近右下角时向上展开并留在屏幕内', () {
      final rect = placeMessageMenu(
        overlaySize: const Size(400, 800),
        anchor: const Offset(390, 780),
        itemCount: 6,
      );
      expect(rect.left, 400 - 8 - messageMenuWidth);
      expect(rect.left + messageMenuWidth, lessThanOrEqualTo(392));
      expect(rect.top, greaterThanOrEqualTo(8));
      expect(rect.top + messageMenuHeight(6), lessThanOrEqualTo(792));
      expect(rect.top + messageMenuHeight(6), lessThan(780));
    });

    test('长按靠近左上角时向下展开并水平居中夹紧', () {
      final rect = placeMessageMenu(
        overlaySize: const Size(400, 800),
        anchor: const Offset(12, 20),
        itemCount: 5,
      );
      expect(rect.left, 8);
      expect(rect.top, 34);
    });

    test('点省略号按钮时右对齐按钮并优先放在上方', () {
      final rect = placeMessageMenu(
        overlaySize: const Size(400, 800),
        anchorRect: const Rect.fromLTWH(340, 600, 32, 32),
        itemCount: 6,
      );
      expect(rect.left, 372 - messageMenuWidth);
      expect(rect.top, 600 - messageMenuHeight(6) - messageMenuGap);
    });

    test('鼠标右键菜单以指针为左上角展开', () {
      final rect = placeMessageMenu(
        overlaySize: const Size(800, 600),
        anchor: const Offset(200, 160),
        itemCount: 5,
        alignToPointer: true,
      );
      expect(rect.left, 200);
      expect(rect.top, 160);
    });

    test('鼠标右键靠近右下角时翻到指针左上方并留在屏幕内', () {
      final rect = placeMessageMenu(
        overlaySize: const Size(400, 400),
        anchor: const Offset(390, 390),
        itemCount: 5,
        alignToPointer: true,
      );
      expect(rect.left, 390 - messageMenuWidth);
      expect(rect.top, 390 - messageMenuHeight(5));
      expect(rect.left + messageMenuWidth, lessThanOrEqualTo(392));
      expect(rect.top + messageMenuHeight(5), lessThanOrEqualTo(392));
    });
  });

  group('本地文件选择辅助', () {
    test('从路径提取文件名并识别 MIME', () {
      expect(fileNameFromPath(r'C:\Users\A\Pictures\猫猫.JPG'), '猫猫.JPG');
      expect(fileNameFromPath('/home/a/文档/说明.pdf'), '说明.pdf');
      expect(mimeTypeForName('猫猫.JPG'), 'image/jpeg');
      expect(mimeTypeForName('说明.pdf'), 'application/pdf');
      expect(looksLikeImageName('猫猫.webp'), isTrue);
      expect(looksLikeImageName('说明.zip'), isFalse);
    });
  });

  group('转发目标搜索', () {
    const targets = [
      ForwardTarget(
        id: 42,
        title: '收藏夹',
        typeLabel: '已保存的消息',
        photoPath: '',
        lastDate: 0,
        isSaved: true,
      ),
      ForwardTarget(
        id: -1001,
        title: 'Alice',
        typeLabel: '私聊',
        photoPath: '',
        lastDate: 300,
      ),
      ForwardTarget(
        id: -1002,
        title: 'Rust 中文社区',
        typeLabel: '群组',
        photoPath: '',
        lastDate: 200,
      ),
    ];

    test('空查询保留全部目标且收藏夹排第一', () {
      expect(filterForwardTargets(targets, '  ').map((t) => t.id), [
        42,
        -1001,
        -1002,
      ]);
    });

    test('按名称与类型筛选，收藏夹支持收藏与 saved 关键词', () {
      expect(filterForwardTargets(targets, 'alice').single.id, -1001);
      expect(filterForwardTargets(targets, '群组').single.id, -1002);
      expect(filterForwardTargets(targets, '收藏').single.id, 42);
      expect(filterForwardTargets(targets, 'saved messages').single.id, 42);
      expect(filterForwardTargets(targets, '不存在'), isEmpty);
    });
  });

  group('联系人手机号归一化与校验', () {
    test('保留 + 前缀并清理空格与连字符', () {
      expect(normalizeContactPhone('+86 138-0000-0000'), '+8613800000000');
      expect(normalizeContactPhone('0086 138 0000 0000'), '+8613800000000');
      expect(normalizeContactPhone('13800000000'), '13800000000');
      expect(normalizeContactPhone('abc'), '');
    });

    test('校验国家代码长度范围', () {
      expect(isValidContactPhone('+86 138 0000 0000'), isTrue);
      expect(isValidContactPhone('12345'), isFalse);
      expect(isValidContactPhone('+1234567890123456'), isFalse);
    });
  });

  group('Timeline 已读位置', () {
    TimelinePost post(int chatId, int messageId, int date) => TimelinePost(
      chatId: chatId,
      chatTitle: '频道 $chatId',
      message: TgMessage(
        id: messageId,
        chatId: chatId,
        isOutgoing: false,
        date: date,
        text: '帖子 $messageId',
      ),
    );

    test('读写格式往返并忽略无效项', () {
      expect(
        encodeTimelineReadPositions({-1002: 88, -1001: 12, -1003: 0}),
        '-1002:88,-1001:12',
      );
      expect(decodeTimelineReadPositions('-1001:12,-1002:88,bad,5:'), {
        -1001: 12,
        -1002: 88,
      });
      expect(decodeTimelineReadPositions(''), isEmpty);
    });

    test('按频道消息 id 判断未读并定位上次看到这里', () {
      final read = {-1001: 103};
      final posts = [
        post(-1001, 105, 500),
        post(-1001, 104, 400),
        post(-1001, 103, 300),
        post(-1001, 102, 200),
      ];
      expect(timelinePostIsUnread(posts[0], read), isTrue);
      expect(timelinePostIsUnread(posts[2], read), isFalse);
      expect(timelineReadDividerIndex(posts, read), 2);
      expect(timelineReadDividerIndex(posts, {-1001: 105}), isNull);
    });
  });

  group('聊天页连接状态不挤占布局', () {
    Future<double> pumpHeader(WidgetTester tester, String state) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 360,
              child: ChatsListHeader(
                connectionState: state,
                onQuickMenu: (_) {},
              ),
            ),
          ),
        ),
      );
      return tester.getSize(find.byType(ChatsListHeader)).height;
    }

    testWidgets('连接中 · 等待网络与已连接标题行高度一致', (tester) async {
      final readyHeight = await pumpHeader(tester, 'connectionStateReady');
      final connectingHeight = await pumpHeader(
        tester,
        'connectionStateConnecting',
      );
      expect(connectingHeight, readyHeight);
      expect(
        find.byKey(const ValueKey('connection-status-pill')),
        findsOneWidget,
      );
      expect(find.text('连接中'), findsOneWidget);

      final waitingHeight = await pumpHeader(
        tester,
        'connectionStateWaitingForNetwork',
      );
      expect(waitingHeight, readyHeight);
      expect(find.text('等待网络'), findsOneWidget);
    });

    testWidgets('状态胶囊不占走标题行尾部空间，加号靠右', (tester) async {
      await pumpHeader(tester, 'connectionStateConnecting');
      final header = tester.getRect(find.byType(ChatsListHeader));
      final button = tester.getRect(find.byType(IconButton));
      expect(header.width, 360);
      expect(button.right, closeTo(360 - 16, 0.01));
      final title = tester.getRect(find.text('聊天'));
      expect(title.left, 24);
      expect(title.top, 22);
      final pill = tester.getRect(
        find.byKey(const ValueKey('connection-status-pill')),
      );
      expect(button.left - pill.right, lessThanOrEqualTo(4));
    });

    testWidgets('已连接与同步中不显示状态胶囊', (tester) async {
      await pumpHeader(tester, 'connectionStateReady');
      expect(
        find.byKey(const ValueKey('connection-status-pill')),
        findsNothing,
      );
      await pumpHeader(tester, 'connectionStateUpdating');
      expect(
        find.byKey(const ValueKey('connection-status-pill')),
        findsNothing,
      );
    });

    testWidgets('一键已读按钮有未读时可点击，无未读时禁用', (tester) async {
      var taps = 0;
      Widget buildHeader({required bool hasUnread}) => MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 360,
            child: ChatsListHeader(
              connectionState: 'connectionStateReady',
              onQuickMenu: (_) {},
              onMarkAllRead: () => taps++,
              hasUnread: hasUnread,
            ),
          ),
        ),
      );
      await tester.pumpWidget(buildHeader(hasUnread: true));
      await tester.tap(find.byKey(const ValueKey('mark-all-read')));
      expect(taps, 1);

      await tester.pumpWidget(buildHeader(hasUnread: false));
      final button = tester.widget<IconButton>(
        find.byKey(const ValueKey('mark-all-read')),
      );
      expect(button.onPressed, isNull);
    });
  });

  group('机器人回调提示过滤', () {
    test('忽略正在更新等临时进度提示', () {
      expect(shouldShowCallbackAnswerToast('正在更新…'), isFalse);
      expect(shouldShowCallbackAnswerToast('正在更新...'), isFalse);
      expect(shouldShowCallbackAnswerToast('正在加载...'), isFalse);
      expect(shouldShowCallbackAnswerToast('正在更新'), isFalse);
    });

    test('保留有意义的回调提示', () {
      expect(shouldShowCallbackAnswerToast('已复制'), isTrue);
      expect(shouldShowCallbackAnswerToast('没有更多了'), isTrue);
      expect(shouldShowCallbackAnswerToast('正在维护，请稍后再试'), isTrue);
      expect(shouldShowCallbackAnswerToast('   '), isFalse);
    });
  });

  group('会话加入状态与发言权限', () {
    test('未加入频道解析为可显示加入入口且不可发言', () {
      final chat = TgChat.fromRaw({
        '@type': 'chat',
        'id': -1001234567890,
        'title': '公开频道',
        'type': {
          '@type': 'chatTypeSupergroup',
          'supergroup_id': 1234567890,
          'is_channel': true,
        },
        'is_member': false,
        'can_post': false,
      });
      expect(chat.isChannel, isTrue);
      expect(chat.isMember, isFalse);
      expect(chat.canPost, isFalse);
    });

    test('已加入广播频道只能阅读，群组普通成员可以发言', () {
      final channel = TgChat.fromRaw({
        '@type': 'chat',
        'id': -1001234567891,
        'title': '广播频道',
        'type': {
          '@type': 'chatTypeSupergroup',
          'supergroup_id': 1234567891,
          'is_channel': true,
        },
        'is_member': true,
        'can_post': false,
      });
      final group = TgChat.fromRaw({
        '@type': 'chat',
        'id': -1001234567892,
        'title': '讨论群',
        'type': {
          '@type': 'chatTypeSupergroup',
          'supergroup_id': 1234567892,
          'is_channel': false,
        },
        'is_member': true,
        'can_post': true,
      });
      expect(channel.isChannel, isTrue);
      expect(channel.isMember, isTrue);
      expect(channel.canPost, isFalse);
      expect(group.isGroup, isTrue);
      expect(group.isMember, isTrue);
      expect(group.canPost, isTrue);
    });
  });
}
