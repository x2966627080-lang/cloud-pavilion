import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/model/FileListPage.dart';
import 'package:cloudpavilion/thumb/FolderRevision.dart';
import 'package:cloudpavilion/thumb/ThumbService.dart';
import 'package:cloudpavilion/thumb/ThumbSource.dart';
import 'package:cloudpavilion/util/AsyncGate.dart';

/// 文件夹「里面有什么」预览。
///
/// **和 [ThumbService] 完全隔离**：自己的并发闸门、自己的在途记录、自己的
/// 代际。之前把两者混在一个服务里，父目录几十个文件夹的预览任务会把子目录
/// 里那几张缩略图挤到队尾（甚至被「换目录作废」连带取消），表现就是
/// 「四宫格都有图，点进去一张都不加载」。
///
/// 预览的**正确性**由 [FolderRevision] 保证：缓存里记着「这份候选列表是
/// 按哪个版本取的」，版本一变就重取。这样删掉目录里的图片之后，图标不会
/// 再显示已经不存在的图（以前只在「按返回键」时清一次，面包屑跳转、
/// 预览页删除、上传完成等路径全都会留下过期快照）。
class FolderPreviewService {
  FolderPreviewService._();

  static final FolderPreviewService instance = FolderPreviewService._();

  /// 预览专用并发（服务端弱，2 个慢慢来）
  static const int maxConcurrent = 2;

  /// 一个文件夹最多取几张
  static const int kidsMax = 4;

  /// 候选列表的兜底有效期。
  ///
  /// 正常情况下靠 [FolderRevision] 精确失效，这个 TTL 只是兜住「别人从
  /// 网页端改了内容、本机不知道」的情形，不必设得太短。
  static const Duration ttl = Duration(minutes: 10);

  AsyncGate _gate = AsyncGate(maxConcurrent, queueTimeout: null);

  final Map<String, _FolderEntry> _entries = <String, _FolderEntry>{};

  /// 目录 → 候选 URI 列表（带版本号）
  final Map<String, _Candidates> _candidates = <String, _Candidates>{};

  /// 换目录就 +1：还在排队、还没开始的预览任务直接作废
  int _epoch = 0;

  /// 目录列表来源（测试里可替换成假数据）
  static Future<List<FileItemModel>> Function(String folderUri) lister =
      _defaultLister;

  static Future<List<FileItemModel>> _defaultLister(String folderUri) async {
    final data = await FileApi.listFiles(folderUri, pageSize: 24);
    // 预览不做「0 字节」过滤：这里只挑能出图的文件，上传中的占位记录
    // 本来就没有缩略图，多筛一遍反而可能把正在生成预览的图筛掉
    return FileListPage.fromData(data, hideEmpty: false)
        .items
        .where((e) => !e.isDir)
        .toList();

  }

  ValueListenable<ThumbState> watch(String uri) => _entry(uri).state;

  void ensure(String uri) => _entry(uri).ensure();

  _FolderEntry _entry(String uri) =>
      _entries.putIfAbsent(uri, () => _FolderEntry(this, uri));

  /// 换目录：让还没开始做的预览让位给新目录
  void bumpEpoch() => _epoch++;

  /// 某个目录的内容变了（删 / 传 / 改名 / 移动）：清缓存，让格子重取。
  ///
  /// 入口可以是「目录本身」，也可以是「一批文件」——后者用
  /// [invalidateForUris] 更省事。
  void invalidate(String uri) {
    _candidates.remove(uri);
    _entries[uri]?.invalidate();
  }

  /// 这批文件变了（删除 / 移动 / 复制 / 恢复）：它们所在的每个目录都要重取
  void invalidateForUris(Iterable<String> uris) {
    final dirs = <String>{};
    for (final u in uris) {
      dirs.add(FolderRevision.parentOf(u));
    }
    for (final d in dirs) {
      invalidate(d);
    }
  }

  /// 只清候选缓存（不动已显示的图）：供「马上要重新列一次」的路径使用
  void forgetCandidates(String uri) => _candidates.remove(uri);

  void retryAll() {
    for (final e in _entries.values) {
      if (!e.state.value.ready) e.invalidate();
    }
  }

  void reset() {
    for (final e in _entries.values) {
      e.dispose();
    }
    _entries.clear();
    _candidates.clear();
    _gate = AsyncGate(maxConcurrent, queueTimeout: null);
  }

  // ---- 内部 ----

  Future<List<String>> _urisOf(String folderUri) async {
    // 先记下版本，再列目录：如果列的过程中又发生了改动，这份列表会被
    // 标记成「旧版本」，下次 ensure 自动重取（宁可多列一次，不能显示旧图）。
    final rev = FolderRevision.of(folderUri);
    final hit = _candidates[folderUri];
    if (hit != null &&
        hit.rev == rev &&
        DateTime.now().difference(hit.at) <= ttl) {
      return hit.uris;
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
    _candidates[folderUri] = _Candidates(out, rev, DateTime.now());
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

/// 候选列表快照：记住它是按哪个目录版本取出来的
class _Candidates {
  _Candidates(this.uris, this.rev, this.at);

  final List<String> uris;
  final int rev;
  final DateTime at;
}

/// `hasListeners` 是 protected，只能在子类里读：「有没有人在看」决定要不要
/// 立刻发请求。
class _PreviewNotifier extends ValueNotifier<ThumbState> {
  _PreviewNotifier(super.value);

  bool get hasSubs => hasListeners;
}

class _FolderEntry {
  _FolderEntry(this._owner, this.uri);

  final FolderPreviewService _owner;
  final String uri;

  final _PreviewNotifier state = _PreviewNotifier(const ThumbState());

  bool _running = false;
  bool _disposed = false;

  /// 当前这组 kids 是按哪个目录版本取的；-1 表示还没有对应的有效版本
  int _rev = -1;

  /// 每次加载的代号：内容变了就 +1，旧一代的结果直接丢掉
  int _gen = 0;

  /// 幂等：内容变过就重来，否则只在「什么都没有」时启动
  void ensure() {
    if (_disposed) return;
    final rev = FolderRevision.of(uri);
    if (_rev != rev) {
      // 目录内容变过（删了里面的图片 / 传了新图）：旧预览一律作废。
      // 立刻记下新版本，避免同一次重建里反复触发。
      _rev = rev;
      _gen++;
      if (_running) return; // 在飞那一代的结果会被 _gen 挡掉
      state.value = const ThumbState();
      if (!state.hasSubs) return; // 不在屏幕上：等格子出现时再取
      _start();
      return;
    }
    final st = state.value;
    if (st.ready || st.failed || _running) return;
    _start();
  }

  /// 强制按最新版本重来（用户点「重试」/ 上层要求失效）
  void invalidate() {
    if (_disposed) return;
    _rev = -1;
    _gen++;
    if (_running) return;
    state.value = const ThumbState();
    if (!state.hasSubs) return;
    _start();
  }

  void _start() {
    if (_disposed) return;
    _running = true;
    final cur = state.value;
    state.value = ThumbState(phase: ThumbPhase.loading, kids: cur.kids);
    unawaited(_run());
  }

  Future<void> _run() async {
    final gen = _gen;
    final epoch = _owner._epoch;
    var kids = const <Uint8List>[];
    try {
      final uris = await _owner._urisOf(uri);
      if (!_alive(gen)) {
        _discard();
        return;
      }
      // 中途换目录了：这批预览已经没人看，按当前代际重来一次即可
      if (epoch != _owner._epoch) {
        _finish(kids, gen, aborted: true);
        return;
      }
      if (uris.isNotEmpty) {
        final got = await Future.wait(uris.map((u) {
          // 内存里已经有就不用再取（很多图在父目录已经加载过了）
          final cached = ThumbService.instance.peek(u);
          if (cached != null) return Future.value(cached);
          return _owner._gate
              .run(() => ThumbService.source.load(u))
              .catchError((Object _) => null);
        }));
        kids = got
            .whereType<Uint8List>()
            .where((b) => b.isNotEmpty)
            .toList(growable: false);
      }
    } catch (_) {}
    if (!_alive(gen)) {
      _discard();
      return;
    }
    _finish(kids, gen, aborted: epoch != _owner._epoch);
  }

  bool _alive(int gen) => !_disposed && gen == _gen;

  void _discard() {
    _running = false;
    if (_disposed) return;
    _reloadIfVisible();
  }

  void _finish(List<Uint8List> kids, int gen, {required bool aborted}) {
    _running = false;
    if (_disposed) return;
    if (gen != _gen || aborted) {
      _reloadIfVisible();
      return;
    }
    _rev = FolderRevision.of(uri);
    state.value = ThumbState(phase: ThumbPhase.ready, kids: kids);
  }

  /// 丢掉旧图，还在屏幕上就立刻重取（绝不把「加载中」永远挂着）
  void _reloadIfVisible() {
    if (_disposed) return;
    state.value = const ThumbState();
    if (!state.hasSubs) return;
    _start();
  }

  void dispose() {
    _disposed = true;
    state.dispose();
  }
}
