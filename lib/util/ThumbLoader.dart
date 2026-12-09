import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/util/AsyncGate.dart';
import 'package:cloudpavilion/util/ImageDiskCache.dart';

/// 缩略图字节加载器：**一个 URI 一条链，永远只返回字节或 null**。
///
/// 这一层是从零重写的，目的就是不让「图片没出来」再变成玄学：
/// 1. 只有一套状态——内存缓存 / 磁盘缓存 / 直链 / 下载，全部收口在这里，
///    UI 层只问「给我这个 URI 的字节」，拿不到就是 null，不存在「结果没人
///    接手所以永远挂着」的情况；
/// 2. 任何异常都在这里吞掉并返回 null，**绝不把异常抛进 build**；
/// 3. 同一个 URI 的并发请求合并成一个真实请求，页面预热、网格、列表撞在
///    一起也只打一次服务端；
/// 4. 内存缓存按**总字节数**封顶（24MB），只存缩略图这种小图，
///    不会因为原图兜底把整机内存拖爆。
class ThumbLoader {
  ThumbLoader._();

  /// 同时进行的「取直链 + 下载」任务数。
  /// 缩略图是一次一图的小请求，6 个并发足够跑满首屏，又不会把服务端打爆。
  static final AsyncGate _gate = AsyncGate(6);

  /// 内存缓存（插入序 = LRU 近似），按总字节数封顶
  static final Map<String, Uint8List> _mem = {};
  static int _memBytes = 0;
  static const int _memLimit = 24 * 1024 * 1024;

  /// 同一 URI 的在途请求
  static final Map<String, Future<Uint8List?>> _inflight = {};

  /// 命中内存就直接给（同步，用于首帧渲染）
  static Uint8List? peek(String uri) => _mem[uri];

  static void _put(String uri, Uint8List b) {
    if (b.isEmpty) return;
    final old = _mem.remove(uri);
    if (old != null) _memBytes -= old.length;
    _mem[uri] = b;
    _memBytes += b.length;
    while (_memBytes > _memLimit && _mem.length > 1) {
      final k = _mem.keys.first;
      final v = _mem.remove(k);
      if (v != null) _memBytes -= v.length;
    }
  }

  /// 丢掉某个 URI 的内存与磁盘缓存（解码失败 / 直链过期时用）
  static Future<void> invalidate(String uri) async {
    final old = _mem.remove(uri);
    if (old != null) _memBytes -= old.length;
    try {
      await ImageDiskCache.remove('', key: 'thumb:$uri');
    } catch (_) {}
  }

  static Future<Uint8List?> load(
    String uri, {
    void Function(double progress)? onProgress,
    bool force = false,
  }) {
    if (uri.isEmpty) return Future.value(null);
    if (!force) {
      final hit = _mem[uri];
      if (hit != null) {
        onProgress?.call(1);
        return Future.value(hit);
      }
    } else {
      final old = _mem.remove(uri);
      if (old != null) _memBytes -= old.length;
    }
    final running = _inflight[uri];
    if (running != null) return running;

    late final Future<Uint8List?> f;
    f = _gate
        .run(() => _fetch(uri, onProgress))
        .catchError((Object _) => null)
        .whenComplete(() => _inflight.remove(uri));
    _inflight[uri] = f;
    return f;
  }

  /// 真正的加载流程：磁盘 → 直链 → 下载。失败一律返回 null。
  static Future<Uint8List?> _fetch(
    String uri,
    void Function(double)? onProgress,
  ) async {
    final key = 'thumb:$uri';

    // 1) 磁盘命中（重进目录 / 切视图都不必走网络）
    try {
      final hit = await ImageDiskCache.get('', key: key);
      if (hit != null) {
        final b = await _read(hit);
        if (b != null && b.isNotEmpty) {
          _put(uri, b);
          onProgress?.call(1);
          return b;
        }
        // 缓存里是坏文件（旧版本留下的 HTML 错误页等）：剔掉重下
        await ImageDiskCache.remove('', key: key);
      }
    } catch (_) {}

    // 2) 取直链
    String? url;
    try {
      url = await FileApi.getThumbnailUrl(uri);
    } catch (_) {
      url = null;
    }
    if (url == null || url.isEmpty) return null;

    // 3) 下载
    try {
      final file = await ImageDiskCache.fetch(
        url,
        key: key,
        onProgress: (got, total) {
          if (total == null || total <= 0) return;
          final p = (got / total).clamp(0.0, 1.0).toDouble();
          onProgress?.call(p);
        },
      );
      final b = await _read(file);
      if (b == null || b.isEmpty) return null;
      _put(uri, b);
      onProgress?.call(1);
      return b;
    } on HttpStatusException catch (e) {
      // 直链过期：换一条新的，下次调用自然就拿到了
      if (e.isLinkExpired) {
        try {
          await FileApi.invalidateThumbUrl(uri);
        } catch (_) {}
      }
      try {
        await ImageDiskCache.remove(url, key: key);
      } catch (_) {}
      return null;
    } catch (_) {
      return null;
    }
  }

  static Future<Uint8List?> _read(File f) async {
    try {
      if (!await f.exists()) return null;
      return await f.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  /// 切账号 / 清缓存时整体重置
  static void reset() {
    _mem.clear();
    _memBytes = 0;
    _inflight.clear();
  }
}
