import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:telegram_client/core/web_page_translator.dart';

void main() {
  test('normalizeWebUrl 补齐 https 并拒绝非网页协议', () {
    expect(normalizeWebUrl('example.com/a'), 'https://example.com/a');
    expect(normalizeWebUrl(' http://example.com '), 'http://example.com');
    expect(() => normalizeWebUrl(''), throwsA(isA<WebPageException>()));
    expect(
      () => normalizeWebUrl('ftp://example.com/a'),
      throwsA(isA<WebPageException>()),
    );
  });

  test('parseWebArticle 提取文章正文、标题与站点名并解码实体', () {
    const html = '''
<!doctype html>
<html><head>
<title>示例 &amp; 文章</title>
<meta property="og:site_name" content="示例站点">
<style>.x{color:red}</style>
<script>window.bad = "</p>";</script>
</head><body>
<nav>导航菜单</nav>
<article>
  <h1>文章标题</h1>
  <p>第一段正文 &amp; 引号 &quot;测试&quot;。</p>
  <p>第二段正文&#39;继续&#x4E2D;&#25991;。</p>
  <ul><li>列表项一</li><li>列表项二</li></ul>
</article>
<footer>页脚版权</footer>
</body></html>
''';
    final article = parseWebArticle(html, url: 'https://example.com/post');
    expect(article.title, '示例 & 文章');
    expect(article.siteName, '示例站点');
    expect(article.text, contains('第一段正文 & 引号 "测试"。'));
    expect(article.text, contains("第二段正文'继续中文。"));
    expect(article.text, contains('列表项一'));
    expect(article.text, isNot(contains('导航菜单')));
    expect(article.text, isNot(contains('页脚版权')));
    expect(article.text, isNot(contains('window.bad')));
  });

  test('parseWebArticle 无 article 时回退 body 并保留段落', () {
    const html = '''
<html><head><title>只有 body</title></head>
<body><div>第一段</div><div>第二段<br>换行</div></body></html>
''';
    final article = parseWebArticle(html, url: 'https://example.com');
    expect(article.title, '只有 body');
    expect(article.siteName, 'example.com');
    expect(article.text, '第一段\n\n第二段\n\n换行');
  });

  test('limitArticleText 按长度截断并带省略号', () {
    final long = List.generate(80, (i) => '第 $i 段内容。').join('\n');
    final result = limitArticleText(long, 300);
    expect(result.truncated, isTrue);
    expect(result.text.endsWith('…'), isTrue);
    expect(result.text.length, lessThanOrEqualTo(301));
    final short = limitArticleText('短文本', 300);
    expect(short.truncated, isFalse);
    expect(short.text, '短文本');
  });

  test('fetchWebArticle 读取本地 UTF-8 网页并识别错误状态码', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      if (request.uri.path == '/ok') {
        request.response.headers.contentType = ContentType(
          'text',
          'html',
          charset: 'utf-8',
        );
        request.response.add(
          utf8.encode('''
<html><head><title>本地网页</title></head>
<body><article><p>这是从本地服务器读取的中文正文，用于验证抓取与解析流程。</p>
<p>第二段内容带有 &amp; 实体。</p></article></body></html>
'''),
        );
      } else {
        request.response.statusCode = HttpStatus.notFound;
      }
      await request.response.close();
    });
    try {
      final article = await fetchWebArticle(
        'http://127.0.0.1:${server.port}/ok',
      );
      expect(article.title, '本地网页');
      expect(article.text, contains('中文正文'));
      expect(article.text, contains('第二段内容带有 & 实体'));
      await expectLater(
        fetchWebArticle('http://127.0.0.1:${server.port}/missing'),
        throwsA(
          isA<WebPageException>().having(
            (e) => e.message,
            'message',
            contains('404'),
          ),
        ),
      );
    } finally {
      await server.close(force: true);
    }
  });
}
