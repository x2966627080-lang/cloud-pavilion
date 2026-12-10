import 'dart:math' as math;

/// 长文本分块
///
/// 编辑器 / 阅读器都不能把整本书塞进一个 `TextField` 或一次排版：
/// Flutter 的文本布局对几十万字符是「全量算一遍」，几 MB 的 TXT 会让
/// UI 线程直接堵死（表现为打开就卡住、返回键也按不动）。
///
/// 这里按字符数把文本切成若干块，切点优先落在**换行之后**，并且不会
/// 把 UTF-16 代理对（emoji / 生僻字）切成两半，否则 substring 会产出
/// 半个字符，渲染时变 �。
class TxtChunker {
  TxtChunker._();

  /// 编辑器一块的字数。
  ///
  /// TextField 每敲一个字都会把整段重新排版一次，所以块不能大：
  /// 3000 字中文约 100 行，单帧排版 10ms 上下；6000 字就开始能感觉到
  /// 打字发涩，几万字直接卡死。再小则切块过碎（翻段太频繁）。
  static const int editorChunk = 3000;

  /// 把 [s] 切成不超过 [size] 个码元的块。
  ///
  /// 空串返回 `['']`（调用方不用特判）；切分保证 `chunks.join() == s`。
  static List<String> split(String s, {int size = editorChunk}) {
    if (s.isEmpty) return <String>[''];
    if (size <= 0) size = editorChunk;
    if (s.length <= size) return <String>[s];

    final out = <String>[];
    var i = 0;
    while (i < s.length) {
      final end = nextCut(s, i, size);
      out.add(s.substring(i, end));
      i = end;
    }
    return out;
  }

  /// 从 [i] 起、长度不超过 [size] 的切点（开区间上界）
  static int nextCut(String s, int i, int size) {
    var end = math.min(i + size, s.length);
    if (end >= s.length) return s.length;
    // 往回找最近的换行，让切点落在段尾（但不许退太远，
    // 否则一整段超长单行会让块退化成一两个字符）
    final nl = s.lastIndexOf('\n', end);
    if (nl > i + size ~/ 3) return nl + 1;
    // 没有合适的换行：硬切，但不能切在代理对中间
    if (end > i + 1 && _isHighSurrogate(s.codeUnitAt(end - 1))) end -= 1;
    return end;
  }

  /// 只算切点、不复制字符串（阅读器分段用，几 MB 也不会额外占内存）
  static List<int> cutStarts(String s, {int size = editorChunk}) {
    if (s.isEmpty) return <int>[0];
    if (size <= 0) size = editorChunk;
    final out = <int>[0];
    var i = 0;
    while (i < s.length) {
      i = nextCut(s, i, size);
      if (i >= s.length) break;
      out.add(i);
    }
    return out;
  }

  static bool _isHighSurrogate(int c) => c >= 0xD800 && c <= 0xDBFF;

  /// 块在全文中的起始下标（[split] 的逆运算，用于定位光标所在块）
  static List<int> starts(List<String> chunks) {
    final out = List<int>.filled(chunks.length, 0);
    var at = 0;
    for (var i = 0; i < chunks.length; i++) {
      out[i] = at;
      at += chunks[i].length;
    }
    return out;
  }

  /// 某个全文下标落在第几块
  static int indexOfOffset(List<int> starts, int offset) {
    if (starts.isEmpty) return 0;
    var lo = 0, hi = starts.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (starts[mid] <= offset) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }
}
