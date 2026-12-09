import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/exception/BusinessException.dart';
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
  ///
  /// 从 6 提到 10：进出目录时上一个目录可能还有几张在飞（它们不会因为页面
  /// 销毁而中止），6 个名额被占满时新目录的图就要在队列里干等 —— 表现就是
  /// 「刚进文件夹一片图标，过几秒/切一下视图才出来」。多给几个名额后，
  /// 新目录的图基本能立刻拿到名额。
  ///
  /// 排队上限也收紧到 8 秒：等太久不如早点失败、交给下一轮重试。
  /// 同时在飞的任务数。服务端弱（自建 / 机械硬盘）就别一次压十个，
  /// 6 个让它一张张来；排队**不设上限**，等多久都行。
  static final AsyncGate _gate = AsyncGate(6, queueTimeout: null);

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
    void Function(int received, int? total)? onProgress,
    void Function(String reason)? onFail,
    bool force = false,
  }) {
    if (uri.isEmpty) return Future.value(null);
    if (!force) {
      final hit = _mem[uri];
      if (hit != null) {
        onProgress?.call(hit.length, hit.length);
        return Future.value(hit);
      }
    } else {
      final old = _mem.remove(uri);
      if (old != null) _memBytes -= old.length;
    }
    final running = _inflight[uri];
    if (running != null) return running;

    late final Future<Uint8List?> f;
    // 兜底超时：闸门排队 + 下载最长给 25 秒。超时这条在途记录必须清掉，
    // 否则后面每一次请求都会拿到这个已经死掉的 Future，这个 URI 就永久卡住
    // （「退出重进也不行」的那种）。
    // 这里**不加总时长超时**：慢是允许的，只有「连接真的不动了」才失败，
    // 那个判断在下载层（卡死看门狗）和接口层（Dio 超时）各自负责。
    f = _gate
        .run(() => _fetch(uri, onProgress, onFail))
        .catchError((Object _) => null)
        .whenComplete(() => _inflight.remove(uri));
    _inflight[uri] = f;
    return f;
  }

  /// 真正的加载流程：磁盘 → 直链 → 下载。失败一律返回 null。
  static Future<Uint8List?> _fetch(
    String uri,
    void Function(int received, int? total)? onProgress,
    void Function(String reason)? onFail,
  ) async {
    final key = 'thumb:$uri';

    // 1) 磁盘命中（重进目录 / 切视图都不必走网络）
    try {
      final hit = await ImageDiskCache.get('', key: key);
      if (hit != null) {
        final b = await _read(hit);
        if (b != null && b.isNotEmpty) {
          _put(uri, b);
          onProgress?.call(b.length, b.length);
          return b;
        }
        // 缓存里是坏文件（旧版本留下的 HTML 错误页等）：剔掉重下
        await ImageDiskCache.remove('', key: key);
      }
    } catch (_) {}

    // 2) 取直链（服务端可能正在现场转码，最长等 60 秒）
    String? url;
    try {
      url = await FileApi.getThumbnailUrl(uri);
    } catch (e) {
      onFail?.call(_reasonOf(e, '取缩略图失败'));
      url = null;
    }
    if (url == null || url.isEmpty) {
      onFail?.call('服务端没有给出缩略图');
      return null;
    }

    // 3) 下载
    try {
      final file = await ImageDiskCache.fetch(
        url,
        key: key,
        onProgress: (got, total) => onProgress?.call(got, total),
      );
      final b = await _read(file);
      if (b == null || b.isEmpty) {
        onFail?.call('读到的是空文件');
        return null;
      }
      _put(uri, b);
      onProgress?.call(b.length, b.length);
      return b;
    } on HttpStatusException catch (e) {
      // 直链过期：换一条新的，下次调用自然就拿到了
      if (e.isLinkExpired) {
        try {
          await FileApi.invalidateThumbUrl(uri);
        } catch (_) {}
        onFail?.call('直链过期');
      } else {
        onFail?.call('下载失败 HTTP ${e.statusCode}');
      }
      try {
        await ImageDiskCache.remove(url, key: key);
      } catch (_) {}
      return null;
    } catch (e) {
      onFail?.call(_reasonOf(e, '下载失败'));
      return null;
    }
  }

  /// 把异常翻成一句能看的原因（也用于决定要不要继续重试）
  static String _reasonOf(Object e, String fallback) {
    // 业务码失败（服务端明确说「这个文件没有缩略图」）要能识别成确定性失败，
    // 否则会白白重试四轮
    if (e is BusinessException) return 'HTTP ${e.code}';
    final s = e.toString();
    if (s.contains('TimeoutException') || s.contains('超时')) return '超时';
    if (s.contains('不是图片')) return '返回的不是图片';
    if (s.contains('空文件')) return '空文件';
    final m = RegExp(r'HTTP (\d{3})').firstMatch(s);
    if (m != null) return '${fallback} HTTP ${m.group(1)}';
    return fallback;
  }

  static Future<Uint8List?> _read(File f) async {
    try {
      if (!await f.exists()) return null;
      return await f.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  /// 放弃某个 URI 的在途登记。
  ///
  /// 请求本身没法强杀（可能在闸门里排着），但必须把「在途」这条记录摘掉：
  /// 否则后续每次 load 都会直接拿到那个可能永远不完成的 Future。
  static void abandon(String uri) {
    _inflight.remove(uri);
  }

  /// 切账号 / 清缓存时整体重置
  static void reset() {
    _mem.clear();
    _memBytes = 0;
    _inflight.clear();
  }
}
