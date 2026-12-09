import 'dart:async';
import 'dart:collection';

/// 极简异步闸门：限制同时进行的异步任务数。
///
/// 缩略图这类「一屏几十个」的请求如果全部同时发出，会有两个后果：
/// 1. 服务端要同时生成几十张缩略图（Cloudreve 是现场转码，很吃 CPU），
///    排不过来就直接 503，网页端大量缩略图空白的根源也在这里；
/// 2. 几十条连接互相抢带宽和 TLS 握手，单张反而更慢。
///
/// 排队限流后总耗时通常更短，失败率也明显下降。
///
/// **排队超时**：真实网络里总会有请求卡在半路（服务端接了连接却迟迟不回数据）。
/// 若不设上限，几个卡死的任务就能把名额全部占住，后面的图永远轮不到，
/// 表现就是「列表一直等、缩略图一个都不出来」。所以排队超过 [queueTimeout]
/// 就直接放弃（抛 [TimeoutException]），由调用方稍后重试。
class AsyncGate {
  AsyncGate(
    this.maxConcurrent, {
    this.queueTimeout = const Duration(seconds: 25),
    this.minInterval = Duration.zero,
  }) : assert(maxConcurrent > 0);

  /// 允许同时进行的任务数
  final int maxConcurrent;

  /// 排队等待名额的上限；**null 表示一直等**。
  ///
  /// 家用服务器 + 机械硬盘的场景下，请求慢是常态而不是故障：
  /// 排队被掐断只会让「本来再过两秒就能拿到」的图片变成失败重来。
  final Duration? queueTimeout;

  /// 两次「开始」之间的最小间隔（匀速放行）。
  ///
  /// 只限并发是不够的：一屏 30 张图会在同一瞬间把 30 个请求排好队，
  /// 名额一空就立刻补位，服务端看到的仍是一串密不透风的请求，缩略图现场
  /// 转码扛不住就 503。加上间隔后请求变成匀速的，成功率明显更高。
  final Duration minInterval;

  int _running = 0;
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();

  /// 下一次允许开始的时间（毫秒时间戳）
  int _nextStartAt = 0;

  /// 当前排队中的任务数（调试用）
  int get waiting => _waiters.length;

  /// 当前正在执行的任务数（调试用）
  int get running => _running;

  /// 排队取名额：拿到名额才继续，否则抛 [TimeoutException]
  Future<void> _acquire() async {
    if (_running < maxConcurrent) {
      _running++;
      return;
    }
    final waiter = Completer<void>();
    _waiters.add(waiter);
    final cap = queueTimeout;
    if (cap == null) {
      await waiter.future;
      return;
    }
    try {
      await waiter.future.timeout(cap);
    } on TimeoutException {
      // 超时与「刚好被放行」可能撞在同一拍：名额已经交到手上就不能丢，
      // 否则这个名额会永久泄漏（队列里没人再持有它）。
      if (!waiter.isCompleted) {
        _waiters.remove(waiter);
        rethrow;
      }
    }
  }

  /// 释放名额：优先交给排队的下一个，没人等就减少计数
  void _release() {
    if (_waiters.isNotEmpty) {
      _waiters.removeFirst().complete();
    } else {
      _running--;
    }
  }

  Future<T> run<T>(Future<T> Function() task) async {
    await _acquire();
    try {
      await _pace();
      return await task();
    } finally {
      _release();
    }
  }

  /// 匀速放行：距上一次「开始」不足 [minInterval] 就等一下
  Future<void> _pace() async {
    if (minInterval <= Duration.zero) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now < _nextStartAt) {
      await Future.delayed(Duration(milliseconds: _nextStartAt - now));
    }
    _nextStartAt = DateTime.now().millisecondsSinceEpoch +
        minInterval.inMilliseconds;
  }
}
