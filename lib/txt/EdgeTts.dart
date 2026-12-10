import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

class EdgeTtsException implements Exception {
  EdgeTtsException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 微软 Edge「大声朗读」合成（晓晓）。
///
/// 微软在 2026-10 把合成服务从 `speech.platform.bing.com` 迁到了
/// `api.msedgeservices.com`，老地址现在直接 403。新地址的握手要求：
///   `?Ocp-Apim-Subscription-Key=<公开令牌>&Sec-MS-GEC=<令牌>&Sec-MS-GEC-Version=1-<内核版本>`
/// 其中 `Sec-MS-GEC` 是「当前 Windows 文件时间（取整到 5 分钟）+ 公开令牌」的
/// SHA-256（大写）。只要带上这串参数并伪装成 Edge 的 UA / Origin，握手就能过。
///
/// 协议：连上后发一条 `Path:speech.config`（要 mp3），再发 `Path:ssml`；
/// 服务端返回的二进制帧是「2 字节大端头长 + 头 + mp3 数据」，收到
/// `Path:turn.end` 就结束。
class EdgeTts {
  EdgeTts._();

  /// 公开令牌（Edge 浏览器插件用的，非账号密钥）
  static const String _token = '6A5AA1D4EAFF4E9FB37E23D68491D6F4';

  /// 伪装的内核版本：要和 Sec-MS-GEC-Version 一致
  static const String _ver = '131.0.2903.86';

  /// 微软晓晓（中文女声）
  static const String voice = 'zh-CN-XiaoxiaoNeural';

  static const String _host =
      'wss://api.msedgeservices.com/tts/cognitiveservices/websocket/v1';

  /// 单句最多这么长（太长会被服务端截断 / 慢）
  static const int maxChars = 600;

  static String _gec() {
    final sec =
        DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000 + 11644473600;
    final ticks = sec * 10000000;
    final rounded = (ticks ~/ 3000000000) * 3000000000;
    return sha256
        .convert(utf8.encode('$rounded$_token'))
        .toString()
        .toUpperCase();
  }

  static String _uuid() {
    final r = Random.secure();
    return List.generate(32, (_) => r.nextInt(16).toRadixString(16)).join();
  }

  static Uri _uri() => Uri.parse('$_host'
      '?Ocp-Apim-Subscription-Key=$_token'
      '&Sec-MS-GEC=${_gec()}'
      '&Sec-MS-GEC-Version=1-$_ver'
      '&ConnectionId=${_uuid()}');

  static Map<String, dynamic> _headers() => {
        'Pragma': 'no-cache',
        'Cache-Control': 'no-cache',
        'Origin': 'chrome-extension://jdiccldimpldcbbnlebdacmoajigogld',
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
                '(KHTML, like Gecko) Chrome/$_ver Safari/537.36 Edg/$_ver',
        'Accept-Language': 'en-US,en;q=0.9',
      };

  /// 合成一句话，返回 mp3 字节
  static Future<Uint8List> synthesize(String text, {double speed = 1.0}) async {
    final clean = _clean(text);
    if (clean.isEmpty) throw EdgeTtsException('这段没有可朗读的文字');
    if (clean.length > maxChars) {
      return synthesize(clean.substring(0, maxChars), speed: speed);
    }

    Object? last;
    for (var attempt = 0; attempt < 2; attempt++) {
      WebSocket? ws;
      try {
        ws = await WebSocket.connect(_uri().toString(), headers: _headers())
            .timeout(const Duration(seconds: 15));
        final bytes = await _run(ws, clean, speed);
        return bytes;
      } catch (e) {
        last = e;
      } finally {
        try {
          await ws?.close();
        } catch (_) {}
      }
      // 换一个时间戳令牌重试（5 分钟窗口边界 / 偶发 403）
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    throw EdgeTtsException(_friendly(last));
  }

  static Future<Uint8List> _run(
      WebSocket ws, String text, double speed) async {
    final audio = BytesBuilder(copy: false);
    final done = Completer<void>();
    var failed = false;

    final sub = ws.listen((dynamic data) {
      if (data is String) {
        if (data.contains('Path:turn.end') && !done.isCompleted) done.complete();
        return;
      }
      if (data is List<int>) {
        if (data.length < 2) return;
        final headerLen = (data[0] << 8) | data[1];
        if (2 + headerLen > data.length) return;
        audio.add(data.sublist(2 + headerLen));
      }
    }, onError: (Object e) {
      if (!done.isCompleted) done.completeError(e);
    }, onDone: () {
      if (!done.isCompleted) done.complete();
    }, cancelOnError: true);

    final stamp = HttpDate.format(DateTime.now().toUtc());
    ws.add('X-Timestamp:$stamp\r\n'
        'Content-Type:application/json; charset=utf-8\r\n'
        'Path:speech.config\r\n\r\n'
        '{"context":{"synthesis":{"audio":{"metadataoptions":'
        '{"sentenceBoundaryEnabled":"false","wordBoundaryEnabled":"false"},'
        '"outputFormat":"audio-24khz-48kbitrate-mono-mp3"}}}}');

    final rate = ((speed - 1) * 100).round();
    final ssml = "<speak version='1.0' "
        "xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='zh-CN'>"
        "<voice name='$voice'>"
        "<prosody pitch='+0Hz' rate='${rate >= 0 ? '+' : ''}$rate%' volume='+0%'>"
        '${_escape(text)}'
        '</prosody></voice></speak>';
    ws.add('X-RequestId:${_uuid()}\r\n'
        'Content-Type:application/ssml+xml\r\n'
        'X-Timestamp:$stamp\r\n'
        'Path:ssml\r\n\r\n'
        '$ssml');

    try {
      await done.future.timeout(const Duration(seconds: 30));
    } on TimeoutException {
      failed = true;
    } finally {
      await sub.cancel();
    }
    final bytes = audio.takeBytes();
    if (failed && bytes.isEmpty) {
      throw EdgeTtsException('朗读服务响应超时');
    }
    if (bytes.isEmpty) throw EdgeTtsException('朗读服务没有返回声音');
    return bytes;
  }

  /// 合成并落到本地缓存，返回文件（同样的文字只合成一次）
  static Future<File> fileFor(String text, {double speed = 1.0}) async {
    final clean = _clean(text);
    final dir = await _cacheDir();
    final key = sha1
        .convert(utf8.encode('$voice|$speed|${clean.substring(0, min(clean.length, 80))}|$clean'))
        .toString();
    final f = File('${dir.path}${Platform.pathSeparator}$key.mp3');
    if (await f.exists() && await f.length() > 512) return f;
    final bytes = await synthesize(clean, speed: speed);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(f.path);
    return f;
  }

  static Future<Directory>? _dirFuture;

  static Future<Directory> _cacheDir() {
    return _dirFuture ??= () async {
      final base = await getTemporaryDirectory();
      final d = Directory('${base.path}${Platform.pathSeparator}edge_tts');
      if (!await d.exists()) await d.create(recursive: true);
      return d;
    }();
  }

  /// 清缓存（设置里「清理朗读缓存」）
  static Future<void> clearCache() async {
    try {
      final d = await _cacheDir();
      await for (final e in d.list()) {
        try {
          await e.delete(recursive: true);
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// 缓存占用字节数
  static Future<int> cacheBytes() async {
    try {
      final d = await _cacheDir();
      var n = 0;
      await for (final e in d.list()) {
        if (e is File) n += await e.length();
      }
      return n;
    } catch (_) {
      return 0;
    }
  }

  static String _clean(String s) => s
      .replaceAll(RegExp(r'[\r\n]+'), ' ')
      .replaceAll(RegExp(r'\s{2,}'), ' ')
      .replaceAll('\u3000', ' ')
      .trim();

  static String _escape(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');

  static String _friendly(Object? e) {
    final s = e?.toString() ?? '';
    if (s.contains('403')) {
      return '朗读服务拒绝连接（403）。新版接口需要访问 api.msedgeservices.com，'
          '请确认网络/代理能连上微软服务';
    }
    if (s.contains('429')) return '朗读太频繁被限流了（429），歇一会儿再试';
    if (s.contains('Timeout') || s.contains('超时')) return '朗读服务响应超时，检查网络';
    if (s.contains('SocketException') || s.contains('Handshake')) {
      return '连不上朗读服务，检查网络';
    }
    return '朗读失败：${s.isEmpty ? '未知错误' : s}';
  }
}
