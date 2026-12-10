import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:cloudpavilion/audio/ArtworkParser.dart';
import 'package:cloudpavilion/audio/AudioArtwork.dart';

/// 一个「够长且像图片」的假 JPEG
final Uint8List kJpeg = Uint8List.fromList(<int>[
  0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01,
  0x02, 0x03, 0x04, 0x05,
]);

/// syncsafe 编码（ID3 的长度字段）
Uint8List syncsafe(int v) => Uint8List.fromList(<int>[
      (v >> 21) & 0x7F,
      (v >> 14) & 0x7F,
      (v >> 7) & 0x7F,
      v & 0x7F,
    ]);

Uint8List u32(int v) => Uint8List.fromList(<int>[
      (v >> 24) & 0xFF,
      (v >> 16) & 0xFF,
      (v >> 8) & 0xFF,
      v & 0xFF,
    ]);

/// 造一个 ID3v2.3 的 MP3 头（含 APIC）
Uint8List id3v23(Uint8List img, {int padBytes = 0}) {
  final mime = 'image/jpeg'.codeUnits;
  final body = <int>[
    0x00, // 编码：latin1
    ...mime, 0x00, // mime
    0x03, // 图片类型：封面
    0x00, // 描述为空
    ...img,
  ];
  final frame = <int>[
    ...'APIC'.codeUnits,
    ...u32(body.length),
    0x00, 0x00, // flags
    ...body,
  ];
  final tagBody = <int>[...frame, ...List<int>.filled(padBytes, 0)];
  return Uint8List.fromList(<int>[
    ...'ID3'.codeUnits,
    0x03, 0x00, // v2.3
    0x00, // flags
    ...syncsafe(tagBody.length),
    ...tagBody,
  ]);
}

/// 造一个没有封面的 ID3v2.3 MP3 头（只有 TIT2）
Uint8List id3NoArt({int padBytes = 0}) {
  final title = <int>[0x00, ...'test'.codeUnits];
  final frame = <int>[
    ...'TIT2'.codeUnits,
    ...u32(title.length),
    0x00, 0x00,
    ...title,
  ];
  final tagBody = <int>[...frame, ...List<int>.filled(padBytes, 0)];
  return Uint8List.fromList(<int>[
    ...'ID3'.codeUnits,
    0x03, 0x00,
    0x00,
    ...syncsafe(tagBody.length),
    ...tagBody,
  ]);
}

/// 造一个 ID3v2.4（syncsafe 帧长）
Uint8List id3v24(Uint8List img) {
  final mime = 'image/png'.codeUnits;
  final body = <int>[0x00, ...mime, 0x00, 0x03, 0x00, ...img];
  final frame = <int>[
    ...'APIC'.codeUnits,
    ...syncsafe(body.length),
    0x00, 0x00,
    ...body,
  ];
  return Uint8List.fromList(<int>[
    ...'ID3'.codeUnits,
    0x04, 0x00,
    0x00,
    ...syncsafe(frame.length),
    ...frame,
  ]);
}

/// 造一个 ID3v2.2（PIC，3 字节帧长）
Uint8List id3v22(Uint8List img) {
  final body = <int>[
    0x00, // 编码
    ...'JPG'.codeUnits,
    0x03, // 类型
    0x00, // 描述为空
    ...img,
  ];
  final frame = <int>[
    ...'PIC'.codeUnits,
    (body.length >> 16) & 0xFF,
    (body.length >> 8) & 0xFF,
    body.length & 0xFF,
    ...body,
  ];
  return Uint8List.fromList(<int>[
    ...'ID3'.codeUnits,
    0x02, 0x00,
    0x00,
    ...syncsafe(frame.length),
    ...frame,
  ]);
}

/// FLAC PICTURE 结构体（OGG 的 METADATA_BLOCK_PICTURE 也是它）
Uint8List flacPictureBody(Uint8List img) {
  final mime = 'image/jpeg'.codeUnits;
  return Uint8List.fromList(<int>[
    ...u32(3), // 图片类型：封面
    ...u32(mime.length), ...mime,
    ...u32(0), // 描述长度
    ...u32(500), ...u32(500), ...u32(24), ...u32(0), // 宽高深色
    ...u32(img.length), ...img,
  ]);
}

/// 造一个 FLAC 文件头（PICTURE 元数据块）
Uint8List flac(Uint8List img) {
  final pic = flacPictureBody(img);
  return Uint8List.fromList(<int>[
    ...'fLaC'.codeUnits,
    0x80 | 6, // last + PICTURE
    (pic.length >> 16) & 0xFF,
    (pic.length >> 8) & 0xFF,
    pic.length & 0xFF,
    ...pic,
  ]);
}

/// 造一个 OGG（Vorbis 注释头里带 base64 的 METADATA_BLOCK_PICTURE）
Uint8List ogg(Uint8List img) {
  final b64 = base64.encode(flacPictureBody(img));
  return Uint8List.fromList(<int>[
    ...'OggS'.codeUnits,
    0x00, 0x02,
    ...'vorbis'.codeUnits,
    0x01, 0x1E,
    ...'METADATA_BLOCK_PICTURE='.codeUnits,
    ...b64.codeUnits,
    0x01, 0x00,
  ]);
}

/// MP4 box 构造
Uint8List box(String type, List<int> body) => Uint8List.fromList(<int>[
      ...u32(body.length + 8),
      ...type.codeUnits,
      ...body,
    ]);

/// 造一个 M4A 文件头（ftyp + moov/udta/meta/ilst/covr/data）
Uint8List m4a(Uint8List img) {
  final data = box('data', <int>[
    0x00, 0x00, 0x00, 0x0D, // 版本/标志（13=JPEG）
    0x00, 0x00, 0x00, 0x00, // 语言
    ...img,
  ]);
  final covr = box('covr', data);
  final ilst = box('ilst', covr);
  final meta = box('meta', <int>[0x00, 0x00, 0x00, 0x00, ...ilst]);
  final udta = box('udta', meta);
  final moov = box('moov', udta);
  final ftyp = box('ftyp', <int>[
    ...'M4A '.codeUnits,
    0x00, 0x00, 0x02, 0x00,
    ...'M4A isom'.codeUnits,
  ]);
  return Uint8List.fromList(<int>[...ftyp, ...moov, 0x00, 0x00, 0x00, 0x08, ...'mdat'.codeUnits]);
}

void main() {
  HttpOverrides.global = null;
  group('内嵌封面解析', () {
    test('ID3v2.3 APIC（MP3 最常见）', () {
      final got = ArtworkParser.parse(id3v23(kJpeg));
      expect(got, isNotNull);
      expect(got!.sublist(0, 3), kJpeg.sublist(0, 3));
    });

    test('ID3v2.4 APIC', () {
      expect(ArtworkParser.parse(id3v24(kJpeg)), isNotNull);
    });

    test('ID3v2.2 PIC（老 MP3）', () {
      expect(ArtworkParser.parse(id3v22(kJpeg)), isNotNull);
    });

    test('FLAC PICTURE', () {
      expect(ArtworkParser.parse(flac(kJpeg)), isNotNull);
    });

    test('M4A / MP4 的 covr', () {
      final got = ArtworkParser.parse(m4a(kJpeg));
      expect(got, isNotNull);
      expect(got!.sublist(0, 3), kJpeg.sublist(0, 3));
    });

    test('OGG 的 METADATA_BLOCK_PICTURE（base64）', () {
      final got = ArtworkParser.parse(ogg(kJpeg));
      expect(got, isNotNull);
      expect(got!.sublist(0, 3), kJpeg.sublist(0, 3));
    });

    test('不是图片的数据不认（避免把乱码当封面画出来）', () {
      final fake = Uint8List.fromList(List<int>.filled(64, 0x41));
      expect(ArtworkParser.parse(id3v23(fake)), isNull);
    });

    test('完全不认识的格式返回 null（交给服务端缩略图兜底）', () {
      expect(ArtworkParser.parse(Uint8List.fromList(<int>[1, 2, 3])), isNull);
      // 没有 METADATA_BLOCK_PICTURE 的 Ogg
      expect(
          ArtworkParser.parse(Uint8List.fromList('OggS....'.codeUnits)), isNull);
    });

    test('needsMore：标签比读到的长时提示再取一段', () {
      final short = id3v23(kJpeg, padBytes: 4096);
      final cut = Uint8List.sublistView(short, 0, 200);
      expect(ArtworkParser.needsMore(cut), isTrue);
      expect(ArtworkParser.needsMore(short), isFalse);
    });

    test('looksLikeAudio：认出音频，认不出错误页', () {
      expect(ArtworkParser.looksLikeAudio(id3v23(kJpeg)), isTrue);
      expect(ArtworkParser.looksLikeAudio(flac(kJpeg)), isTrue);
      expect(ArtworkParser.looksLikeAudio(m4a(kJpeg)), isTrue);
      expect(
          ArtworkParser.looksLikeAudio(
              Uint8List.fromList('<html>登录</html>'.codeUnits)),
          isFalse);
    });
  });

  group('AudioArtwork 端到端（本地 HTTP 服务）', () {
    late HttpServer server;
    late Directory tmp;

    /// 服务端当前要返回的内容 / 行为
    late Uint8List payload;
    late bool honourRange;
    late bool serveHtml;

    // 直链解析只关心「拿到一个能下载的 URL」，跟 URI 无关
    Future<String> urlFor(String uri) async => 'http://127.0.0.1:${server.port}/song.bin';

    setUp(() async {
      // flutter_test 默认把所有 HTTP 请求打成 400（防止测试打外网）：
      // 这里要真的连本地服务，先解除这层覆盖
      HttpOverrides.global = null;
      tmp = Directory.systemTemp.createTempSync('artwork_');
      payload = id3v23(kJpeg, padBytes: 200 * 1024);
      honourRange = true;
      serveHtml = false;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        final res = req.response;
        if (serveHtml) {
          res.statusCode = 200;
          res.headers.contentType = ContentType.html;
          res.write('<html><body>need login</body></html>');
          await res.close();
          return;
        }
        final range = req.headers.value(HttpHeaders.rangeHeader);
        if (honourRange && range != null && range.startsWith('bytes=')) {
          final spec = range.substring(6);
          final dash = spec.indexOf('-');
          final from = int.tryParse(spec.substring(0, dash)) ?? 0;
          final to = int.tryParse(spec.substring(dash + 1)) ??
              (payload.length - 1);
          final end = to.clamp(0, payload.length - 1);
          final part = payload.sublist(from.clamp(0, payload.length - 1), end + 1);
          res.statusCode = 206;
          res.headers.set(HttpHeaders.contentRangeHeader,
              'bytes $from-${end}/${payload.length}');
          res.add(part);
        } else {
          res.statusCode = 200;
          res.add(payload);
        }
        await res.close();
      });

      AudioArtwork.reset();
      AudioArtwork.dirOverride = () async => tmp;
      AudioArtwork.resolveUrl = urlFor;
    });

    tearDown(() async {
      AudioArtwork.reset();
      await server.close(force: true);
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('Range 正常：解析出内嵌封面并落盘', () async {
      final r = await AudioArtwork.probe('cloudreve://my/a.mp3');
      expect(r.image, isNotNull);
      expect(r.note, contains('内嵌封面'));
      expect(File(r.image!.path).existsSync(), isTrue);
    });

    test('缓存命中：第二次不再请求', () async {
      final first = await AudioArtwork.probe('cloudreve://my/b.mp3');
      expect(first.image, isNotNull);
      final second = await AudioArtwork.probe('cloudreve://my/b.mp3');
      expect(second.image, isNotNull);
      expect(second.note, '本地缓存');
    });

    test('服务器不支持 Range（直接 200 全量）也能解析', () async {
      honourRange = false;
      final r = await AudioArtwork.probe('cloudreve://my/c.mp3');
      expect(r.image, isNotNull);
    });

    test('服务器返回登录页时不写负缓存，恢复后能取到', () async {
      serveHtml = true;
      final bad = await AudioArtwork.probe('cloudreve://my/d.mp3');
      expect(bad.image, isNull);
      expect(bad.note, contains('不是音频'));

      // 服务器恢复：同一个文件应该还能取到封面（没有被记成"无封面"）
      serveHtml = false;
      final ok = await AudioArtwork.probe('cloudreve://my/d.mp3');
      expect(ok.image, isNotNull);
    });

    test('确实没有封面才记负缓存（第二次直接返回结论）', () async {
      payload = id3NoArt(padBytes: 4096);
      final first = await AudioArtwork.probe('cloudreve://my/e.mp3');
      expect(first.image, isNull);
      final second = await AudioArtwork.probe('cloudreve://my/e.mp3');
      expect(second.image, isNull);
      expect(second.note, contains('已确认'));
    });

    test('invalidate 之后会重新解析（用户手动重取）', () async {
      payload = id3NoArt(padBytes: 4096);
      expect((await AudioArtwork.probe('cloudreve://my/f.mp3')).image, isNull);

      await AudioArtwork.invalidate('cloudreve://my/f.mp3');
      payload = id3v23(kJpeg, padBytes: 4096);
      final again = await AudioArtwork.probe('cloudreve://my/f.mp3');
      expect(again.image, isNotNull);
    });

    test('标签比第一段长：按 ID3 头里的长度补齐', () async {
      // 400KB 的填充把 APIC 推到第一段（384KB）之外
      payload = id3v23(kJpeg, padBytes: 400 * 1024);
      final r = await AudioArtwork.probe('cloudreve://my/g.mp3');
      expect(r.image, isNotNull);
    });
  });
}
