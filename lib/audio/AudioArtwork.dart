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

/// 一次封面提取的结果（[note] 是给人看的诊断信息）
class ArtworkResult {
  const ArtworkResult(this.image, this.note);

  final ArtworkImage? image;
  final String note;

  bool get hasImage => image != null;
}

/// 内嵌封面（专辑图）提取与缓存。
///
/// 服务端的缩略图接口对音频经常给不出封面，而音频文件自己通常带着专辑图。
/// 这里用 HTTP **Range** 只取文件头几百 KB，解析标签里的封面，把图片落盘复用
/// —— 不必下载整首歌，也不会每次播放都重新请求。
///
/// 设计要点（这几条都是踩过坑之后定下来的）：
/// - **只有确认过「文件里真的没有封面」才写负缓存**。以前只要一次请求失败
///   （断网、直链 403、服务器返回登录页）就记成「无封面」，那首歌的封面就
///   永久消失了；现在必须「字节看起来是音频 + 标签已完整读到」才落 `.none`。
/// - 缓存 key 带版本号：老版本留下的错误负缓存自动失效。
/// - Range 不生效 / 被拒时退回普通 GET 只读开头一段。
/// - 标签比第一段长时按 ID3 头里声明的长度精确续取（大图不再漏）。
/// - MP4 的 moov 在文件末尾时，再从**尾部**取一段。
class AudioArtwork {
  AudioArtwork._();

  /// 第一段请求大小：绝大多数 ID3 标签 + 封面都在前 384KB 内
  static const int _firstChunk = 384 * 1024;

  /// 单次最多读到 16MB：再大就不是「取封面」该付的代价了
  static const int _maxChunk = 16 * 1024 * 1024;

  /// MP4 / M4A 从末尾回看的大小（moov 可能在尾部）
  static const int _tailChunk = 768 * 1024;

  /// 缓存格式版本：换实现时 +1，旧缓存自然失效
  static const String _cacheVersion = 'v2';

  /// 可注入的直链解析（测试用；默认走 FileApi）
  static Future<String> Function(String uri)? resolveUrl;

  /// 可注入的缓存目录（测试用；默认取临时目录）
  static Future<Directory> Function()? dirOverride;

  static final Map<String, Future<ArtworkResult>> _inflight =
      <String, Future<ArtworkResult>>{};

  static Future<Directory>? _dirFuture;

  static Future<Directory> _dir() {
    final override = dirOverride;
    if (override != null) return override();
    return _dirFuture ??= () async {
      final tmp = await getTemporaryDirectory();
      final d = Directory('${tmp.path}${Platform.pathSeparator}audio_art');
      if (!await d.exists()) await d.create(recursive: true);
      return d;
    }();
  }

  /// 取封面（带内存去重与磁盘缓存）。没有内嵌封面返回 null。
  static Future<ArtworkImage?> of(String uri) async => (await probe(uri)).image;

  /// 通知栏用：只要能拿到，就返回缓存文件路径
  static Future<String?> pathOf(String uri) async => (await of(uri))?.path;

  /// 带诊断信息的取封面
  static Future<ArtworkResult> probe(String uri) {
    final running = _inflight[uri];
    if (running != null) return running;
    final f = _load(uri);
    _inflight[uri] = f;
    return f.whenComplete(() => _inflight.remove(uri));
  }

  static String _key(String uri) {
    var h = 1469598103934665603;
    for (final c in uri.codeUnits) {
      h ^= c;
      h = (h * 1099511628211) & 0x7FFFFFFFFFFFFFFF;
    }
    return '${_cacheVersion}_${h.toRadixString(16)}';
  }

  static Future<ArtworkResult> _load(String uri) async {
    Directory dir;
    try {
      dir = await _dir();
    } catch (e) {
      return const ArtworkResult(null, '缓存目录不可用');
    }
    final sep = Platform.pathSeparator;
    final key = _key(uri);
    final cacheFile = File('${dir.path}$sep$key.img');
    final noneFile = File('${dir.path}$sep$key.none');

    if (await cacheFile.exists()) {
      try {
        final b = await cacheFile.readAsBytes();
        if (b.isNotEmpty) {
          return ArtworkResult(ArtworkImage(b, cacheFile.path), '本地缓存');
        }
      } catch (_) {}
    }
    if (await noneFile.exists()) {
      return const ArtworkResult(null, '已确认该文件没有内嵌封面（缓存）');
    }

    String url;
    try {
      final r = resolveUrl;
      url = r != null
          ? await r(uri)
          : await FileApi.getDownloadUrl(uri, download: false);
    } catch (e) {
      return ArtworkResult(null, '取直链失败：$e');
    }
    if (url.isEmpty) return const ArtworkResult(null, '直链为空');

    var note = '未找到内嵌封面';
    Uint8List? img;
    Uint8List? got;

    // ---- 第 1 段：文件头 ----
    got = await _head(url, _firstChunk);
    if (got == null) {
      return const ArtworkResult(null, '读取文件头失败（网络 / 403 / 超时）');
    }
    if (!ArtworkParser.looksLikeAudio(got)) {
      // 不是音频字节（多半是错误页 / 登录跳转）：绝不能记负缓存
      return ArtworkResult(null, '返回内容不是音频（${got.length} 字节，可能是错误页）');
    }
    img = ArtworkParser.parse(got);

    // ---- 第 2 段：ID3 标签没读完，按声明的长度补齐 ----
    if (img == null) {
      final total = ArtworkParser.totalTagSize(got);
      if (total != null && total > got.length) {
        final want = total.clamp(got.length * 2, _maxChunk);
        final more = await _head(url, want);
        if (more != null && more.length > got.length) {
          got = more;
          img = ArtworkParser.parse(more);
        }
        if (img == null) {
          note = '标签已读完，里面没有图片帧（标签 ${total ~/ 1024}KB）';
        }
      }
    }

    // ---- 第 3 段：MP4 的 moov 可能在文件尾 ----
    if (img == null && got.length >= 12 && _isMp4(got)) {
      final tail = await _tail(url, _tailChunk);
      if (tail != null && tail.isNotEmpty) {
        img = ArtworkParser.parse(tail);
        if (img == null) note = 'M4A/MP4 文件头与文件尾都没有 covr';
      }
    }

    if (img == null || img.isEmpty) {
      // 只有「确定读全了、且确实是音频」才记负缓存
      final complete = !ArtworkParser.needsMore(got);
      if (complete) {
        try {
          await noneFile.writeAsBytes(const <int>[], flush: true);
        } catch (_) {}
      }
      return ArtworkResult(null, note);
    }

    try {
      await cacheFile.writeAsBytes(img, flush: true);
      return ArtworkResult(ArtworkImage(img, cacheFile.path), '内嵌封面 ${img.length ~/ 1024}KB');
    } catch (_) {
      return ArtworkResult(ArtworkImage(img, cacheFile.path), '内嵌封面 ${img.length ~/ 1024}KB（未落盘）');
    }
  }

  static bool _isMp4(Uint8List d) =>
      d.length >= 12 && d[4] == 0x66 && d[5] == 0x74 && d[6] == 0x79 && d[7] == 0x70;

  /// 取文件开头 [len] 字节。
  ///
  /// 先按 Range 取；服务器不支持 / 拒绝 Range 时退回普通 GET，边读边截断。
  static Future<Uint8List?> _head(String url, int len) async {
    final ranged = await _get(url, len, range: true);
    if (ranged != null) return ranged;
    return _get(url, len, range: false);
  }

  /// 取文件**末尾** [len] 字节（MP4 的 moov 常在尾部）。
  static Future<Uint8List?> _tail(String url, int len) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=-$len');
      req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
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

  static Future<Uint8List?> _get(String url, int len,
      {required bool range}) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(Uri.parse(url));
      if (range) req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-${len - 1}');
      req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final resp = await req.close();
      if (resp.statusCode >= 400) return null;
      final out = BytesBuilder(copy: false);
      var got = 0;
      await for (final chunk in resp) {
        out.add(chunk);
        got += chunk.length;
        if (got >= len) break;
      }
      final bytes = out.takeBytes();
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// 丢掉某个文件的缓存（包括「没有封面」的结论），下次重新解析
  static Future<void> invalidate(String uri) async {
    _inflight.remove(uri);
    try {
      final dir = await _dir();
      final sep = Platform.pathSeparator;
      final key = _key(uri);
      for (final ext in const ['img', 'none']) {
        final f = File('${dir.path}$sep$key.$ext');
        if (await f.exists()) {
          try {
            await f.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  /// 测试 / 清缓存
  static void reset() {
    _inflight.clear();
    _dirFuture = null;
    resolveUrl = null;
    dirOverride = null;
  }
}
