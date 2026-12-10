import 'package:flutter_test/flutter_test.dart';

import 'package:cloudpavilion/audio/Lyric.dart';

void main() {
  group('LRC 解析', () {
    test('基本行 + 多时间戳共用一句', () {
      final l = Lyric.parse('''
[ti:晴天]
[ar:周杰伦]
[00:01.00]故事的小黄花
[00:05.50][01:20.00]从出生那年就飘着
''');
      expect(l, isNotNull);
      expect(l!.title, '晴天');
      expect(l.artist, '周杰伦');
      expect(l.lines.length, 3);
      expect(l.lines[0].time, const Duration(seconds: 1));
      expect(l.lines[1].text, '从出生那年就飘着');
      expect(l.lines[2].time, const Duration(minutes: 1, seconds: 20));
      // 排序保证递增（歌里常把重复段落写在一起）
      for (var i = 1; i < l.lines.length; i++) {
        expect(l.lines[i].time >= l.lines[i - 1].time, isTrue);
      }
    });

    test('毫秒写法：[mm:ss.xxx] 与 [mm:ss.xx] 都按毫秒算', () {
      final l = Lyric.parse('[00:01.500]a\n[00:02.25]b\n[00:03]c')!;
      expect(l.lines[0].time, const Duration(seconds: 1, milliseconds: 500));
      expect(l.lines[1].time, const Duration(seconds: 2, milliseconds: 250));
      expect(l.lines[2].time, const Duration(seconds: 3));
    });

    test('没有时间轴时当作纯文本歌词（不崩、可整段展示）', () {
      final l = Lyric.parse('第一句\n第二句\n\n第三句')!;
      expect(l.hasTimestamps, isFalse);
      expect(l.lines.length, 3);
      expect(l.lines.first.text, '第一句');
    });

    test('空内容返回 null', () {
      expect(Lyric.parse('   \n\n'), isNull);
      expect(Lyric.parse(''), isNull);
    });

    test('indexAt：二分定位当前行', () {
      final l = Lyric.parse('[00:10.00]A\n[00:20.00]B\n[00:30.00]C')!;
      expect(l.indexAt(const Duration(seconds: 5)), -1, reason: '还没开始');
      expect(l.indexAt(const Duration(seconds: 10)), 0);
      expect(l.indexAt(const Duration(seconds: 19)), 0);
      expect(l.indexAt(const Duration(seconds: 20)), 1);
      expect(l.indexAt(const Duration(seconds: 99)), 2, reason: '最后一行一直保持');
    });
  });
}
