import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;

/// 解码后的文本 + 实际用的编码名（界面上显示，方便用户判断乱码原因）
class TxtText {
  const TxtText(this.text, this.encoding);

  final String text;
  final String encoding;
}

/// TXT 编码识别与解码。
///
/// 中文小说在网盘里什么编码都有：UTF-8（带不带 BOM）、UTF-16、GBK/GB18030。
/// Dart 只自带 UTF-8/Latin1，所以这里带了一张 GBK 码表（`assets/gbk_table.bin`，
/// 47KB 二进制：126 个首字节 × 190 个尾字节 → UTF-16 码元）。
///
/// 判定顺序：BOM → 严格 UTF-8 → GBK（按“解不出来的字节比例”打分）→ 容错 UTF-8。
class TxtCodec {
  TxtCodec._();

  /// GBK 码表：行 = 首字节 0x81..0xFE，列 = 尾字节 0x40..0xFE（去掉 0x7F）
  static const int _rows = 126;
  static const int _cols = 190;

  static Uint16List? _table;

  /// 测试用：直接注入码表，免得依赖 asset bundle
  static Uint16List? tableOverride;

  static Future<Uint16List> _gbkTable() async {
    final inj = tableOverride;
    if (inj != null) return inj;
    final hit = _table;
    if (hit != null) return hit;
    final data = await rootBundle.load('assets/gbk_table.bin');
    final t = data.buffer.asUint16List(
      data.offsetInBytes,
      data.lengthInBytes ~/ 2,
    );
    _table = t;
    return t;
  }

  /// 超过这个大小就丢到后台 isolate 解码（几 MB 的 GBK 逐字节解码在主线程
  /// 要几百毫秒，点开文件先卡一下就是这个原因）
  static const int _inlineLimit = 256 * 1024;

  static Future<TxtText> decode(Uint8List bytes) async {
    if (bytes.isEmpty) return const TxtText('', 'UTF-8');
    final table = await _gbkTable();
    if (bytes.length <= _inlineLimit) return _decodeSync(bytes, table);
    return Isolate.run(() => _decodeSync(bytes, table));
  }

  /// 同步解码（纯函数，可在后台 isolate 里跑）
  static TxtText _decodeSync(Uint8List bytes, Uint16List table) {
    if (bytes.isEmpty) return const TxtText('', 'UTF-8');

    // 1) BOM
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return TxtText(utf8.decode(bytes.sublist(3), allowMalformed: true), 'UTF-8');
    }
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      return TxtText(_utf16(bytes, 2, little: true), 'UTF-16LE');
    }
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      return TxtText(_utf16(bytes, 2, little: false), 'UTF-16BE');
    }

    // 2) 严格 UTF-8
    try {
      return TxtText(
        const Utf8Decoder(allowMalformed: false).convert(bytes),
        'UTF-8',
      );
    } catch (_) {
      // 不是合法 UTF-8，继续往下试
    }

    // 3) GBK
    try {
      final decoded = _gbkDecode(bytes, table);
      if (decoded != null) return TxtText(decoded, 'GBK');
    } catch (_) {}

    // 4) 容错 UTF-8（至少有字能看）
    return TxtText(utf8.decode(bytes, allowMalformed: true), 'UTF-8（容错）');
  }

  /// 编码回 UTF-8 字节（保存统一用 UTF-8，避免反复转码丢字）
  static Uint8List encode(String text) => Uint8List.fromList(utf8.encode(text));

  static String _utf16(Uint8List b, int start, {required bool little}) {
    final sb = StringBuffer();
    for (var i = start; i + 1 < b.length; i += 2) {
      final cu = little ? (b[i] | (b[i + 1] << 8)) : ((b[i] << 8) | b[i + 1]);
      if (cu == 0) continue;
      sb.writeCharCode(cu);
    }
    return sb.toString();
  }

  /// 解 GBK；失败率过高（超过 2% 且绝对数超过 8）就认为不是 GBK，返回 null
  static String? _gbkDecode(Uint8List b, Uint16List table) {
    final sb = StringBuffer();
    var bad = 0;
    var i = 0;
    while (i < b.length) {
      final c = b[i];
      if (c < 0x80) {
        sb.writeCharCode(c);
        i++;
        continue;
      }
      if (c >= 0x81 && c <= 0xFE && i + 1 < b.length) {
        final t = b[i + 1];
        int col;
        if (t >= 0x40 && t < 0x7F) {
          col = t - 0x40;
        } else if (t >= 0x80 && t <= 0xFE) {
          col = t - 0x41;
        } else {
          col = -1;
        }
        if (col >= 0 && col < _cols) {
          final cp = table[(c - 0x81) * _cols + col];
          if (cp != 0) {
            sb.writeCharCode(cp);
            i += 2;
            continue;
          }
        }
        bad++;
        i += 2;
        continue;
      }
      // 孤立的高位字节
      bad++;
      i++;
    }
    final limit = (b.length * 0.02).clamp(8, 1 << 30);
    if (bad > limit) return null;
    return sb.toString();
  }
}
