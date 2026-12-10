import 'dart:typed_data';

import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/exception/BusinessException.dart';
import 'package:cloudpavilion/util/ImageDiskCache.dart';

/// 缩略图加载失败。
///
/// [terminal] 为 true 表示**确定性失败**（服务端明确回答「这个文件没有
/// 缩略图」、返回 4xx 等），这种情况重试一万次也是同样结果，必须立刻停；
/// false 表示暂时性失败（超时 / 连接断 / 5xx），等一会儿再来。
class ThumbError implements Exception {
  final String message;
  final bool terminal;

  const ThumbError(this.message, {this.terminal = false});

  @override
  String toString() => message;
}

/// 缩略图数据源：**只有一个方法**，取不到就抛 [ThumbError]。
///
/// 把它抽出来是为了让上层的排队、重试、缓存、状态全部可以脱离网络做单元
/// 测试（测试里换成一个可控延迟 / 可控失败的假数据源即可）。
abstract class ThumbSource {
  /// 取缩略图字节。[onProgress] 报 (已收字节, 总长)；总长未知时传 null。
  Future<Uint8List?> load(
    String uri, {
    void Function(int received, int? total)? onProgress,
  });

  /// 忘掉这个文件的直链与坏缓存（直链过期 / 解码失败时用）
  Future<void> forget(String uri);
}

/// 真实数据源：磁盘缓存 → 直链 → 下载，全部复用已有的 [ImageDiskCache]。
///
/// 这里**不做任何重试**——重试是 [ThumbService] 的职责，职责分开才好测。
class CloudreveThumbSource implements ThumbSource {
  const CloudreveThumbSource();

  static String cacheKey(String uri) => 'thumb:$uri';

  @override
  Future<Uint8List?> load(
    String uri, {
    void Function(int received, int? total)? onProgress,
  }) async {
    final key = cacheKey(uri);

    // 1) 磁盘命中：重进目录、切视图都不必走网络
    try {
      final hit = await ImageDiskCache.get('', key: key);
      if (hit != null) {
        final b = await hit.readAsBytes();
        if (b.isNotEmpty) {
          onProgress?.call(b.length, b.length);
          return b;
        }
        // 坏文件（旧版本把 HTML 错误页存成了图片）：剔掉重下
        await ImageDiskCache.remove('', key: key);
      }
    } catch (_) {}

    // 2) 取直链（服务端可能正在现场转码，Dio 那边给了 120 秒）
    String? url;
    try {
      url = await FileApi.getThumbnailUrl(uri);
    } on BusinessException catch (e) {
      throw ThumbError('服务端拒绝：${e.message ?? e.code}',
          terminal: e.code >= 400 && e.code < 500);
    } catch (e) {
      throw ThumbError(_reason(e, '取缩略图失败'));
    }
    if (url == null || url.isEmpty) {
      throw const ThumbError('服务端没有给出缩略图', terminal: true);
    }

    // 3) 下载（并发 / 卡死检测在 ImageDiskCache 里）
    //
    // 直链过期（403/404）与「这个文件根本没有缩略图」在 HTTP 上长得一样，
    // 区别在于前者换一条新直链就好了。所以这里最多试两次：
    // 第一次遇到 403/404 就用新直链重来，第二次还失败就是确定答案 ——
    // 必须标成 terminal，否则界面会永远挂一条「加载中」的蓝线。
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final file =
            await ImageDiskCache.fetch(url!, key: key, onProgress: onProgress);
        final b = await file.readAsBytes();
        if (b.isEmpty) throw const ThumbError('返回的是空文件', terminal: true);
        return b;
      } on HttpStatusException catch (e) {
        if (e.isLinkExpired && attempt == 0) {
          try {
            await FileApi.invalidateThumbUrl(uri);
          } catch (_) {}
          try {
            await ImageDiskCache.remove(url!, key: key);
          } catch (_) {}
          url = await FileApi.getThumbnailUrl(uri);
          if (url == null || url.isEmpty) {
            throw const ThumbError('服务端没有给出缩略图', terminal: true);
          }
          continue;
        }
        final code = e.statusCode;
        // 4xx 是确定答案（无缩略图 / 无权限）：重试一万次也是同样结果
        throw ThumbError('HTTP $code',
            terminal: code >= 400 && code < 500 && code != 408 && code != 429);
      } catch (e) {
        throw ThumbError(_reason(e, '下载失败'));
      }
    }
    throw const ThumbError('缩略图下载失败');
  }

  @override
  Future<void> forget(String uri) async {
    try {
      await FileApi.invalidateThumbUrl(uri);
    } catch (_) {}
    try {
      await ImageDiskCache.remove('', key: cacheKey(uri));
    } catch (_) {}
  }

  static String _reason(Object e, String fallback) {
    final s = e.toString();
    if (s.contains('TimeoutException') || s.contains('超时')) return '超时';
    if (s.contains('不是图片')) return '返回的不是图片';
    final m = RegExp(r'HTTP (\d{3})').firstMatch(s);
    if (m != null) return '$fallback HTTP ${m.group(1)}';
    return fallback;
  }
}
