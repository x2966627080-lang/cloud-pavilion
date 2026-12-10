import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:cloudpavilion/txt/EdgeTts.dart';

void main() {
  test('自定义朗读服务：模板占位符替换 + 取回音频', () async {
    // flutter_test 默认把 HttpClient 换成永远返回 400 的假实现
    HttpOverrides.global = null;

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    String? seenUri;
    final audio = <int>[0x49, 0x44, 0x33, 0x04, 0x00]; // "ID3" 开头
    server.listen((req) async {
      seenUri = req.uri.toString();
      req.response.statusCode = 200;
      req.response.add(audio);
      await req.response.close();
    });

    EdgeTts.customUrl =
        'http://127.0.0.1:${server.port}/api/tts?text={text}&voice={voice}&rate={rate}&speed={speed}';
    addTearDown(() async {
      EdgeTts.customUrl = '';
      await server.close(force: true);
    });

    final bytes = await EdgeTts.synthesize('你好 世界', speed: 1.2);
    expect(bytes, audio);

    expect(seenUri, isNotNull);
    final u = Uri.parse(seenUri!);
    expect(u.path, '/api/tts');
    expect(u.queryParameters['text'], '你好 世界');
    expect(u.queryParameters['voice'], 'zh-CN-XiaoxiaoNeural');
    // speed 1.2 → +20%
    expect(u.queryParameters['rate'], '20');
    // tts-server-android 用 0~100，50 = 原速
    expect(u.queryParameters['speed'], '60');
  });

  test('自定义服务没写 {text} 时自动补上', () async {
    HttpOverrides.global = null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    String? seenUri;
    server.listen((req) async {
      seenUri = req.uri.toString();
      req.response.statusCode = 200;
      req.response.add(<int>[1, 2, 3]);
      await req.response.close();
    });
    EdgeTts.customUrl = 'http://127.0.0.1:${server.port}/tts';
    addTearDown(() async {
      EdgeTts.customUrl = '';
      await server.close(force: true);
    });

    await EdgeTts.synthesize('测试一句话');
    expect(Uri.parse(seenUri!).queryParameters['text'], '测试一句话');
  });

  test('自定义服务返回非 200 时报清楚的错', () async {
    HttpOverrides.global = null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      req.response.statusCode = 500;
      await req.response.close();
    });
    EdgeTts.customUrl = 'http://127.0.0.1:${server.port}/tts?text={text}';
    addTearDown(() async {
      EdgeTts.customUrl = '';
      await server.close(force: true);
    });

    expect(
      () => EdgeTts.synthesize('任意文字'),
      throwsA(isA<EdgeTtsException>()),
    );
  });

  test('音源名跟着配置走', () async {
    EdgeTts.customUrl = '';
    expect(EdgeTts.voiceLabel, contains('晓晓'));
    EdgeTts.customUrl = 'http://192.168.1.5:8880/tts';
    expect(EdgeTts.voiceLabel, contains('192.168.1.5'));
    EdgeTts.customUrl = '';
  });
}
