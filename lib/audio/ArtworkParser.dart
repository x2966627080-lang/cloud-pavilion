import 'dart:typed_data';

/// 从音频文件开头一段字节里提取**内嵌封面**。
///
/// 服务端的缩略图接口对音频经常给不出封面（尤其是自建服务器没装 ffmpeg），
/// 而大部分 MP3 / FLAC 自己就带着专辑图。这里只解析文件头，配合 HTTP Range
/// 请求就能拿到封面，不必下载整首歌。
///
/// 支持：
/// - MP3 / ID3v2.2：`PIC` 帧
/// - MP3 / ID3v2.3、ID3v2.4：`APIC` 帧
/// - FLAC：`PICTURE` 元数据块
///
/// 不支持的格式（M4A/MP4、OGG 等）返回 null，由上层退回服务端缩略图或占位图。
class ArtworkParser {
  ArtworkParser._();

  /// 只会返回真正的图片字节（校验过文件头）
  static Uint8List? parse(Uint8List d) {
    if (d.length < 4) return null;
    if (d[0] == 0x49 && d[1] == 0x44 && d[2] == 0x33) {
      return _fromId3(d); // "ID3"
    }
    if (d[0] == 0x66 && d[1] == 0x4C && d[2] == 0x61 && d[3] == 0x43) {
      return _fromFlac(d); // "fLaC"
    }
    return null;
  }

  /// 是否需要再多读一些字节。
  ///
  /// ID3 头里写着整个标签的大小；只读了前面一部分且里面没找到封面时，
  /// 说明封面在更后面，值得再请求一段。
  static bool needsMore(Uint8List d) {
    if (d.length < 10) return true;
    if (d[0] == 0x49 && d[1] == 0x44 && d[2] == 0x33) {
      final size = _syncsafe(d, 6, 4);
      return 10 + size > d.length;
    }
    return false;
  }

  // ---------- ID3v2 ----------

  static Uint8List? _fromId3(Uint8List d) {
    if (d.length < 10) return null;
    final ver = d[3];
    final flags = d[5];
    final tagEnd = (10 + _syncsafe(d, 6, 4)).clamp(10, d.length);
    var p = 10;

    // 扩展头（v2.3 / v2.4）
    if ((flags & 0x40) != 0 && ver >= 3) {
      if (ver == 4) {
        final es = _syncsafe(d, p, 4);
        p += es <= 0 ? 6 : es;
      } else {
        final es = _u32(d, p);
        p += 4 + es;
      }
    }

    while (p < tagEnd) {
      if (ver == 2) {
        if (p + 6 > tagEnd) break;
        final id = _ascii(d, p, 3);
        if (id.trim().isEmpty) break;
        final size = (d[p + 3] << 16) | (d[p + 4] << 8) | d[p + 5];
        p += 6;
        if (p + size > d.length) break; // 数据不全（Range 取少了）
        if (id == 'PIC') return _pic(d, p, size);
        p += size;
      } else {
        if (p + 10 > tagEnd) break;
        final id = _ascii(d, p, 4);
        if (id.trim().isEmpty) break;
        final size = ver == 4 ? _syncsafe(d, p + 4, 4) : _u32(d, p + 4);
        p += 10;
        if (p + size > d.length) break;
        if (id == 'APIC') return _apic(d, p, size);
        p += size;
      }
    }
    return null;
  }

  /// APIC：编码(1) mime\0 图片类型(1) 描述\0 图片数据
  static Uint8List? _apic(Uint8List d, int start, int size) {
    final end = (start + size).clamp(0, d.length);
    var p = start;
    if (p >= end) return null;
    final encoding = d[p++];
    // mime 以单个 0 结尾（latin1）
    final mimeEnd = _indexOf0(d, p, end);
    if (mimeEnd < 0) return null;
    p = mimeEnd + 1;
    if (p >= end) return null;
    p++; // 图片类型
    // 描述：UTF-16（encoding 1/2）用双字节 0 结尾，其余单字节
    p = _skipDescription(d, p, end, encoding);
    if (p <= 0 || p >= end) return null;
    return _image(d.sublist(p, end));
  }

  /// PIC（v2.2）：编码(1) 格式(3) 图片类型(1) 描述\0 图片数据
  static Uint8List? _pic(Uint8List d, int start, int size) {
    final end = (start + size).clamp(0, d.length);
    var p = start;
    if (p + 5 > end) return null;
    final encoding = d[p];
    p += 4; // 编码 + 3 字节格式
    p++; // 图片类型
    p = _skipDescription(d, p, end, encoding);
    if (p <= 0 || p >= end) return null;
    return _image(d.sublist(p, end));
  }

  static int _skipDescription(Uint8List d, int p, int end, int encoding) {
    if (encoding == 1 || encoding == 2) {
      // UTF-16：两字节对齐的 0x00 0x00
      while (p + 1 < end) {
        if (d[p] == 0 && d[p + 1] == 0) return p + 2;
        p += 2;
      }
      return -1;
    }
    final i = _indexOf0(d, p, end);
    return i < 0 ? -1 : i + 1;
  }

  // ---------- FLAC ----------

  static Uint8List? _fromFlac(Uint8List d) {
    var p = 4; // 跳过 "fLaC"
    while (p + 4 <= d.length) {
      final head = d[p];
      final isLast = (head & 0x80) != 0;
      final type = head & 0x7F;
      final len = (d[p + 1] << 16) | (d[p + 2] << 8) | d[p + 3];
      p += 4;
      if (p + len > d.length) return null; // 数据不全
      if (type == 6) return _flacPicture(d, p, len);
      if (isLast) break;
      p += len;
    }
    return null;
  }

  /// PICTURE：类型(4) mimeLen(4) mime descLen(4) desc 宽高深色(4×4) dataLen(4) data
  static Uint8List? _flacPicture(Uint8List d, int start, int len) {
    final end = (start + len).clamp(0, d.length);
    var p = start;
    if (p + 8 > end) return null;
    p += 4; // 图片类型
    final mimeLen = _u32(d, p);
    p += 4 + mimeLen;
    if (p + 4 > end) return null;
    final descLen = _u32(d, p);
    p += 4 + descLen;
    p += 16; // 宽 / 高 / 色深 / 颜色数
    if (p + 4 > end) return null;
    final dataLen = _u32(d, p);
    p += 4;
    if (dataLen <= 0 || p + dataLen > end) {
      // 长度字段不可信时，用剩余字节兜底
      if (p >= end) return null;
      return _image(d.sublist(p, end));
    }
    return _image(d.sublist(p, p + dataLen));
  }

  // ---------- 工具 ----------

  /// 只接受看起来真的是图片的数据
  static Uint8List? _image(Uint8List b) {
    if (b.length < 12) return null;
    final jpeg = b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF;
    final png = b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47;
    final gif = b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46;
    final bmp = b[0] == 0x42 && b[1] == 0x4D;
    final webp = b[0] == 0x52 &&
        b[1] == 0x49 &&
        b[2] == 0x46 &&
        b[3] == 0x46 &&
        b.length > 11 &&
        b[8] == 0x57 &&
        b[9] == 0x45 &&
        b[10] == 0x42 &&
        b[11] == 0x50;
    if (jpeg || png || gif || bmp || webp) return b;
    return null;
  }

  static int _indexOf0(Uint8List d, int from, int end) {
    for (var i = from; i < end; i++) {
      if (d[i] == 0) return i;
    }
    return -1;
  }

  static int _u32(Uint8List d, int p) {
    if (p + 4 > d.length) return 0;
    return (d[p] << 24) | (d[p + 1] << 16) | (d[p + 2] << 8) | d[p + 3];
  }

  /// ID3 的 syncsafe 整数：每字节只用低 7 位
  static int _syncsafe(Uint8List d, int p, int n) {
    var v = 0;
    for (var i = 0; i < n; i++) {
      if (p + i >= d.length) return v;
      v = (v << 7) | (d[p + i] & 0x7F);
    }
    return v;
  }

  static String _ascii(Uint8List d, int p, int n) {
    if (p + n > d.length) return '';
    return String.fromCharCodes(d.sublist(p, p + n));
  }
}
