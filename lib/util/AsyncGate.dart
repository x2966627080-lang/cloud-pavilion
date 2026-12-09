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
class AsyncGate {
  AsyncGate(this.maxConcurrent) : assert(maxConcurrent > 0);

  /// 允许同时进行的任务数
  final int maxConcurrent;

  int _running = 0;
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();

  /// 当前排队中的任务数（调试用）
  int get waiting => _waiters.length;

  Future<T> run<T>(Future<T> Function() task) async {
    if (_running >= maxConcurrent) {
      final waiter = Completer<void>();
      _waiters.add(waiter);
      await waiter.future;
    } else {
      _running++;
    }
    try {
      return await task();
    } finally {
      // 释放名额：优先交给排队的下一个，没人等就减少计数
      if (_waiters.isNotEmpty) {
        _waiters.removeFirst().complete();
      } else {
        _running--;
      }
    }
  }
}
