import 'dart:isolate';

import 'package:flutter/material.dart';

import 'TxtChunker.dart';

/// 一个章节
class TxtChapter {
  const TxtChapter(this.title, this.start, this.end);

  final String title;

  /// 在全书文本中的起止（end 不含）
  final int start;
  final int end;

  int get length => end - start;
}

/// 一句话（朗读用），带全书的字符偏移
class TxtSentence {
  const TxtSentence(this.offset, this.text);

  final int offset;
  final String text;
}

/// 解析好的 TXT 书
///
/// 章节识别用「行首 + 第X章/节/回 + 行尾」的保守规则：宁可少分一章，
/// 也不要把正文里的“第一章”当成标题（所以要求整行都是标题、且不超过
/// 一定长度）。识别不到就按整本一个章节处理。
class TxtBook {
  TxtBook(this.name, this.text, this.chapters);

  final String name;
  final String text;
  final List<TxtChapter> chapters;

  /// 章节标题正则：第X章 / 第X节 / 第X回 / 楔子 / 序章 / 番外 …
  static final RegExp chapterRe = RegExp(
    r'^[ \t\u3000]*(?:'
    r'第[0-9零一二三四五六七八九十百千万两]{1,9}[章节回卷集话篇部幕][^\n]{0,30}'
    r'|(?:楔子|序章|序言|前言|引子|尾声|后记|番外)[^\n]{0,20}'
    r')$',
    multiLine: true,
  );

  static String normalize(String raw) {
    var s = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    // 去掉 BOM 残留与零宽字符
    s = s.replaceAll('\uFEFF', '').replaceAll('\u200B', '');
    return s;
  }

  /// 直接给章节表（EPUB 这种自带目录的格式用）
  factory TxtBook.fromChapters(
      String name, String text, List<TxtChapter> chapters) {
    if (chapters.isEmpty) {
      return TxtBook(name, text, [TxtChapter(name, 0, text.length)]);
    }
    return TxtBook(name, text, chapters);
  }

  static TxtBook parse(String name, String raw) {
    final text = normalize(raw);
    final scan = _scanChapters(text);
    return _build(name, text, scan.$1, scan.$2);
  }

  /// 在后台 isolate 里分章。
  ///
  /// 几 MB 的 TXT 跑一次多行正则要几百毫秒，放在 UI 线程里就是「点开
  /// 阅读器先卡一下」。小文件走同步路径，省掉 isolate 启动开销。
  static Future<TxtBook> parseAsync(String name, String raw) async {
    if (raw.length < 400000) return parse(name, raw);
    final r = await Isolate.run(() => () {
          final text = normalize(raw);
          final scan = _scanChapters(text);
          return <Object>[text, scan.$1, scan.$2];
        }());
    return _build(
      name,
      r[0] as String,
      r[1] as List<int>,
      r[2] as List<String>,
    );
  }

  /// 扫描章节标题，返回（起点表, 标题表）
  static (List<int>, List<String>) _scanChapters(String text) {
    final starts = <int>[];
    final titles = <String>[];
    for (final m in chapterRe.allMatches(text)) {
      final title = m.group(0)!.trim();
      if (title.isEmpty) continue;
      starts.add(m.start);
      titles.add(title);
    }
    return (starts, titles);
  }

  static TxtBook _build(
      String name, String text, List<int> starts, List<String> titles) {
    // 至少要两处才当作分章，否则正文里偶然出现一行“第一章”会毁掉整本书
    if (starts.length < 2) {
      return TxtBook(name, text, [TxtChapter(name, 0, text.length)]);
    }
    final chapters = <TxtChapter>[];
    for (var i = 0; i < starts.length; i++) {
      // 第一章从 0 开始：书名页 / 简介并进第一章，不单独占一章
      final start = i == 0 ? 0 : starts[i];
      final end = i + 1 < starts.length ? starts[i + 1] : text.length;
      chapters.add(TxtChapter(_cleanTitle(titles[i]), start, end));
    }
    return TxtBook(name, text, chapters);
  }

  static String _cleanTitle(String t) =>
      t.replaceAll(RegExp(r'\s+'), ' ').trim();

  int get chapterCount => chapters.length;

  int chapterIndexAt(int offset) {
    if (chapters.isEmpty) return 0;
    var lo = 0, hi = chapters.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (chapters[mid].start <= offset) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  String chapterText(int index) {
    if (index < 0 || index >= chapters.length) return '';
    final c = chapters[index];
    return text.substring(c.start, c.end);
  }

  /// 一章切「段」的起点（相对章首，首项恒为 0）。
  ///
  /// 分页必须以段为单位：一整本没分章的书会被当成一章，若直接对该章
  /// 做 TextPainter 二分排版，就是上万次全量布局 —— 打开阅读器直接卡死。
  static List<int> segmentStarts(String text, {int size = 1800}) =>
      TxtChunker.cutStarts(text, size: size);

  /// 朗读切块：按标点把文本切成「一整块一次合成」的片段
  ///
  /// 逐句合成的问题是每句都要一次 WebSocket 往返：句与句之间会有明显空白。
  /// 这里把一段话（约 [maxChars] 字）作为一次请求，块内句子之间由微软自己
  /// 处理停顿，块尾又正好落在标点上 —— 换块时听起来就是正常的句间停顿。
  /// [firstMax] 只作用于第一块：点朗读后先出一小段声音，别让人等太久。
  static List<TxtSentence> speakChunks(
    String s,
    int baseOffset, {
    int maxChars = 420,
    int? firstMax,
  }) {
    final out = <TxtSentence>[];
    if (s.isEmpty) return out;
    final n = s.length;
    var i = 0;
    while (i < n) {
      // 跳过块首空白
      while (i < n && _isSpace(s[i])) {
        i++;
      }
      if (i >= n) break;
      final start = i;
      final limit =
          out.isEmpty && firstMax != null && firstMax > 0 ? firstMax : maxChars;
      if (start + limit >= n) {
        final t = s.substring(start).trim();
        if (t.isNotEmpty) out.add(TxtSentence(baseOffset + start, t));
        break;
      }
      // 在右半段里往回找最近的「句子结束」，找不到就硬切
      final hard = start + limit;
      final floor = start + limit ~/ 2;
      var cut = hard;
      for (var j = hard; j > floor; j--) {
        final c = s[j - 1];
        if (c == '\n' ||
            c == '。' ||
            c == '！' ||
            c == '？' ||
            c == '…' ||
            c == '”' ||
            c == '.') {
          cut = j;
          break;
        }
      }
      final t = s.substring(start, cut).trim();
      if (t.isNotEmpty) out.add(TxtSentence(baseOffset + start, t));
      i = cut;
    }
    return out;
  }

  static bool _isSpace(String c) =>
      c == ' ' || c == '\n' || c == '\r' || c == '\t' || c == '\u3000';

  /// 把一章切成句子（。！？…结尾 + 换行），用于逐句朗读
  static List<TxtSentence> splitSentences(String s, int baseOffset,
      {int maxLen = 120}) {
    final out = <TxtSentence>[];
    final buf = StringBuffer();
    var start = 0;
    void flush(int end) {
      final t = buf.toString().trim();
      if (t.isNotEmpty) out.add(TxtSentence(baseOffset + start, t));
      buf.clear();
    }

    for (var i = 0; i < s.length; i++) {
      final ch = s[i];
      if (buf.isEmpty) start = i;
      buf.write(ch);
      final isEnd = ch == '。' ||
          ch == '！' ||
          ch == '？' ||
          ch == '…' ||
          ch == '”' && buf.length > 1 ||
          ch == '\n';
      if (isEnd && buf.length >= 2) {
        flush(i + 1);
        continue;
      }
      if (buf.length >= maxLen) {
        flush(i + 1);
      }
    }
    flush(s.length);
    return out;
  }
}

/// 分页：按可用宽高把一章切成若干页（返回每页的起始字符下标）
///
/// 用二分查找“这一页最多能放多少个字”，测量交给 [TextPainter]，
/// 这样任何字号 / 行距 / 屏幕宽度都不用改代码。
class TxtPaginator {
  TxtPaginator._();

  static List<int> pageStarts(
    String text,
    TextStyle style,
    double width,
    double height,
  ) {
    if (text.isEmpty || width <= 0 || height <= 0) return const [0];
    final starts = <int>[0];
    final tp = TextPainter(textDirection: TextDirection.ltr, maxLines: null);

    bool fits(String s) {
      tp.text = TextSpan(text: s, style: style);
      tp.layout(maxWidth: width);
      return tp.height <= height;
    }

    var offset = 0;
    var prev = 0;
    var guard = 0;
    while (offset < text.length && guard++ < 20000) {
      final remaining = text.length - offset;
      // 剩下的一屏放得下：直接收尾
      if (fits(text.substring(offset))) {
        offset = text.length;
        break;
      }

      // 以「上一页的字数」为基准估一个上界，避免每次都拿整章去排版
      // （一章上万字时，全文排版一次就要几十毫秒，页面会卡）
      final cap = prev > 0 ? (prev * 4).clamp(600, 12000) : 4000;
      var hi = remaining < cap ? remaining : cap;
      var best = 0;
      while (hi < remaining && fits(text.substring(offset, offset + hi))) {
        best = hi;
        hi = hi * 2 < remaining ? hi * 2 : remaining;
      }
      var lo = best + 1;
      var top = hi;
      while (lo <= top) {
        final mid = (lo + top) >> 1;
        if (fits(text.substring(offset, offset + mid))) {
          best = mid;
          lo = mid + 1;
        } else {
          top = mid - 1;
        }
      }
      if (best <= 0) best = 1; // 极端情况（字号巨大）也至少前进一个字

      // 不额外跳过换行：保证「每页切出来的文本」就是二分时量过的文本，
      // 否则下一页会带着没量过的换行，可能超出屏幕高度。
      offset += best;
      prev = best;
      if (offset < text.length) starts.add(offset);
    }
    tp.dispose();
    return starts;
  }
}
