import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import 'package:cloudpavilion/util/SpUtils.dart';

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

  /// 微软晓晓（中文女声）
  static const String voice = 'zh-CN-XiaoxiaoNeural';

  /// 伪装的内核版本：要和 Sec-MS-GEC-Version 一致。
  ///
  /// 微软会随 Edge 发版轮换可接受的版本号，一次被拒就换下一个再试。
  static const List<String> _versions = <String>[
    '131.0.2903.86',
    '132.0.2957.115',
    '130.0.2849.68',
  ];

  static const String _host =
      'wss://api.msedgeservices.com/tts/cognitiveservices/websocket/v1';

  /// 单句最多这么长（太长会被服务端截断 / 慢）
  static const int maxChars = 600;

  // ---------------------------------------------------------------------------
  // 自定义 TTS 服务（可选）
  // ---------------------------------------------------------------------------

  /// 用户自建 / 第三方 TTS 服务的地址模板。
  ///
  /// 填了就不再直连微软，改成 GET 这个地址拿音频 —— 这样可以接
  /// `tts-server-android` 这类本机 / 局域网服务（它对内网 IP、证书、
  /// 微软风控都免疫），微软直连被墙时也有后路。
  ///
  /// 模板里可用占位符：
  /// - `{text}`：已 URL 编码的正文
  /// - `{voice}`：音色名（微软晓晓为 zh-CN-XiaoxiaoNeural）
  /// - `{rate}`：百分比（`10` = +10%），给用百分数的服务
  /// - `{speed}`：0~100（`50` = 原速），给 tts-server-android 这类服务
  ///
  /// 没写 `{text}` 就自动追加 `?text=`。
  static String customUrl = '';

  static const String _kCustomUrl = 'tts.customUrl';

  static Future<void> loadCustomUrl() async {
    try {
      final v = await SpUtils.getString(_kCustomUrl);
      customUrl = v;
    } catch (_) {}
  }

  static Future<void> setCustomUrl(String url) async {
    customUrl = url.trim();
    try {
      await SpUtils.setString(_kCustomUrl, customUrl);
    } catch (_) {}
  }

  /// 设置页显示的音源名
  static String get voiceLabel {
    if (customUrl.isEmpty) return '微软晓晓（zh-CN-XiaoxiaoNeural）';
    final host = Uri.tryParse(customUrl)?.host;
    return '自定义服务${host == null || host.isEmpty ? '' : '（$host）'}';
  }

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

  static Uri _uri(String ver) => Uri.parse('$_host'
      '?Ocp-Apim-Subscription-Key=$_token'
      '&Sec-MS-GEC=${_gec()}'
      '&Sec-MS-GEC-Version=1-$ver'
      '&ConnectionId=${_uuid()}');

  static Map<String, dynamic> _headers(String ver) => {
        'Pragma': 'no-cache',
        'Cache-Control': 'no-cache',
        'Origin': 'chrome-extension://jdiccldimpldcbbnlebdacmoajigogld',
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
                '(KHTML, like Gecko) Chrome/$ver Safari/537.36 Edg/$ver',
        'Accept-Language': 'en-US,en;q=0.9',
      };

  /// 合成一句话，返回 mp3 字节
  static Future<Uint8List> synthesize(String text, {double speed = 1.0}) async {
    final clean = _clean(text);
    if (clean.isEmpty) throw EdgeTtsException('这段没有可朗读的文字');
    if (clean.length > maxChars) {
      return synthesize(clean.substring(0, maxChars), speed: speed);
    }

    if (customUrl.isNotEmpty) return _synthesizeCustom(clean, speed);

    Object? last;
    for (var attempt = 0; attempt < _versions.length; attempt++) {
      final ver = _versions[attempt];
      WebSocket? ws;
      try {
        ws = await WebSocket.connect(_uri(ver).toString(), headers: _headers(ver))
            .timeout(const Duration(seconds: 15));
        return await _run(ws, clean, speed);
      } catch (e) {
        last = e;
      } finally {
        try {
          await ws?.close();
        } catch (_) {}
      }
      // 换一个时间戳令牌 / 版本号重试（5 分钟窗口边界、偶发 403）
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    throw EdgeTtsException(_friendly(last));
  }

  /// 走自定义 HTTP 服务（tts-server-android / Legado 风格）
  static Future<Uint8List> _synthesizeCustom(
      String text, double speed) async {
    final rate = ((speed - 1) * 100).round();
    final speed100 = (speed * 50).round().clamp(0, 200);
    var url = customUrl
        .replaceAll('{text}', Uri.encodeComponent(text))
        .replaceAll('{voice}', voice)
        .replaceAll('{rate}', '$rate')
        .replaceAll('{speed}', '$speed100');
    if (!customUrl.contains('{text}') && !customUrl.contains('text=')) {
      url += (url.contains('?') ? '&' : '?') + 'text=${Uri.encodeComponent(text)}';
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('Accept', 'audio/*,*/*');
      final resp = await req.close().timeout(const Duration(seconds: 60));
      if (resp.statusCode != 200) {
        throw EdgeTtsException('自定义朗读服务返回 ${resp.statusCode}');
      }
      final b = await resp
          .fold<BytesBuilder>(BytesBuilder(copy: false), (p, e) => p..add(e));
      final bytes = b.takeBytes();
      if (bytes.isEmpty) throw EdgeTtsException('自定义朗读服务没有返回声音');
      return bytes;
    } finally {
      client.close(force: true);
    }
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
        .convert(utf8.encode(
            '$voice|$speed|custom:$customUrl|${clean.substring(0, min(clean.length, 80))}|$clean'))
        .toString();
    final hit = await _findCache(dir, key);
    if (hit != null) return hit;
    final bytes = await synthesize(clean, speed: speed);
    final f = File('${dir.path}${Platform.pathSeparator}$key${_extOf(bytes)}');
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(f.path);
    return f;
  }

  /// 自定义服务可能返回 wav / ogg，按文件头给对的扩展名，
  /// 否则播放器会按 mp3 解一个 wav 流而失败
  static String _extOf(Uint8List b) {
    if (b.length > 4 &&
        b[0] == 0x52 &&
        b[1] == 0x49 &&
        b[2] == 0x46 &&
        b[3] == 0x46) {
      return '.wav';
    }
    if (b.length > 4 &&
        b[0] == 0x4F &&
        b[1] == 0x67 &&
        b[2] == 0x67 &&
        b[3] == 0x53) {
      return '.ogg';
    }
    return '.mp3';
  }

  static Future<File?> _findCache(Directory dir, String key) async {
    try {
      await for (final e in dir.list()) {
        if (e is! File) continue;
        final name = e.path.split(Platform.pathSeparator).last;
        if (!name.startsWith('$key.')) continue;
        if (await e.length() > 512) return e;
      }
    } catch (_) {}
    return null;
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
