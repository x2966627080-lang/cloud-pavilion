import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'package:cloudpavilion/enums/FileType.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/util/FolderPreview.dart';
import 'package:cloudpavilion/util/ThumbDiag.dart';
import 'package:cloudpavilion/util/ThumbLoader.dart';

/// 缩略图的**状态快照**（不可变）。
///
/// [progress] 为 0~1 的真实下载比例；**小于 0 表示服务端没给 Content-Length**
/// （chunked 响应），此时界面走不确定态，而不是拿假进度糊一个数字。
@immutable
class ThumbState {
  final Uint8List? bytes;

  /// 文件夹预览：里面最多 4 张图
  final List<Uint8List> kids;

  /// 0~1 真实进度；< 0 表示总量未知
  final double progress;

  /// 是否正在加载（决定是否画进度条）
  final bool loading;

  const ThumbState({
    this.bytes,
    this.kids = const <Uint8List>[],
    this.progress = -1,
    this.loading = false,
  });

  bool get done => bytes != null || kids.isNotEmpty;

  ThumbState copyWith({
    Uint8List? bytes,
    List<Uint8List>? kids,
    double? progress,
    bool? loading,
  }) {
    return ThumbState(
      bytes: bytes ?? this.bytes,
      kids: kids ?? this.kids,
      progress: progress ?? this.progress,
      loading: loading ?? this.loading,
    );
  }
}

/// 单个 URI 的缩略图状态机。
///
/// 存在意义只有一条：**状态不归任何 Widget 所有**。
///
/// 之前把「在途请求 / 重试次数 / 结果」放在 GridThumb 的 State 里，只要
/// 这个 State 因为翻页动画、列表复用、视图切换被重建一次，在飞的那次请求
/// 回来时就没人接（`gen != _gen` 直接 return），既不成功也不报错、也不会
/// 触发重试 —— 表现就是「第一次进目录一片图标，切一下视图/退出重进才好」。
///
/// 现在状态挂在全局表里：Widget 只是**订阅**者，任何时候被创建都能同步读到
/// 已有结果；请求也只由这里发起，一个 URI 同时只有一条链，不存在代际竞争。
/// ValueNotifier 的 `hasListeners` 是 protected，只能在自己的子类里用；
/// 淘汰时需要用「这张图现在有没有显示在屏幕上」来决定能不能丢字节。
class _ThumbNotifier extends ValueNotifier<ThumbState> {
  _ThumbNotifier(super.value);

  bool get hasSubs => hasListeners;
}

class _ThumbEntry {
  _ThumbEntry(this.uri, {required this.isDir});

  final String uri;
  final bool isDir;

  final _ThumbNotifier state = _ThumbNotifier(const ThumbState());

  /// 本次尝试的开始时间：用来判断「卡住了」而不是「正在跑」
  DateTime? _startedAt;

  /// 已经补试过几次（0 / 1 / 2）
  int _tries = 0;

  Timer? _retryTimer;

  /// 超过这个时间还没结果，才认定这次请求真的卡死了、重开一条。
  /// 必须明显大于链路自身的超时（直链接口最长 60 秒），否则扫描会误判
  /// 「正在跑」为「卡住了」，白开一条并行链。
  static const Duration _stale = Duration(minutes: 6);

  bool get _running => _startedAt != null;

  void ensure({bool force = false}) {
    if (!force && state.value.done) return;
    if (_running) {
      // 正在跑：除非已经跑太久（连接被半路掐死但没抛错），否则不重复发起
      if (DateTime.now().difference(_startedAt!) < _stale) return;
    }
    _run(force: force);
  }

  void _run({bool force = false}) {
    _startedAt = DateTime.now();
    final cur = state.value;
    state.value = cur.copyWith(loading: true, progress: -1);
    unawaited((isDir ? _loadFolder() : _loadFile(force: force)).whenComplete(() {
      _startedAt = null;
    }));
  }

  // ---- 普通文件：字节 ----

  Future<void> _loadFile({bool force = false}) async {
    var reason = '缩略图获取失败';
    try {
      final b = await ThumbLoader.load(
        uri,
        force: force,
        onFail: (r) => reason = r,
        onProgress: (got, total) {
          final cur = state.value;
          if (cur.done || !cur.loading) return;
          final p = (total != null && total > 0)
              ? (got / total).clamp(0.0, 1.0).toDouble()
              : -1.0;
          // 真实进度变化太小就不重建，省掉每收 1KB 就 setState 的抖动
          if (p < 0 && cur.progress < 0) return;
          if (p >= 0 && (p - cur.progress).abs() < 0.02) return;
          state.value = cur.copyWith(progress: p, loading: true);
        },
      );
      // 故意不加总时长超时：服务端慢（自建 / 机械硬盘）不是错误，
      // 等到它转完为止。真正卡死的连接由下载层的卡死看门狗兜底。

      if (b != null && b.isNotEmpty) {
        _tries = 0;
        ThumbDiag.ok(uri);
        state.value = ThumbState(bytes: b, progress: 1);
        ThumbStore._account(uri, b.length);
        return;
      }
      // 拿不到：丢掉在途登记，避免这条「死链」把后续请求都拖住
      ThumbLoader.abandon(uri);
      _fail(reason);
    } catch (e) {
      ThumbLoader.abandon(uri);
      _fail(ThumbDiag.reasonOf(e));
    }
  }

  /// 失败处理。
  ///
  /// 关键点：**失败不立刻认输**。实测「用户退出重进一次就瞬间出来」，说明
  /// 重试几乎必然成功（服务端刚转好、直链刚刷新、网络刚恢复）。所以：
  /// - 还能重试时，进度线**继续走**（不让格子看起来像死了），悄悄重排；
  /// - 只有确定性的失败（服务端明确说没有缩略图 / 4xx）才立刻定格成图标；
  /// - 其余情况**无限重试**（退避到 60 秒一次），只要图还在屏幕上就一直试；
  /// - 只有确定性失败才登记到「N 张缩略图未加载」。
  void _fail(String reason) {
    final cur = state.value;
    if (cur.done) return;
    final terminal = _isTerminal(reason);
    if (!terminal && state.hasSubs) {
      // 保持 loading、进度回到不确定态：用户看到的是「还在转」而不是「没了」
      state.value = cur.copyWith(loading: true, progress: -1);
      _scheduleRetry();
      return;
    }
    state.value = cur.copyWith(loading: false);
    ThumbDiag.fail(uri, reason);
  }

  /// 重试间隔：第一次很快（0.6 秒）—— 服务端往往刚好在这一刻转完，
  /// 这也是「手动重进就秒开」的自动化版本；之后逐步退避到 60 秒一次，
  /// **只要这张图还在屏幕上就一直重试**，不设次数上限。
  static const List<Duration> _retryDelays = [
    Duration(milliseconds: 600),
    Duration(seconds: 2),
    Duration(seconds: 6),
    Duration(seconds: 15),
    Duration(seconds: 30),
    Duration(seconds: 60),
  ];

  /// 确定性失败：重试也不会变好，别把请求当饭吃
  static bool _isTerminal(String reason) {
    if (reason.contains('没有给出缩略图')) return true;
    if (reason.contains('不是图片') || reason.contains('空文件')) return true;
    final m = RegExp(r'HTTP (\d{3})').firstMatch(reason);
    if (m != null) {
      final code = int.tryParse(m.group(1)!) ?? 0;
      if (code >= 400 && code < 500 && code != 408 && code != 429) return true;
    }
    return false;
  }

  void _scheduleRetry() {
    final delay = _retryDelays[
        _tries < _retryDelays.length ? _tries : _retryDelays.length - 1];
    _tries++;
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, () {
      if (state.value.done) return;
      // 已经滚出屏幕（没人订阅）就不再耗流量和电；滚回来时格子会重建、
      // 重新 ensure 一次，自然接上。
      if (!state.hasSubs) return;
      _run(force: true);
    });
  }

  // ---- 文件夹：里面有什么 ----

  Future<void> _loadFolder() async {
    // 记下代际：如果中途用户进了别的目录，这批预览就没意义了，直接让位
    final epoch = ThumbLoader.previewEpoch;
    try {
      final uris = await FolderPreview.of(uri)
          .timeout(const Duration(seconds: 40), onTimeout: () => <String>[]);
      if (epoch != ThumbLoader.previewEpoch) {
        state.value = const ThumbState(kids: <Uint8List>[], progress: 1);
        return;
      }
      if (uris.isEmpty) {
        state.value = const ThumbState(kids: <Uint8List>[], progress: 1);
        return;
      }
      final got = await Future.wait(uris.take(4).map((u) => ThumbLoader.load(
            u,
            lowPriority: true,
            epoch: epoch,
          )));
      if (epoch != ThumbLoader.previewEpoch) {
        state.value = const ThumbState(kids: <Uint8List>[], progress: 1);
        return;
      }
      final out = got
          .whereType<Uint8List>()
          .where((b) => b.isNotEmpty)
          .toList(growable: false);
      state.value = ThumbState(kids: out, progress: 1);
    } catch (_) {
      state.value = const ThumbState(kids: <Uint8List>[], progress: 1);
    }
  }

  /// 目录内容变了（上传 / 删除 / 新建）：预览要重取
  void invalidate() {
    _retryTimer?.cancel();
    _tries = 0;
    if (isDir) {
      FolderPreview.invalidate(uri);
      state.value = const ThumbState(loading: true);
      _run(force: true);
    } else {
      state.value = const ThumbState();
      ThumbLoader.invalidate(uri).whenComplete(() => _run(force: true));
    }
  }

  /// 页面上的「全部重试」
  void retry() {
    _retryTimer?.cancel();
    _tries = 0;
    if (isDir) {
      FolderPreview.invalidate(uri);
      state.value = const ThumbState(loading: true);
      _run(force: true);
    } else {
      state.value = const ThumbState();
      ThumbLoader.invalidate(uri).whenComplete(() => _run(force: true));
    }
  }

  void dispose() {
    _retryTimer?.cancel();
    state.dispose();
  }
}

/// 全局缩略图仓库：URI → 状态。Widget 只订阅，不持有。
class ThumbStore {
  ThumbStore._();

  static final Map<String, _ThumbEntry> _entries = {};

  /// 拿（或建）一个条目。**同步**，可以在 build 里直接读当前状态。
  static _ThumbEntry _entry(String uri, {bool isDir = false}) {
    return _entries.putIfAbsent(uri, () => _ThumbEntry(uri, isDir: isDir));
  }

  /// 订阅某个 URI 的状态（没有就建一个空条目）
  static ValueListenable<ThumbState> watch(String uri, {bool isDir = false}) {
    return _entry(uri, isDir: isDir).state;
  }

  /// 当前状态（没建过条目就是空状态）
  static ThumbState peek(String uri) {
    final e = _entries[uri];
    return e?.state.value ?? const ThumbState();
  }

  /// 幂等地推一次加载：已经在跑 / 已经有结果就直接返回
  static void ensure(String uri, {bool isDir = false, bool force = false}) {
    _entry(uri, isDir: isDir).ensure(force: force);
  }

  /// 换目录：作废还没开始做的文件夹预览任务
  static void bumpPreviewEpoch() => ThumbLoader.bumpPreviewEpoch();

  /// 目录内容变了：让该文件夹的预览重取
  static void invalidateFolder(String uri) {
    _entries[uri]?.invalidate();
  }

  /// 全部重试（底部提示条）
  static void retryAll() {
    for (final e in _entries.values) {
      if (!e.state.value.done) e.retry();
    }
  }

  /// 页面切换完成后扫一遍：把「该有图却什么都没发生」的条目重新推一次。
  ///
  /// 这是兜底而非主路径 —— 正常情况下列表刚到就会被 [ensure]，这里只负责
  /// 抓住那种「请求发出去了却因为某种时序原因没落到状态上」的漏网之鱼。
  static void sweep(Iterable<FileItemModel> items, {int limit = 40}) {
    var n = 0;
    for (final f in items) {
      if (n >= limit) break;
      if (!wantsThumb(f)) continue;
      n++;
      final st = peek(f.path);
      if (st.done) continue;
      _entry(f.path, isDir: f.isDir).ensure();
    }
  }

  /// 状态里存着字节，全局总量必须封顶，否则逛几个大图目录就吃掉上百 MB。
  /// 淘汰时只丢「不在屏幕上」的条目的字节，保留已加载标记：再滚回来时会
  /// 立刻从磁盘缓存读出来，不会重新走网络。
  static int _bytesTotal = 0;
  static const int _memLimit = 24 * 1024 * 1024;

  static void _account(String uri, int n) {
    _bytesTotal += n;
    _trim();
  }

  static void _trim() {
    if (_bytesTotal <= _memLimit) return;
    for (final e in _entries.values.toList(growable: false)) {
      if (_bytesTotal <= _memLimit) break;
      if (e.state.hasSubs) continue; // 屏幕上正在显示，不动它
      final b = e.state.value.bytes;
      if (b == null) continue;
      _bytesTotal -= b.length;
      e.state.value = ThumbState(kids: e.state.value.kids, progress: 1);
    }
  }

  static void reset() {
    for (final e in _entries.values) {
      e.dispose();
    }
    _entries.clear();
    _bytesTotal = 0;
  }
}

/// 明确「不值得取缩略图」的后缀：纯文本、代码、压缩包、可执行文件。
///
/// 这里用**黑名单**而不是白名单：服务端能不能出封面它自己最清楚（它甚至会
/// 嗅探内容），客户端凭后缀猜只会误伤 —— b 站那种没有扩展名的图片
/// （`a68078e2-3507-4f8c-...`）以前被当成 UNKNOWN 直接跳过，于是整屏都是图标。
const Set<String> _noThumbExts = {
  // 纯文本 / 代码 / 配置
  'txt', 'md', 'log', 'nfo', 'csv', 'json', 'xml', 'html', 'htm', 'js', 'ts',
  'css', 'srt', 'ass', 'ssa', 'ini', 'yml', 'yaml', 'conf', 'toml', 'bat',
  'sh', 'py', 'dart', 'java', 'kt', 'c', 'h', 'cpp', 'go', 'rs', 'sql',
  // 压缩包 / 镜像 / 安装包
  'zip', 'rar', '7z', 'tar', 'gz', 'bz2', 'xz', 'iso', 'apk', 'exe', 'msi',
  'dmg', 'pkg', 'deb', 'rpm', 'jar',
  // 字体 / 其它没有封面的
  'ttf', 'otf', 'woff', 'woff2',
};

/// 这个文件是否值得尝试缩略图。
///
/// 判不准就「试」：服务端返回业务码失败时 [ThumbStore] 会记成终态，
/// 不会再重试，成本只有一次很轻的接口调用。
bool wantsThumb(FileItemModel f) {
  if (f.isDir) return true; // 文件夹走「里面有什么」预览
  final name = f.name;
  if (FileType.isImage(f.type, name) ||
      FileType.isVideo(f.type, name) ||
      FileType.isAudio(f.type, name)) {
    return true;
  }
  final dot = name.lastIndexOf('.');
  // 没有扩展名：可能是图片（很多 CMS / 图床就是这么存的），交给服务端判断
  if (dot < 0 || dot == name.length - 1) return true;
  return !_noThumbExts.contains(name.substring(dot + 1).toLowerCase());
}
