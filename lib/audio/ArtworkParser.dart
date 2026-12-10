import 'dart:convert' show base64;
import 'dart:typed_data';

/// 从音频文件开头（或结尾）一段字节里提取**内嵌封面**。
///
/// 服务端的缩略图接口对音频经常给不出封面（尤其是自建服务器没装 ffmpeg），
/// 而大部分音频文件自己就带着专辑图。这里只解析文件头，配合 HTTP Range
/// 请求就能拿到封面，不必下载整首歌。
///
/// 支持：
/// - MP3 / ID3v2.2：`PIC` 帧
/// - MP3 / ID3v2.3、ID3v2.4：`APIC` 帧
/// - FLAC：`PICTURE` 元数据块
/// - M4A / MP4（AAC、ALAC）：`moov > udta > meta > ilst > covr`
/// - OGG（Vorbis / Opus）：`METADATA_BLOCK_PICTURE`（base64）
///
/// 拿不到就返回 null，由上层退回服务端缩略图或占位图。
class ArtworkParser {
  ArtworkParser._();

  /// 只会返回真正的图片字节（校验过文件头）
  static Uint8List? parse(Uint8List d) {
    if (d.length < 4) return null;
    if (d[0] == 0x49 && d[1] == 0x44 && d[2] == 0x33) {
      return _fromId3(d); // "ID3"
    }
    final head = _ascii(d, 0, 4);
    if (head == 'fLaC') return _fromFlac(d);
    if (head == 'OggS') return _fromOgg(d);
    if (d.length >= 12 && _ascii(d, 4, 4) == 'ftyp') return _fromMp4(d);
    return null;
  }

  /// 这段字节看起来是不是「真的音频文件」。
  ///
  /// 用来区分「确实没有内嵌封面」和「服务器返回了错误页 / 登录页」：
  /// 只有前者才值得记成「无封面」，否则一次网络抖动就会让封面永久消失。
  static bool looksLikeAudio(Uint8List d) {
    if (d.length < 4) return false;
    if (d[0] == 0x49 && d[1] == 0x44 && d[2] == 0x33) return true;
    final head = _ascii(d, 0, 4);
    if (head == 'fLaC' || head == 'OggS') return true;
    if (d.length >= 12 && _ascii(d, 4, 4) == 'ftyp') return true;
    // 裸 MP3：帧同步 11 个 1
    if (d[0] == 0xFF && (d[1] & 0xE0) == 0xE0) return true;
    return false;
  }

  /// ID3 标签的完整长度（含 10 字节头）。不是 ID3 返回 null。
  static int? totalTagSize(Uint8List d) {
    if (d.length < 10) return null;
    if (d[0] == 0x49 && d[1] == 0x44 && d[2] == 0x33) {
      return 10 + _syncsafe(d, 6, 4);
    }
    return null;
  }

  /// 是否需要再多读一些字节。
  ///
  /// ID3 头里写着整个标签的大小；只读了前面一部分且里面没找到封面时，
  /// 说明封面在更后面，值得再请求一段。
  static bool needsMore(Uint8List d) {
    final total = totalTagSize(d);
    if (total == null) return false;
    return total > d.length;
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

  // ---------- M4A / MP4 ----------
  //
  // box 结构：size(4) type(4) [64 位 size 时 type 后还有 8 字节] payload…
  // 封面在 moov > udta > meta(4 字节版本) > ilst > covr > data。
  // 注意 moov 可能在整个文件**末尾**（非 faststart 的文件），上层会再取一段尾巴。

  static Uint8List? _fromMp4(Uint8List d) {
    final hit = _walkBoxes(d, 0, d.length, 0);
    if (hit != null) return hit;
    // 兜底：个别写标签的工具会跳过 meta 的版本字段，直接按名字扫
    return _scanForCovr(d);
  }

  static Uint8List? _walkBoxes(Uint8List d, int start, int end, int depth) {
    if (depth > 6) return null;
    var p = start;
    while (p + 8 <= end) {
      var size = _u32(d, p);
      final type = _ascii(d, p + 4, 4);
      var body = p + 8;
      if (size == 1) {
        // 64 位长度
        if (p + 16 > end) return null;
        final hi = _u32(d, p + 8);
        final lo = _u32(d, p + 12);
        size = hi * 0x100000000 + lo;
        body = p + 16;
      } else if (size == 0) {
        size = end - p;
      }
      if (size < 8 || p + size > end) return null;
      final boxEnd = p + size;

      if (type == 'covr') {
        final img = _mp4Covr(d, body, boxEnd);
        if (img != null) return img;
      } else if (type == 'meta') {
        final r = _walkBoxes(d, body + 4, boxEnd, depth + 1);
        if (r != null) return r;
      } else if (type == 'moov' ||
          type == 'udta' ||
          type == 'ilst' ||
          type == 'trak') {
        final r = _walkBoxes(d, body, boxEnd, depth + 1);
        if (r != null) return r;
      }
      p = boxEnd;
    }
    return null;
  }

  static Uint8List? _mp4Covr(Uint8List d, int start, int end) {
    var p = start;
    while (p + 8 <= end) {
      final size = _u32(d, p);
      final type = _ascii(d, p + 4, 4);
      if (type == 'data') {
        final dEnd = (p + size).clamp(0, end);
        // size + type + 版本标志(4) + 语言(4)
        final from = p + 16;
        if (from < dEnd) {
          final img = _image(d.sublist(from, dEnd));
          if (img != null) return img;
          // 有的写入器省掉了语言字段：往后找图片头
          for (var s = p + 8; s + 4 <= dEnd && s < p + 24; s++) {
            final maybe = _image(d.sublist(s, dEnd));
            if (maybe != null) return maybe;
          }
        }
      }
      if (size < 8) break;
      p += size;
    }
    return null;
  }

  /// 直接扫描 "covr"，再从它后面找 "data"（结构不标准时兜底）
  static Uint8List? _scanForCovr(Uint8List d) {
    for (var i = 4; i + 16 < d.length; i++) {
      if (d[i] == 0x63 &&
          d[i + 1] == 0x6F &&
          d[i + 2] == 0x76 &&
          d[i + 3] == 0x72) {
        final boxEnd = (i + _u32(d, i - 4)).clamp(0, d.length);
        final img = _mp4Covr(d, i + 4, boxEnd > i + 4 ? boxEnd : d.length);
        if (img != null) return img;
      }
    }
    return null;
  }

  // ---------- OGG ----------
  //
  // Vorbis / Opus 的封面藏在注释头的 METADATA_BLOCK_PICTURE 里，
  // 值是「FLAC PICTURE 结构」的 base64。

  static Uint8List? _fromOgg(Uint8List d) {
    const marker = 'METADATA_BLOCK_PICTURE=';
    final at = _indexOfAscii(d, marker);
    if (at < 0) return null;
    var p = at + marker.length;
    final buf = StringBuffer();
    while (p < d.length) {
      final c = d[p];
      final b64 = (c >= 0x30 && c <= 0x39) ||
          (c >= 0x41 && c <= 0x5A) ||
          (c >= 0x61 && c <= 0x7A) ||
          c == 0x2B ||
          c == 0x2F ||
          c == 0x3D;
      if (!b64) break;
      buf.writeCharCode(c);
      p++;
    }
    final s = buf.toString();
    if (s.length < 24) return null;
    try {
      final raw = base64.decode(base64.normalize(s));
      return _flacPicture(Uint8List.fromList(raw), 0, raw.length);
    } catch (_) {
      return null;
    }
  }

  // ---------- 工具 ----------

  static int _indexOfAscii(Uint8List d, String s) {
    final needle = s.codeUnits;
    outer:
    for (var i = 0; i + needle.length <= d.length; i++) {
      for (var j = 0; j < needle.length; j++) {
        if (d[i + j] != needle[j]) continue outer;
      }
      return i;
    }
    return -1;
  }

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
