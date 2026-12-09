import 'package:flutter/foundation.dart';

/// 缩略图失败登记处（顺带做轻量诊断）。
///
/// 服务端给缩略图是「现场转码」，并行一多就 503 / 超时；这类失败如果只是
/// 静默变成类型图标，用户看到的就是「有些图一直不加载，也不知道为什么」。
/// 这里把失败的图和原因记下来，页面底部就能提示「N 张缩略图未加载」，
/// 点一下按原因列出并通过 [retryAll] 重新加载一遍。
///
/// 只登记「可重试」的失败（503 / 超时 / 网络 / 坏数据）；
/// 文件本来就没有缩略图（业务码失败）不登记，避免永远挂着一条提示。
class ThumbDiag {
  ThumbDiag._();

  /// 当前失败的缩略图数量（0 时页面不显示提示条）
  static final ValueNotifier<int> pending = ValueNotifier<int>(0);

  /// 手动重试信号：值 +1 即代表「全部重来一遍」
  static final ValueNotifier<int> retryEpoch = ValueNotifier<int>(0);

  /// uri -> 失败原因（同一张图多次失败只保留最后一次）
  static final Map<String, String> _reasons = {};

  static Map<String, String> get reasons => Map.unmodifiable(_reasons);

  /// 按原因统计，如 `{HTTP 503: 12, 超时: 3}`
  static Map<String, int> get summary {
    final out = <String, int>{};
    for (final r in _reasons.values) {
      out[r] = (out[r] ?? 0) + 1;
    }
    return out;
  }

  static void fail(String uri, String reason) {
    _reasons[uri] = reason;
    pending.value = _reasons.length;
  }

  static void ok(String uri) {
    if (_reasons.remove(uri) != null) pending.value = _reasons.length;
  }

  /// 清空并按原因重新加载（页面上的「重试」按钮）
  static void retryAll() {
    _reasons.clear();
    pending.value = 0;
    retryEpoch.value++;
  }

  /// 仅清空计数（换目录时用，避免上一个目录的失败数挂在新目录上）
  static void reset() {
    if (_reasons.isEmpty) return;
    _reasons.clear();
    pending.value = 0;
  }

  /// 把异常翻译成一句人话，便于用户截图反馈
  static String reasonOf(Object e) {
    final s = e.toString();
    if (s.contains('HTTP 503')) return 'HTTP 503（服务端忙）';
    if (s.contains('超时') || s.contains('Timeout')) return '超时';
    if (s.contains('不是图片') || s.contains('空文件')) return '返回的不是图片';
    if (s.startsWith('HTTP ')) return s.split(' ').take(2).join(' ');
    return '网络错误';
  }
}
