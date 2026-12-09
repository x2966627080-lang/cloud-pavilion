import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/model/FileListPage.dart';
import 'package:cloudpavilion/thumb/ThumbService.dart';
import 'package:cloudpavilion/thumb/ThumbSource.dart';
import 'package:cloudpavilion/util/AsyncGate.dart';

/// 文件夹「里面有什么」预览。
///
/// **和 [ThumbService] 完全隔离**：自己的并发闸门、自己的在途记录、自己的
/// 代际。之前把两者混在一个服务里，父目录几十个文件夹的预览任务会把子目录
/// 里那几张缩略图挤到队尾（甚至被「换目录作废」连带取消），表现就是
/// 「四宫格都有图，点进去一张都不加载」。
class FolderPreviewService {
  FolderPreviewService._();

  static final FolderPreviewService instance = FolderPreviewService._();

  /// 预览专用并发（服务端弱，2 个慢慢来）
  static const int maxConcurrent = 2;

  /// 一个文件夹最多取几张
  static const int kidsMax = 4;

  /// 候选列表缓存时长
  static const Duration ttl = Duration(minutes: 10);

  AsyncGate _gate = AsyncGate(maxConcurrent, queueTimeout: null);

  final Map<String, _FolderEntry> _entries = <String, _FolderEntry>{};
  final Map<String, List<String>> _candidates = <String, List<String>>{};
  final Map<String, DateTime> _candidatesAt = <String, DateTime>{};

  /// 换目录就 +1：还在排队、还没开始的预览任务直接作废
  int _epoch = 0;

  /// 目录列表来源（测试里可替换成假数据）
  static Future<List<FileItemModel>> Function(String folderUri) lister =
      _defaultLister;

  static Future<List<FileItemModel>> _defaultLister(String folderUri) async {
    final data = await FileApi.listFiles(folderUri, pageSize: 24);
    return FileListPage.fromData(data).items.where((e) => !e.isDir).toList();
  }

  ValueListenable<ThumbState> watch(String uri) =>
      _entries.putIfAbsent(uri, () => _FolderEntry(this, uri)).state;

  void ensure(String uri) =>
      _entries.putIfAbsent(uri, () => _FolderEntry(this, uri)).ensure();

  /// 换目录：让还没开始做的预览让位给新目录
  void bumpEpoch() => _epoch++;

  /// 目录内容变了（上传 / 删除 / 新建）：重新取候选
  Future<void> invalidate(String uri) async {
    _candidates.remove(uri);
    _candidatesAt.remove(uri);
    _entries[uri]?.restart();
  }

  void retryAll() {
    for (final e in _entries.values) {
      if (!e.state.value.ready) e.restart();
    }
  }

  void reset() {
    for (final e in _entries.values) {
      e.dispose();
    }
    _entries.clear();
    _candidates.clear();
    _candidatesAt.clear();
    _gate = AsyncGate(maxConcurrent, queueTimeout: null);
  }

  // ---- 内部 ----

  Future<List<String>> _urisOf(String folderUri) async {
    final at = _candidatesAt[folderUri];
    if (at != null &&
        DateTime.now().difference(at) <= ttl &&
        _candidates.containsKey(folderUri)) {
      return _candidates[folderUri]!;
    }
    final out = <String>[];
    try {
      final files = await lister(folderUri);
      final images = files.where((e) => mayHaveThumb(e) && _isImage(e));
      final others = files.where((e) => !_isImage(e) && mayHaveThumb(e));
      for (final e in [...images, ...others]) {
        if (out.length >= kidsMax) break;
        out.add(e.path);
      }
    } catch (_) {
      // 没权限 / 网络失败：记成「没有预览」，别反复重试
    }
    _candidates[folderUri] = out;
    _candidatesAt[folderUri] = DateTime.now();
    return out;
  }

  static bool _isImage(FileItemModel e) => e.type != 1 &&
      (e.name.toLowerCase().endsWith('.png') ||
          e.name.toLowerCase().endsWith('.jpg') ||
          e.name.toLowerCase().endsWith('.jpeg') ||
          e.name.toLowerCase().endsWith('.webp') ||
          e.name.toLowerCase().endsWith('.gif') ||
          e.name.toLowerCase().endsWith('.bmp') ||
          e.name.toLowerCase().endsWith('.heic') ||
          e.name.toLowerCase().endsWith('.avif'));
}

class _FolderEntry {
  _FolderEntry(this._owner, this.uri);

  final FolderPreviewService _owner;
  final String uri;

  final ValueNotifier<ThumbState> state =
      ValueNotifier<ThumbState>(const ThumbState());

  bool _running = false;
  bool _disposed = false;

  void ensure() {
    if (_disposed || state.value.ready) return;
    if (_running) return;
    _start();
  }

  void restart() {
    if (_disposed || _running) return;
    _start();
  }

  void _start() {
    _running = true;
    state.value = const ThumbState(phase: ThumbPhase.loading);
    unawaited(_run());
  }

  Future<void> _run() async {
    final epoch = _owner._epoch;
    List<Uint8List> kids = const <Uint8List>[];
    try {
      final uris = await _owner._urisOf(uri);
      // 中途换目录了：这批预览已经没人看，直接收工
      if (epoch != _owner._epoch) {
        _finish(kids, epochChanged: true);
        return;
      }
      if (uris.isNotEmpty) {
        final got = await Future.wait(uris.map((u) {
          // 内存里已经有就不用再取（很多图在父目录已经加载过了）
          final cached = ThumbService.instance.peek(u);
          if (cached != null) return Future.value(cached);
          return _owner._gate.run(() => ThumbService.source.load(u)).catchError(
                (Object _) => null,
              );
        }));
        kids = got
            .whereType<Uint8List>()
            .where((b) => b.isNotEmpty)
            .toList(growable: false);
      }
    } catch (_) {}
    _finish(kids, epochChanged: epoch != _owner._epoch);
  }

  void _finish(List<Uint8List> kids, {required bool epochChanged}) {
    _running = false;
    if (_disposed) return;
    if (epochChanged) {
      // 作废的不留「加载中」，否则滚回来会一直挂着
      state.value = const ThumbState(phase: ThumbPhase.ready);
      return;
    }
    state.value = ThumbState(phase: ThumbPhase.ready, kids: kids);
  }

  void dispose() {
    _disposed = true;
    state.dispose();
  }
}
