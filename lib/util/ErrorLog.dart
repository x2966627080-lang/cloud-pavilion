import 'package:flutter/foundation.dart';

/// 一条错误记录
class ErrorRecord {
  ErrorRecord({
    required this.at,
    required this.message,
    required this.location,
    required this.stack,
    this.where = '',
  });

  final DateTime at;

  /// 异常本身的 toString()（例如 `RangeError (length): ...`）
  final String message;

  /// 第一条属于本 App 的栈帧，形如 `lib/page/index/index.dart:325:42`
  final String location;

  /// 完整栈
  final String stack;

  /// 可选的来源标记（谁报的）
  final String where;
}

/// 全局错误登记处（只留最近若干条，供「错误日志」页查看 / 复制）
///
/// 线上 release 里用户只能看到一个 toast，光凭一句「RangeError」无法定位。
/// 这里把异常、第一条 App 栈帧和完整栈都留下来，界面上能直接复制发给开发者。
class ErrorLog {
  ErrorLog._();

  static const int _max = 30;

  static final List<ErrorRecord> records = <ErrorRecord>[];

  /// 记录条数变化（界面用它刷新）
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  static void add(Object error, StackTrace? stack, {String where = ''}) {
    final rec = ErrorRecord(
      at: DateTime.now(),
      message: error.toString(),
      location: firstAppFrame(stack),
      stack: stack?.toString() ?? '',
      where: where,
    );
    records.insert(0, rec);
    if (records.length > _max) records.removeRange(_max, records.length);
    revision.value++;
    // 同时打到日志里，接 adb 时也能看到
    debugPrint('[ErrorLog] ${rec.message} @ ${rec.location}\n${rec.stack}');
  }

  /// 从栈里取第一条属于 `package:cloudpavilion/` 的帧
  static String firstAppFrame(StackTrace? stack) {
    if (stack == null) return '';
    for (final line in stack.toString().split('\n')) {
      final i = line.indexOf('package:cloudpavilion/');
      if (i < 0) continue;
      final tail = line.substring(i + 'package:cloudpavilion/'.length);
      final end = tail.indexOf(')');
      if (end > 0) return tail.substring(0, end).trim();
    }
    return '';
  }

  static String dump() {
    if (records.isEmpty) return '（暂无错误记录）';
    final b = StringBuffer();
    for (var i = 0; i < records.length; i++) {
      final r = records[i];
      b.writeln('#${i + 1} ${_time(r.at)}');
      b.writeln('位置：${r.location.isEmpty ? '（未知）' : r.location}');
      b.writeln('错误：${r.message}');
      if (r.where.isNotEmpty) b.writeln('来源：${r.where}');
      if (r.stack.isNotEmpty) {
        b.writeln(r.stack.trim());
      }
      b.writeln('----');
    }
    return b.toString();
  }

  static void clear() {
    records.clear();
    revision.value++;
  }

  static String _time(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }
}
