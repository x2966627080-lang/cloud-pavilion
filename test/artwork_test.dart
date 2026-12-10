import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:cloudpavilion/audio/ArtworkParser.dart';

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

/// 造一个 FLAC 文件头（PICTURE 元数据块）
Uint8List flac(Uint8List img) {
  final mime = 'image/jpeg'.codeUnits;
  final pic = <int>[
    ...u32(3), // 图片类型
    ...u32(mime.length), ...mime,
    ...u32(0), // 描述长度
    ...u32(500), ...u32(500), ...u32(24), ...u32(0), // 宽高深色
    ...u32(img.length), ...img,
  ];
  return Uint8List.fromList(<int>[
    ...'fLaC'.codeUnits,
    0x80 | 6, // last + PICTURE
    (pic.length >> 16) & 0xFF,
    (pic.length >> 8) & 0xFF,
    pic.length & 0xFF,
    ...pic,
  ]);
}

void main() {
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

    test('不是图片的数据不认（避免把乱码当封面画出来）', () {
      final fake = Uint8List.fromList(List<int>.filled(64, 0x41));
      expect(ArtworkParser.parse(id3v23(fake)), isNull);
    });

    test('完全不认识的格式返回 null（交给服务端缩略图兜底）', () {
      expect(ArtworkParser.parse(Uint8List.fromList('OggS....'.codeUnits)),
          isNull);
      expect(ArtworkParser.parse(Uint8List.fromList(<int>[1, 2, 3])), isNull);
    });

    test('needsMore：标签比读到的长时提示再取一段', () {
      final short = id3v23(kJpeg, padBytes: 4096);
      final cut = Uint8List.sublistView(short, 0, 200);
      expect(ArtworkParser.needsMore(cut), isTrue);
      expect(ArtworkParser.needsMore(short), isFalse);
    });
  });
}
