import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'package:cloudpavilion/enums/FileType.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/thumb/ThumbSource.dart';
import 'package:cloudpavilion/util/AsyncGate.dart';

enum ThumbPhase { idle, loading, ready, failed }

/// 一张缩略图的**不可变**状态快照。界面只读它。
///
/// [progress] 为 0~1 的真实下载比例；小于 0 表示服务端没给 Content-Length
/// （chunked），此时界面走不确定动画，而不是拿假进度糊一个数字。
@immutable
class ThumbState {
  final ThumbPhase phase;
  final Uint8List? bytes;

  /// 文件夹预览：里面最多 4 张图
  final List<Uint8List> kids;

  /// 0~1 真实进度；< 0 表示总量未知
  final double progress;

  /// 失败原因（只在 [ThumbPhase.failed] 时有值）
  final String? error;

  const ThumbState({
    this.phase = ThumbPhase.idle,
    this.bytes,
    this.kids = const <Uint8List>[],
    this.progress = -1,
    this.error,
  });

  bool get loading => phase == ThumbPhase.loading;
  bool get ready => phase == ThumbPhase.ready;
  bool get failed => phase == ThumbPhase.failed;

  /// 有东西可画（图片字节 / 文件夹马赛克）
  bool get done => bytes != null || kids.isNotEmpty;
}

/// ValueNotifier 的 `hasListeners` 是 protected，只能在自己的子类里用。
/// 「屏幕上还有没有人看」是停止重试的依据，所以必须能读到。
class _StateNotifier extends ValueNotifier<ThumbState> {
  _StateNotifier(super.value);

  bool get hasSubs => hasListeners;
}

/// 缩略图服务：**每个 URI 一条链，链的状态不归任何 Widget 所有**。
///
/// 这是从零重写的一层，只有它一个地方决定「谁在加载、进度多少、要不要重试」。
/// Widget 只是订阅者：任何时刻被创建（首次进目录、翻页动画重建、列表复用、
/// 切视图）都能同步读到已有结果，不存在「请求回来了没人接」的状态。
///
/// 三条硬规则：
/// 1. 一个 URI 同时**最多一条链**，没有代际竞争，也就没有「后一代顶掉前一代、
///    结果丢失」；
/// 2. 失败分两类：确定性失败（服务端明确没有缩略图 / 4xx）立刻停；其余按退避
///    无限重试，只要这张图还在屏幕上；
/// 3. 只有「连接真的不动了」才算失败（判断在下载层），**没有整体超时**
///    —— 家用服务器慢是常态。
class ThumbService {
  ThumbService._();

  static final ThumbService instance = ThumbService._();

  /// 数据源，测试里可替换
  static ThumbSource source = const CloudreveThumbSource();

  /// 重试退避（测试里可以调小）
  static List<Duration> retryDelays = const <Duration>[
    Duration(milliseconds: 600),
    Duration(seconds: 2),
    Duration(seconds: 6),
    Duration(seconds: 15),
    Duration(seconds: 30),
    Duration(seconds: 60),
  ];

  /// 同时在飞的任务数（可见格子）。服务端弱，别一次压太多。
  static const int maxConcurrent = 6;

  /// 内存里最多留多少字节 / 多少张
  static const int memLimitBytes = 24 * 1024 * 1024;
  static const int memEntries = 200;

  AsyncGate _gate = AsyncGate(maxConcurrent, queueTimeout: null);

  final Map<String, _Entry> _entries = <String, _Entry>{};

  int _memBytes = 0;

  // ---- 给界面用的 API ----

  /// 订阅某个 URI 的状态（没有就建一个空闲条目）
  ValueListenable<ThumbState> watch(String uri) => _entry(uri).state;

  /// 幂等地「确保有人在加载」：已就绪 / 正在跑 / 已排队重试 / 已确定失败都直接返回
  void ensure(String uri) => _entry(uri).ensure();

  /// 只读地看一眼内存里有没有（文件夹预览复用它，避免重复取）
  Uint8List? peek(String uri) => _entries[uri]?.state.value.bytes;

  /// 预热一批（列表刚到的时候用）：只挑真正可能出缩略图的
  void warm(Iterable<String> uris, {int limit = 24}) {
    var n = 0;
    for (final u in uris) {
      if (n >= limit) break;
      n++;
      ensure(u);
    }
  }

  /// 兜底扫描：把「没图、也没在跑」的条目推起来（幂等）
  void sweep(Iterable<FileItemModel> items, {int limit = 40}) {
    var n = 0;
    for (final f in items) {
      if (n >= limit) break;
      if (f.isDir) continue; // 文件夹走 FolderPreviewService
      if (!mayHaveThumb(f)) continue;
      n++;
      _entry(f.path).ensure();
    }
  }

  /// 丢弃磁盘缓存并重来（直链过期 / 解码失败）
  Future<void> refresh(String uri) async {
    final e = _entry(uri);
    await source.forget(uri);
    e.restart();
  }

  /// 页面上的「全部重试」：所有没成功的一起重来
  void retryAll() {
    for (final e in _entries.values) {
      // 服务端已经明确「没有缩略图」的跳过：重试一万次也是同一个答案，
      // 全量重来只会把这些无谓请求重新压到服务端上，拖慢真正缺图的那些。
      if (!e.state.value.ready && !e.noThumb) e.restart();
    }
  }

  /// 测试 / 换账号时清空
  void reset() {
    for (final e in _entries.values) {
      e.dispose();
    }
    _entries.clear();
    _memBytes = 0;
    // 换一条新闸门：旧闸门里还排着队的任务不该继续占着名额
    _gate = AsyncGate(maxConcurrent, queueTimeout: null);
  }

  // ---- 内部 ----

  _Entry _entry(String uri) =>
      _entries.putIfAbsent(uri, () => _Entry(this, uri));

  Future<Uint8List?> _load(
    String uri, {
    void Function(int received, int? total)? onProgress,
  }) {
    return _gate.run(() => source.load(uri, onProgress: onProgress));
  }

  /// 记账 + 淘汰：只丢「屏幕上没人看」的字节，滚回来时会从磁盘缓存立刻读回
  void _remember(String uri, int length) {
    _memBytes += length;
    if (_memBytes <= memLimitBytes && _entries.length <= memEntries) return;
    for (final e in _entries.values.toList(growable: false)) {
      if (_memBytes <= memLimitBytes) break;
      if (e.state.hasSubs) continue;
      final b = e.state.value.bytes;
      if (b == null) continue;
      _memBytes -= b.length;
      e.forgetBytes();
    }
  }
}

/// 单个 URI 的状态机。所有状态变更都走这里。
class _Entry {
  _Entry(this._owner, this.uri);

  final ThumbService _owner;
  final String uri;

  final _StateNotifier state = _StateNotifier(const ThumbState());

  bool _running = false;
  bool _waitingRetry = false;
  int _attempt = 0;
  Timer? _timer;
  bool _disposed = false;

  /// 服务端已明确回答「这个文件没有缩略图」（确定性失败）。
  ///
  /// 这是答案，不是故障：不进「未加载」统计，也不参与「全部重试」。
  bool _noThumb = false;

  bool get noThumb => _noThumb;

  /// 确保有人在加载。幂等：已就绪 / 正在跑 / 正等着重试都不会重复发起。
  void ensure() {
    if (_disposed) return;
    // 已就绪 / 已确定失败（服务端明说没有）/ 正在跑 / 正等重试：都不动
    if (state.value.ready || state.value.failed) return;
    if (_running || _waitingRetry) return;
    _start();
  }

  /// 无条件重来（用户点「重试」/ 直链失效）
  void restart() {
    if (_disposed) return;
    _timer?.cancel();
    _waitingRetry = false;
    _attempt = 0;
    // 之前可能是「直链 404」被误判成没有缩略图，强制重来时给一次机会
    _noThumb = false;
    if (_running) {
      // 已经有一条链在跑：等它结束再处理，避免两条链同时写同一个状态
      return;
    }
    _start();
  }

  void forgetBytes() {
    final cur = state.value;
    if (cur.bytes == null) return;
    state.value = ThumbState(phase: ThumbPhase.idle, kids: cur.kids);
  }

  /// 启动一次加载。
  ///
  /// [quiet] 为 true 时不切回「加载中」：用于已经失败过、正在后台悄悄重试的
  /// 情况 —— 否则界面会每隔一分钟又冒出一条进度线，用户以为又卡住了。
  void _start({bool quiet = false}) {
    if (_disposed) return;
    _running = true;
    if (!quiet) {
      final cur = state.value;
      state.value = ThumbState(
        phase: ThumbPhase.loading,
        bytes: cur.bytes,
        kids: cur.kids,
        progress: -1,
      );
    }
    unawaited(_run());
  }

  Future<void> _run() async {
    Uint8List? got;
    String? error;
    var terminal = false;
    try {
      got = await _owner._load(uri, onProgress: _onProgress);
    } on ThumbError catch (e) {
      error = e.message;
      terminal = e.terminal;
    } catch (e) {
      error = '缩略图获取失败';
    }
    _running = false;
    if (_disposed) return;

    if (got != null && got.isNotEmpty) {
      _attempt = 0;
      _timer?.cancel();
      _waitingRetry = false;
      state.value = ThumbState(
        phase: ThumbPhase.ready,
        bytes: got,
        progress: 1,
      );
      _owner._remember(uri, got.length);
      return;
    }

    final reason = error ?? '缩略图获取失败';
    if (terminal) {
      _timer?.cancel();
      _waitingRetry = false;
      // 服务端这一轮明确说没有缩略图（业务码 / 4xx / 空文件）。
      // 注意：服务端并不可靠地给出这个答案 —— 同一个文件隔一会儿可能又有图，
      // 所以只是「不再自动重试」，不往任何全局统计里记，也不弹提示。
      _noThumb = true;
      state.value = ThumbState(
        phase: ThumbPhase.failed,
        error: reason,
        bytes: state.value.bytes,
      );
      return;
    }
    // 暂时性失败：前三轮保持「加载中」（服务端现场转码往往就差这几秒），
    // 之后收起进度线、改画类型图标 —— 用户抱怨的「没有封面的文件一直挂着
    // 一条蓝色进度条」就是这里无限重试造成的。失败后仍按退避在后台重试，
    // 一旦成功会自动换成图片。
    if (_attempt >= 3) {
      state.value = ThumbState(
        phase: ThumbPhase.failed,
        error: reason,
        bytes: state.value.bytes,
      );
    }
    _scheduleRetry();
  }

  void _onProgress(int received, int? total) {
    if (_disposed) return;
    final cur = state.value;
    if (!cur.loading) return;
    final p = (total != null && total > 0)
        ? (received / total).clamp(0.0, 1.0).toDouble()
        : -1.0;
    if (p < 0 && cur.progress < 0) return;
    if (p >= 0 && (p - cur.progress).abs() < 0.02) return;
    state.value = ThumbState(
      phase: ThumbPhase.loading,
      bytes: cur.bytes,
      kids: cur.kids,
      progress: p,
    );
  }

  /// 暂时性失败：**保持「加载中」的外观**（进度线继续扫），退避后重试。
  ///
  /// 不设次数上限，但「屏幕上已经没人看」就停手，滚回来时 ensure 会重新接上。
  void _scheduleRetry() {
    final delays = ThumbService.retryDelays;
    if (delays.isEmpty) return;
    final delay = delays[_attempt < delays.length ? _attempt : delays.length - 1];
    _attempt++;
    _waitingRetry = true;
    _timer?.cancel();
    _timer = Timer(delay, () {
      _waitingRetry = false;
      if (_disposed || state.value.ready) return;
      if (!state.hasSubs) return; // 已经不在屏幕上了，别白耗流量
      // 已经失败过的：悄悄重试，不把界面拉回「加载中」
      _start(quiet: state.value.failed);
    });
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    state.dispose();
  }
}

/// 值得尝试缩略图的后缀黑名单：纯文本、代码、压缩包、安装包显然没有封面。
///
/// 用**黑名单**而不是白名单：服务端能不能出封面它自己最清楚（它会嗅探内容），
/// 客户端凭后缀猜只会误伤 —— 图床那种没有扩展名的图片以前就被直接跳过，
/// 于是整屏都是图标。
///
/// **TXT 明确在这里**：文本文件让服务端现场转码毫无意义（只会白等、白占并发），
/// 首屏那几张图反而被拖慢。文本的渲染交给预览 / 编辑器 / 阅读器自己。
const Set<String> thumbNoExts = <String>{
  'txt', 'text', 'md', 'markdown', 'log', 'nfo', 'csv', 'tsv',
  'json', 'xml', 'html', 'htm', 'js', 'ts', 'css', 'srt', 'ass', 'ssa',
  'ini', 'yml', 'yaml', 'conf', 'toml', 'bat', 'cmd', 'sh', 'py', 'dart',
  'java', 'kt', 'c', 'h', 'cpp', 'go', 'rs', 'sql', 'lrc',
  'zip', 'rar', '7z', 'tar', 'gz', 'bz2', 'xz', 'iso', 'apk', 'exe', 'msi',
  'dmg', 'pkg', 'deb', 'rpm', 'jar', 'ttf', 'otf', 'woff', 'woff2',
};

/// 纯文本类后缀（不给缩略图，也不需要预览缩略图）
bool isPlainTextName(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0 || dot == name.length - 1) return false;
  final ext = name.substring(dot + 1).toLowerCase();
  return ext == 'txt' ||
      ext == 'text' ||
      ext == 'md' ||
      ext == 'markdown' ||
      ext == 'log' ||
      ext == 'lrc' ||
      ext == 'srt' ||
      // 电子书：整本都在服务端转不出封面，白等一轮
      ext == 'epub' ||
      ext == 'mobi' ||
      ext == 'azw3';
}

/// 这个文件是否值得尝试缩略图（判不准就试，由服务端决定）
bool mayHaveThumb(FileItemModel f) {
  if (f.isDir) return false;
  final name = f.name;
  // 文本 / 字幕：明确不做缩略图（服务端转码对文本没有意义）
  if (isPlainTextName(name)) return false;
  if (FileType.isImage(f.type, name) ||
      FileType.isVideo(f.type, name) ||
      FileType.isAudio(f.type, name)) {
    return true;
  }
  final dot = name.lastIndexOf('.');
  if (dot < 0 || dot == name.length - 1) return true; // 没有扩展名：可能是图片
  return !thumbNoExts.contains(name.substring(dot + 1).toLowerCase());
}
