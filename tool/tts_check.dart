import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';

const String kToken = '6A5AA1D4EAFF4E9FB37E23D68491D6F4';
const String kVer = '131.0.2903.86';
String gec() {
  final sec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000 + 11644473600;
  final ticks = sec * 10000000;
  final rounded = (ticks ~/ 3000000000) * 3000000000;
  return sha256.convert(utf8.encode('$rounded$kToken')).toString().toUpperCase();
}
String rid() {
  final r = Random.secure();
  return List.generate(32, (_) => r.nextInt(16).toRadixString(16)).join();
}

Future<void> main() async {
  final url = 'wss://api.msedgeservices.com/tts/cognitiveservices/websocket/v1'
      '?Ocp-Apim-Subscription-Key=$kToken&Sec-MS-GEC=${gec()}'
      '&Sec-MS-GEC-Version=1-$kVer&ConnectionId=${rid()}';
  final sw = Stopwatch()..start();
  final ws = await WebSocket.connect(url, headers: {
    'Pragma': 'no-cache',
    'Cache-Control': 'no-cache',
    'Origin': 'chrome-extension://jdiccldimpldcbbnlebdacmoajigogld',
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/$kVer Safari/537.36 Edg/$kVer',
    'Accept-Language': 'en-US,en;q=0.9',
  });
  print('connected ${sw.elapsedMilliseconds}ms');
  final audio = <int>[];
  final done = Completer<void>();
  ws.listen((d) {
    if (d is String) {
      final p = d.split('\r\n').firstWhere((l) => l.startsWith('Path'), orElse: () => '');
      print('TXT $p');
      if (d.contains('Path:turn.end') && !done.isCompleted) done.complete();
    } else {
      final b = d as List<int>;
      final hl = (b[0] << 8) | b[1];
      final pl = b.sublist(2 + hl);
      audio.addAll(pl);
    }
  }, onError: (Object e) => print('ERR $e'), onDone: () {
    if (!done.isCompleted) done.complete();
  });
  final ts = HttpDate.format(DateTime.now().toUtc());
  ws.add('X-Timestamp:$ts\r\nContent-Type:application/json; charset=utf-8\r\nPath:speech.config\r\n\r\n'
      '{"context":{"synthesis":{"audio":{"metadataoptions":{"sentenceBoundaryEnabled":"false","wordBoundaryEnabled":"true"},"outputFormat":"audio-24khz-48kbitrate-mono-mp3"}}}}');
  const text = '你好，这是一段测试。今天天气不错，我们来试试晓晓的声音。';
  final ssml = "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='zh-CN'>"
      "<voice name='zh-CN-XiaoxiaoNeural'><prosody pitch='+0Hz' rate='+0%' volume='+0%'>$text</prosody></voice></speak>";
  ws.add('X-RequestId:${rid()}\r\nContent-Type:application/ssml+xml\r\nX-Timestamp:$ts\r\nPath:ssml\r\n\r\n$ssml');
  await done.future.timeout(const Duration(seconds: 30), onTimeout: () => print('TIMEOUT'));
  await ws.close();
  File(r'D:/AI temp\cloudpavilion\tts_sample.mp3').writeAsBytesSync(audio);
  print('audio bytes ${audio.length} in ${sw.elapsedMilliseconds}ms');
}
