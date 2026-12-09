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
/// 这里自己管目录（`<cache>/cpimg`）：文件名 = URL 的 64 位哈希（FNV-1a），
/// 读命中直接给文件，未命中才下载；每次下载后检查总大小，**超过 5GB 就按
/// 写入时间从旧到新删到 4GB**，保证「一直缓存、顶到 5G 回落到 4G」。
class ImageDiskCache {
  ImageDiskCache._();

  /// 上限 5GB
  static const int maxBytes = 5 * 1024 * 1024 * 1024;

  /// 触顶后回收到的目标大小 4GB
  static const int targetBytes = 4 * 1024 * 1024 * 1024;

  static const String _dirName = 'cpimg';
  static const String _partSuffix = '.part';

  static Directory? _dir;
  static final Map<String, Future<File>> _inflight = {};
  static bool _trimming = false;

  /// 复用一个 HttpClient：每个请求新建 client 会重新做一次 TCP + TLS 握手，
  /// 一屏缩略图就是几十次握手，在移动网络下非常致命。
  /// 复用之后连接保持 keep-alive，后续图片直接复用同一条连接。
  static HttpClient? _client;

  static HttpClient get _http => _client ??= HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..idleTimeout = const Duration(seconds: 45)
    ..maxConnectionsPerHost = 6
    ..autoUncompress = true;

  /// 同时下载的图片数：太多会互相抢带宽、也会把服务端打爆
  static final AsyncGate _gate = AsyncGate(5);

  static Future<Directory> dir() async {
    final cached = _dir;
    if (cached != null) return cached;
    final tmp = await getTemporaryDirectory();
    final d = Directory('${tmp.path}${Platform.pathSeparator}$_dirName');
    if (!await d.exists()) {
      await d.create(recursive: true);
    }
    _dir = d;
    return d;
  }

  /// 稳定哈希：同一 URL 跨进程 / 跨重启都映射到同一个文件名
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

  /// 未命中则下载并落盘（同一 URL 并发调用只下载一次）
  static Future<File> fetch(String url,
      {Map<String, String>? headers, String? key}) {
    final cacheKey = key ?? url;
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
          final resp = await req.close();
          if (resp.statusCode != HttpStatus.ok) {
            // 把响应体丢掉，避免连接因为没读完而无法复用
            await resp.drain<void>();
            throw Exception('HTTP ${resp.statusCode}');
          }
          final sink = part.openWrite();
          try {
            await resp.forEach(sink.add);
          } finally {
            await sink.flush();
            await sink.close();
          }
        });

        if (await part.length() == 0) {
          await part.delete();
          throw Exception('空文件');
        }
        if (await dest.exists()) {
          await dest.delete();
        }
        await part.rename(dest.path);
        // 落盘后检查容量：顶到 5G 就从最旧的删到 4G（不阻塞当前图片显示）
        unawaited(trim());
        return dest;
      } finally {
        _inflight.remove(cacheKey);
      }
    });
  }

  /// 超过 [maxBytes] 时按写入时间从旧到新删除，直到不高于 [targetBytes]
  static Future<void> trim() async {
    if (_trimming) return;
    _trimming = true;
    try {
      final d = await dir();
      final entries = <({File file, int size, DateTime time})>[];
      var total = 0;
      await for (final e in d.list()) {
        if (e is! File) continue;
        if (e.path.endsWith(_partSuffix)) continue; // 正在写的分片不动
        try {
          final st = await e.stat();
          total += st.size;
          entries.add((file: e, size: st.size, time: st.modified));
        } catch (_) {}
      }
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
    } catch (_) {
      // 清理失败不影响正常显示，下次再试
    } finally {
      _trimming = false;
    }
  }

  /// 当前占用字节数（设置页展示用）
  static Future<int> size() async {
    try {
      final d = await dir();
      var total = 0;
      await for (final e in d.list()) {
        if (e is File && !e.path.endsWith(_partSuffix)) {
          try {
            total += await e.length();
          } catch (_) {}
        }
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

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
    return freed;
  }
}
