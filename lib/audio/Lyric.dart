/// LRC 歌词模型与解析。
///
/// 只做纯字符串处理，不碰网络、不碰 UI，方便单元测试。
library;

/// 一行歌词（带时间点）
class LyricLine {
  final Duration time;
  final String text;

  const LyricLine(this.time, this.text);

  @override
  String toString() => '${time.inMilliseconds}ms $text';
}

/// 一份歌词
class Lyric {
  const Lyric({
    required this.lines,
    this.title,
    this.artist,
    this.album,
    this.hasTimestamps = true,
  });

  final List<LyricLine> lines;
  final String? title;
  final String? artist;
  final String? album;

  /// 是否带时间轴。不带的话（纯文本歌词）只能整段展示，无法逐行高亮。
  final bool hasTimestamps;

  bool get isEmpty => lines.isEmpty;

  /// 当前应该高亮第几行：最后一个「时间 <= position」的行。
  ///
  /// 还没到第一行时返回 -1（界面据此不高亮任何行）。
  int indexAt(Duration position) {
    if (lines.isEmpty) return -1;
    var lo = 0;
    var hi = lines.length - 1;
    var ans = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (lines[mid].time <= position) {
        ans = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return ans;
  }

  static final RegExp _meta = RegExp(r'^\[(ti|ar|al|by|offset|re|ve):(.*)\]$');
  static final RegExp _stamp = RegExp(r'\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]');

  /// 解析 LRC 文本，解析不出任何歌词时返回 null。
  ///
  /// 兼容：
  /// - 一行多个时间戳 `[00:12.34][01:20.00]歌词`
  /// - `[mm:ss]` 无毫秒、`[mm:ss.xx]` 百分秒、`[mm:ss.xxx]` 毫秒
  /// - 元数据行 `[ti:]` `[ar:]` `[al:]`（其余忽略）
  /// - 完全不带时间戳的纯文本歌词（[hasTimestamps] = false）
  static Lyric? parse(String raw) {
    if (raw.trim().isEmpty) return null;
    var text = raw;
    if (text.startsWith('\uFEFF')) text = text.substring(1); // BOM

    final timed = <LyricLine>[];
    final plain = <String>[];
    String? title;
    String? artist;
    String? album;

    for (var rawLine in text.split(RegExp(r'\r\n|\r|\n'))) {
      final line = rawLine.trimRight();
      if (line.isEmpty) continue;

      final meta = _meta.firstMatch(line.trim());
      if (meta != null) {
        final value = meta.group(2)?.trim() ?? '';
        switch (meta.group(1)) {
          case 'ti':
            title = value;
          case 'ar':
            artist = value;
          case 'al':
            album = value;
        }
        continue;
      }

      final matches = _stamp.allMatches(line).toList();
      if (matches.isEmpty) {
        // 没时间戳：当纯文本歌词收集（同时去掉常见的占位说明）
        plain.add(line.trim());
        continue;
      }
      // 时间戳之后才是正文（一行可能有多个时间戳共用同一段文字）
      final body = line.substring(matches.last.end).trim();
      for (final m in matches) {
        final min = int.tryParse(m.group(1) ?? '') ?? 0;
        final sec = int.tryParse(m.group(2) ?? '') ?? 0;
        final fracRaw = m.group(3) ?? '';
        var ms = 0;
        if (fracRaw.isNotEmpty) {
          // 两位是百分秒，三位是毫秒
          ms = fracRaw.length == 1
              ? int.parse(fracRaw) * 100
              : fracRaw.length == 2
                  ? int.parse(fracRaw) * 10
                  : int.parse(fracRaw.padRight(3, '0').substring(0, 3));
        }
        timed.add(LyricLine(
          Duration(minutes: min, seconds: sec, milliseconds: ms),
          body,
        ));
      }
    }

    if (timed.isEmpty) {
      final lines = plain.where((e) => e.isNotEmpty).toList();
      if (lines.isEmpty) return null;
      return Lyric(
        lines: lines.map((e) => LyricLine(Duration.zero, e)).toList(),
        title: title,
        artist: artist,
        album: album,
        hasTimestamps: false,
      );
    }

    timed.sort((a, b) => a.time.compareTo(b.time));
    return Lyric(
      lines: timed,
      title: title,
      artist: artist,
      album: album,
    );
  }
}
