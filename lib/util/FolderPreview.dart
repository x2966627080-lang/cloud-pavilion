import 'dart:async';

import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/enums/FileType.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/model/FileListPage.dart';
import 'package:cloudpavilion/util/AsyncGate.dart';

/// 文件夹「里面有什么」预览：取该目录里最多 4 个能出封面的文件。
///
/// 成本控制（一个目录里可能几十个文件夹，不控会瞬间几十个列表请求）：
/// - 并发 2，且两次请求之间至少隔 150ms（匀速放行，避免一串请求同时打出去）；
/// - 结果缓存 10 分钟，同一个文件夹反复出现（滚动、进出目录）不再请求；
/// - 失败也缓存成空列表，避免「没有权限 / 空文件夹」被反复重试；
/// - 只取第一页 24 条，优先图片，其次视频 / 音频 / 文档封面。
class FolderPreview {
  FolderPreview._();

  static const Duration _ttl = Duration(minutes: 10);

  static final Map<String, List<String>> _cache = {};
  static final Map<String, DateTime> _at = {};
  static final Map<String, Future<List<String>>> _inflight = {};

  static final AsyncGate _gate =
      AsyncGate(2, minInterval: const Duration(milliseconds: 150));

  /// 已缓存则同步返回（首帧就能画马赛克），否则 null
  static List<String>? peek(String folderUri) {
    final at = _at[folderUri];
    if (at == null) return null;
    if (DateTime.now().difference(at) > _ttl) return null;
    return _cache[folderUri];
  }

  static Future<List<String>> of(String folderUri) {
    final cached = peek(folderUri);
    if (cached != null) return Future.value(cached);
    final running = _inflight[folderUri];
    if (running != null) return running;

    late final Future<List<String>> f;
    f = _gate.run(() => _fetch(folderUri)).catchError((Object _) => <String>[])
        .whenComplete(() => _inflight.remove(folderUri));
    _inflight[folderUri] = f;
    return f;
  }

  static Future<List<String>> _fetch(String folderUri) async {
    try {
      final data = await FileApi.listFiles(folderUri, pageSize: 24);
      final page = FileListPage.fromData(data);
      final files = page.items.where((e) => !e.isDir).toList();
      final images = files
          .where((e) => FileType.isImage(e.type, e.name))
          .map((e) => e.path);
      final others = files
          .where((e) =>
              !FileType.isImage(e.type, e.name) && _hasCover(e))
          .map((e) => e.path);
      final out = <String>[];
      for (final uri in [...images, ...others]) {
        if (out.length >= 4) break;
        out.add(uri);
      }
      _cache[folderUri] = out;
      _at[folderUri] = DateTime.now();
      return out;
    } catch (_) {
      // 没权限 / 网络失败：记成「没有预览」，别反复重试
      _cache[folderUri] = const <String>[];
      _at[folderUri] = DateTime.now();
      return const <String>[];
    }
  }

  /// 纯文本之类没有封面的文件不参与马赛克（服务端也生成不出来）
  static bool _hasCover(FileItemModel e) {
    if (FileType.isVideo(e.type, e.name) || FileType.isAudio(e.type, e.name)) {
      return true;
    }
    if (!FileType.isDoc(e.type, e.name)) return false;
    final dot = e.name.lastIndexOf('.');
    if (dot < 0) return false;
    const textExts = {
      'txt', 'md', 'log', 'nfo', 'csv', 'json', 'xml', 'html', 'htm',
      'js', 'ts', 'css', 'srt', 'ass', 'ini', 'yml', 'yaml', 'conf',
    };
    return !textExts.contains(e.name.substring(dot + 1).toLowerCase());
  }

  /// 目录内容变动（上传 / 删除 / 新建）后强制刷新某个文件夹的预览
  static void invalidate(String folderUri) {
    _cache.remove(folderUri);
    _at.remove(folderUri);
  }

  static void reset() {
    _cache.clear();
    _at.clear();
    _inflight.clear();
  }
}
