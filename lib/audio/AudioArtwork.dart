import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/audio/ArtworkParser.dart';

/// 一张内嵌封面（字节 + 已落盘的文件路径）
class ArtworkImage {
  const ArtworkImage(this.bytes, this.path);

  final Uint8List bytes;

  /// 缓存文件路径：系统媒体通知栏需要 `file://` URI 显示封面
  final String path;
}

/// 内嵌封面（专辑图）提取与缓存。
///
/// 服务端的缩略图接口对音频经常给不出封面，而 MP3/FLAC 自己通常带着专辑图。
/// 这里用 HTTP **Range** 只取文件头几百 KB，解析 ID3v2 APIC / FLAC PICTURE，
/// 把图片落盘复用 —— 不必下载整首歌，也不会每次播放都重新请求。
class AudioArtwork {
  AudioArtwork._();

  /// 第一段请求大小：绝大多数 ID3 标签 + 封面都在前 384KB 内
  static const int _firstChunk = 384 * 1024;

  /// 兜底：标签很大时再取到 2MB
  static const int _secondChunk = 2 * 1024 * 1024;

  static final Map<String, Future<ArtworkImage?>> _inflight =
      <String, Future<ArtworkImage?>>{};

  static Future<Directory>? _dirFuture;

  static Future<Directory> _dir() {
    return _dirFuture ??= () async {
      final tmp = await getTemporaryDirectory();
      final d = Directory('${tmp.path}${Platform.pathSeparator}audio_art');
      if (!await d.exists()) await d.create(recursive: true);
      return d;
    }();
  }

  /// 取封面（带内存去重与磁盘缓存）。没有内嵌封面返回 null。
  static Future<ArtworkImage?> of(String uri) {
    final running = _inflight[uri];
    if (running != null) return running;
    final f = _load(uri);
    _inflight[uri] = f;
    return f.whenComplete(() => _inflight.remove(uri));
  }

  /// 通知栏用：只要能拿到，就返回缓存文件路径
  static Future<String?> pathOf(String uri) async => (await of(uri))?.path;

  static Future<ArtworkImage?> _load(String uri) async {
    final dir = await _dir();
    final key = _hash(uri);
    final hit = File('${dir.path}${Platform.pathSeparator}$key.img');
    if (await hit.exists()) {
      try {
        final b = await hit.readAsBytes();
        if (b.isNotEmpty) return ArtworkImage(b, hit.path);
      } catch (_) {}
    }
    // 上次确认过「这个文件没有内嵌封面」：不必每次都去拉一遍文件头
    final none = File('${dir.path}${Platform.pathSeparator}$key.none');
    if (await none.exists()) return null;

    Uint8List? img;
    try {
      final url = await FileApi.getDownloadUrl(uri, download: false);
      var head = await _head(url, _firstChunk);
      if (head != null) {
        img = ArtworkParser.parse(head);
        // 标签比读到的长、里面又没找到封面：再取一段（封面在标签更后面）
        if (img == null && ArtworkParser.needsMore(head)) {
          final more = await _head(url, _secondChunk);
          if (more != null) img = ArtworkParser.parse(more);
        }
      }
    } catch (_) {
      // 网络失败不缓存「没有封面」：下次播放还能再试
      return null;
    }

    if (img == null || img.isEmpty) {
      try {
        await none.writeAsBytes(const <int>[]);
      } catch (_) {}
      return null;
    }
    try {
      await hit.writeAsBytes(img, flush: true);
      return ArtworkImage(img, hit.path);
    } catch (_) {
      return ArtworkImage(img, hit.path);
    }
  }

  /// 取文件开头 [len] 字节。服务端不支持 Range 时会返回整段，截断即可。
  static Future<Uint8List?> _head(String url, int len) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-${len - 1}');
      final resp = await req.close();
      if (resp.statusCode >= 400) return null;
      final out = BytesBuilder(copy: false);
      var got = 0;
      await for (final chunk in resp) {
        out.add(chunk);
        got += chunk.length;
        if (got >= len) break;
      }
      return out.takeBytes();
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// FNV-1a 64：稳定、短，够用来当缓存文件名
  static String _hash(String s) {
    var h = 1469598103934665603;
    for (final c in s.codeUnits) {
      h ^= c;
      h = (h * 1099511628211) & 0x7FFFFFFFFFFFFFFF;
    }
    return h.toRadixString(16);
  }

  /// 测试 / 清缓存
  static void reset() {
    _inflight.clear();
    _dirFuture = null;
  }
}
