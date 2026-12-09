import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'package:cloudpavilion/util/AsyncGate.dart';

/// 图片（缩略图 / 封面）磁盘缓存：**按字节数**做 LRU，而不是按条数。
///
/// 为什么不直接用 flutter_cache_manager：它只按「对象个数 + 过期天数」淘汰
/// （默认才 200 个、30 天），撑不到 5G；而且外部删文件会留下失效索引，
/// 下次命中会拿到一个不存在的 File，缩略图就变成破图。
///
/// 这里自己管目录（`<cache>/cpimg`）：文件名 = key 的 64 位哈希（FNV-1a），
/// 读命中直接给文件，未命中才下载；每次下载后检查总大小，**超过 5GB 就按
/// 写入时间从旧到新删到 4GB**，保证「一直缓存、顶到 5G 回落到 4G」。
///
/// 三个容易踩的坑（曾经导致「一屏缩略图全部不出来 / 列表卡住」）：
/// 1. **每个请求都要有硬超时**。HttpClient 的 connectionTimeout 只管建连，
///    body 读到一半卡住是没有任何超时的，几个卡死的连接就能把闸门名额占满，
///    此后所有图片永久排队；
/// 2. **落盘前必须校验是不是图片**。网关偶尔会以 200 返回一段 HTML 错误页，
///    按旧逻辑会当成图片存进缓存，之后每次都命中这个「假图片」，
///    解码失败又不删，这张图就永远显示不出来；
/// 3. **不能每下载一张就扫一遍缓存目录**。缓存上万个文件时，一次全目录
///    stat 就是上万次系统调用，几十张图同时落盘会把界面拖到卡顿。
///    改成内存记账，只在超过上限时才真正清理，且限制清理频率。
class ImageDiskCache {
  ImageDiskCache._();

  /// 上限 5GB
  static const int maxBytes = 5 * 1024 * 1024 * 1024;

  /// 触顶后回收到的目标大小 4GB
  static const int targetBytes = 4 * 1024 * 1024 * 1024;

  static const String _dirName = 'cpimg';
  static const String _partSuffix = '.part';

  /// 建连上限。家用带宽 + 弱服务端，握手慢一点是常态，给 20 秒。
  static const Duration _connectTimeout = Duration(seconds: 20);

  /// 等首个响应字节的上限。服务端可能正在现场生成缩略图（尤其机械硬盘），
  /// 这里必须给得足够宽 —— 提前放弃只会把「马上就好的请求」变成失败重来。
  static const Duration _responseTimeout = Duration(seconds: 180);

  /// **卡死判定**（不是总时长）：连续这么久没收到任何字节才认为连接死了。
  /// 只要数据还在慢慢流，就永远不掐断 —— 慢是正常的，不动才是故障。
  static const Duration _stallTimeout = Duration(seconds: 60);

  /// 缓存目录：**缓存的是 Future 而不是结果**。
  ///
  /// 首次进目录时一屏几十个缩略图会同时走到这里，若只缓存结果，第一个请求
  /// 还没返回时其余几十个都会各自再 `getTemporaryDirectory()` 一次——几十次
  /// 平台通道往返，主线程被拖住，缩略图就"要等一会儿才出"。
  static Future<Directory>? _dirFuture;
  static final Map<String, Future<File>> _inflight = {};
  static bool _trimming = false;
  static int _lastTrimAt = 0;

  /// 缓存目录当前占用的字节数（内存记账，避免每次落盘都全目录扫描）
  static int _totalBytes = 0;
  static Future<void>? _sizeLoad;

  /// 复用一个 HttpClient：每个请求新建 client 会重新做一次 TCP + TLS 握手，
  /// 一屏缩略图就是几十次握手，在移动网络下非常致命。
  /// 复用之后连接保持 keep-alive，后续图片直接复用同一条连接。
  static HttpClient? _client;

  static HttpClient get _http => _client ??= HttpClient()
    ..connectionTimeout = _connectTimeout
    ..idleTimeout = const Duration(seconds: 45)
    ..maxConnectionsPerHost = 16
    ..autoUncompress = true;

  /// 同时下载的图片数。
  ///
  /// 原来是 4 并发 + 70ms 匀速放行，服务端缩略图还会偶发 503；现在服务端已经
  /// 扩容修好（4 worker / 2GB / 去限流），瓶颈已经不在服务端，而在客户端的
  /// 排队节奏上。放宽到 10 并发、去掉间隔，接近浏览器对同一域名的并发水平。
  /// 同时下载数。服务端（自建、可能跑在机械硬盘上）更怕并发压满，
  /// 6 个足够让首屏一张张出图；排队不设上限，等多久都行。
  /// 略大于上层并发（6 + 预览 2），保证下载不会在上层已经排队后又等一次
  static final AsyncGate _gate = AsyncGate(10, queueTimeout: null);

  static Future<Directory> dir() {
    return _dirFuture ??= () async {
      final tmp = await getTemporaryDirectory();
      final d = Directory('${tmp.path}${Platform.pathSeparator}$_dirName');
      if (!await d.exists()) {
        await d.create(recursive: true);
      }
      return d;
    }();
  }

  /// 稳定哈希：同一 key 跨进程 / 跨重启都映射到同一个文件名
  static String keyOf(String url) {
    var h = 0xcbf29ce484222325;
    for (final c in url.codeUnits) {
      h ^= c;
      h = h * 0x100000001b3;
    }
    return h.toUnsigned(64).toRadixString(16).padLeft(16, '0');
  }

  /// 命中则直接返回本地文件（不校验过期：图片内容由 URI 决定，变了就是新 URL）
  static Future<File?> get(String url, {String? key}) async {
    try {
      final d = await dir();
      final f = File('${d.path}${Platform.pathSeparator}${keyOf(key ?? url)}');
      if (await f.exists() && await f.length() > 0) return f;
    } catch (_) {}
    return null;
  }

  /// 未命中则下载并落盘（同一 key 并发调用只下载一次）
  ///
  /// [expectImage] 为 true 时校验文件头，不是图片（HTML 错误页等）就丢弃并抛错，
  /// 绝不落进缓存，避免「永久破图」。
  static final Map<String, void Function(int received, int? total)> _progress =
      {};

  static Future<File> fetch(
    String url, {
    Map<String, String>? headers,
    String? key,
    bool expectImage = true,
    void Function(int received, int? total)? onProgress,
  }) {
    final cacheKey = key ?? url;
    // 同一 key 并发下载时只有一个真实请求，进度回调挂在共用的槽位上：
    // 后来者覆盖前者即可（缩略图格子一屏只显示一条线，不需要广播）。
    if (onProgress != null) _progress[cacheKey] = onProgress;
    return _inflight.putIfAbsent(cacheKey, () async {
      try {
        final d = await dir();
        final name = keyOf(cacheKey);
        final dest = File('${d.path}${Platform.pathSeparator}$name');
        final part = File('${dest.path}$_partSuffix');
        if (await part.exists()) {
          try {
            await part.delete();
          } catch (_) {}
        }

        final client = _http;
        await _gate.run(() async {
          final req = await client.getUrl(Uri.parse(url));
          headers?.forEach((k, v) => req.headers.set(k, v));
          final resp = await req.close().timeout(_responseTimeout);
          if (resp.statusCode != HttpStatus.ok) {
            // 把响应体丢掉，避免连接因为没读完而无法复用
            await resp.drain<void>();
            throw HttpStatusException(resp.statusCode);
          }
          final sink = part.openWrite();
          final total = resp.contentLength > 0 ? resp.contentLength : null;
          var received = 0;
          // 卡死看门狗：每收到一块就重置。只有「一段时间一个字节都没有」
          // 才掐断；慢慢下多久都行（机械硬盘/家宽就是这样）。
          var stalled = false;
          Timer? stall;
          void bumpStall() {
            stall?.cancel();
            stall = Timer(_stallTimeout, () {
              stalled = true;
              req.abort();
            });
          }

          bumpStall();
          try {
            await resp.forEach((chunk) {
              sink.add(chunk);
              received += chunk.length;
              bumpStall();
              try {
                _progress[cacheKey]?.call(received, total);
              } catch (_) {}
            });
          } catch (e) {
            if (stalled) {
              throw TimeoutException('连接长时间没有数据', _stallTimeout);
            }
            rethrow;
          } finally {
            stall?.cancel();
            try {
              await sink.flush();
            } catch (_) {}
            try {
              await sink.close();
            } catch (_) {}
          }
        });

        // 校验：空文件 / 非图片（网关 200 + HTML 错误页）一律丢弃
        final size = await part.length();
        if (size == 0) {
          try {
            await part.delete();
          } catch (_) {}
          throw const FormatException('空文件');
        }
        if (expectImage && !await _looksLikeImage(part)) {
          try {
            await part.delete();
          } catch (_) {}
          throw const FormatException('不是图片数据');
        }
        if (await dest.exists()) {
          final old = await dest.length().catchError((Object _) => 0);
          try {
            await dest.delete();
            _totalBytes -= old;
          } catch (_) {}
        }
        await part.rename(dest.path);
        _totalBytes += size;
        // 只在真的超过上限时才清理，且 30 秒内不重复扫描
        if (_totalBytes > maxBytes) unawaited(trim());
        return dest;
      } finally {
        _inflight.remove(cacheKey);
        _progress.remove(cacheKey);
      }
    });
  }

  /// 删除某个 key 的缓存文件（缩略图直链失效 / 解码失败时用）
  static Future<void> remove(String url, {String? key}) async {
    try {
      final d = await dir();
      final f = File('${d.path}${Platform.pathSeparator}${keyOf(key ?? url)}');
      if (await f.exists()) {
        final old = await f.length().catchError((Object _) => 0);
        await f.delete();
        _totalBytes -= old;
      }
    } catch (_) {}
  }

  /// 读文件头判断是不是图片（JPEG / PNG / GIF / WEBP / BMP / HEIC / AVIF）
  static Future<bool> _looksLikeImage(File f) async {
    RandomAccessFile? raf;
    try {
      raf = await f.open();
      final head = await raf.read(16);
      if (head.length < 4) return false;
      // JPEG
      if (head[0] == 0xFF && head[1] == 0xD8) return true;
      // PNG
      if (head[0] == 0x89 && head[1] == 0x50 && head[2] == 0x4E) return true;
      // GIF
      if (head[0] == 0x47 && head[1] == 0x49 && head[2] == 0x46) return true;
      // BMP
      if (head[0] == 0x42 && head[1] == 0x4D) return true;
      // WEBP: RIFF....WEBP
      if (head.length >= 12 &&
          head[0] == 0x52 &&
          head[1] == 0x49 &&
          head[2] == 0x46 &&
          head[3] == 0x46) {
        return true;
      }
      // HEIC / AVIF: ....ftyp
      if (head.length >= 12 &&
          head[4] == 0x66 &&
          head[5] == 0x74 &&
          head[6] == 0x79 &&
          head[7] == 0x70) {
        return true;
      }
      // 其它未知头：只要不是纯文本就交给解码器兜底（有些格式前缀不固定，别误杀）
      // 纯文本（HTML 错误页 / JSON 错误体）一律拒绝，否则会在缓存里留下
      // 一个「永远解不开」的文件，这张图就再也显示不出来了。
      for (var i = 0; i < head.length; i++) {
        final b = head[i];
        final printable = b == 0x09 || b == 0x0A || b == 0x0D ||
            (b >= 0x20 && b <= 0x7E);
        if (!printable) return true;
      }
      return false;
    } catch (_) {
      return true;
    } finally {
      try {
        await raf?.close();
      } catch (_) {}
    }
  }

  /// 统计目录总大小（进程内只扫一次，之后靠内存记账）
  static Future<int> _ensureTotalLoaded() async {
    if (_sizeLoad != null) {
      await _sizeLoad;
      return _totalBytes;
    }
    _sizeLoad = () async {
      try {
        final d = await dir();
        var total = 0;
        await for (final e in d.list()) {
          if (e is! File || e.path.endsWith(_partSuffix)) continue;
          try {
            total += await e.length();
          } catch (_) {}
        }
        _totalBytes = total;
      } catch (_) {}
    }();
    await _sizeLoad;
    return _totalBytes;
  }

  /// 超过 [maxBytes] 时按写入时间从旧到新删除，直到不高于 [targetBytes]。
  ///
  /// 只在内存记账超过上限时调用，且 30 秒内最多真正清理一次，
  /// 避免「每落一张图就扫一遍上万个文件」把界面拖卡。
  static Future<void> trim() async {
    if (_trimming) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastTrimAt < 30000) return;
    _trimming = true;
    _lastTrimAt = now;
    try {
      await _ensureTotalLoaded();
      final d = await dir();
      final entries = <({File file, int size, DateTime time})>[];
      var total = 0;
      final staleBefore = DateTime.now().subtract(const Duration(minutes: 10));
      await for (final e in d.list()) {
        if (e is! File) continue;
        if (e.path.endsWith(_partSuffix)) {
          // 下载失败留下的分片：超过 10 分钟的直接清掉，避免越积越多
          try {
            final st = await e.stat();
            if (st.modified.isBefore(staleBefore)) await e.delete();
          } catch (_) {}
          continue; // 正在写的分片不动
        }
        try {
          final st = await e.stat();
          total += st.size;
          entries.add((file: e, size: st.size, time: st.modified));
        } catch (_) {}
      }
      _totalBytes = total;
      if (total <= maxBytes) return;
      entries.sort((a, b) => a.time.compareTo(b.time));
      var current = total;
      for (final it in entries) {
        if (current <= targetBytes) break;
        try {
          await it.file.delete();
          current -= it.size;
        } catch (_) {}
      }
      _totalBytes = current;
    } catch (_) {
      // 清理失败不影响正常显示，下次再试
    } finally {
      _trimming = false;
    }
  }

  /// 当前占用字节数（设置页展示用）
  static Future<int> size() async => _ensureTotalLoaded();

  /// 清空图片缓存
  static Future<int> clear() async {
    var freed = 0;
    try {
      final d = await dir();
      await for (final e in d.list()) {
        if (e is File) {
          try {
            freed += await e.length();
            await e.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
    _totalBytes = 0;
    return freed;
  }
}

/// 下载返回非 200 时抛出，带上状态码，便于上层区分「直链过期(403/404)」
/// 与「服务端忙(5xx)」，前者要重新取直链、后者只要重试。
class HttpStatusException implements Exception {
  const HttpStatusException(this.statusCode);

  final int statusCode;

  /// 直链本身失效：需要重新申请一条新直链
  bool get isLinkExpired =>
      statusCode == 401 || statusCode == 403 || statusCode == 404;

  @override
  String toString() => 'HTTP $statusCode';
}
