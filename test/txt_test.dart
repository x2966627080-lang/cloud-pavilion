import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cloudpavilion/txt/TxtBook.dart';
import 'package:cloudpavilion/txt/TxtChunker.dart';
import 'package:cloudpavilion/txt/TxtCodec.dart';

Uint16List loadGbk() {
  final b = File('assets/gbk_table.bin').readAsBytesSync();
  return b.buffer.asUint16List(b.offsetInBytes, b.lengthInBytes ~/ 2);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    TxtCodec.tableOverride = loadGbk();
  });

  group('TXT 编码识别', () {
    test('UTF-8 带 BOM', () async {
      final bytes = Uint8List.fromList(
          [0xEF, 0xBB, 0xBF, ...'中文小说'.codeUnits.map((e) {
        return e; // 占位，下面用 utf8 编码更准确
      })]);
      // 上面这种写法对非 ASCII 不对，改用 utf8 编码
      final ok = Uint8List.fromList([0xEF, 0xBB, 0xBF, ..._utf8('中文小说')]);
      final r = await TxtCodec.decode(ok);
      expect(r.encoding, 'UTF-8');
      expect(r.text, '中文小说');
      expect(bytes, isNotEmpty);
    });

    test('UTF-16LE（BOM）', () async {
      final body = <int>[];
      for (final c in '这是UTF16'.codeUnits) {
        body.addAll([c & 0xFF, c >> 8]);
      }
      final r = await TxtCodec.decode(Uint8List.fromList([0xFF, 0xFE, ...body]));
      expect(r.encoding, 'UTF-16LE');
      expect(r.text, '这是UTF16');
    });

    test('GBK（中文小说最常见的另一种编码）', () async {
      // 中文测试 = D6D0 CEC4 B2E2 CAD4
      final r = await TxtCodec.decode(Uint8List.fromList(
          [0xD6, 0xD0, 0xCE, 0xC4, 0xB2, 0xE2, 0xCA, 0xD4]));
      expect(r.encoding, 'GBK');
      expect(r.text, '中文测试');
    });

    test('GBK 与 ASCII 混排', () async {
      final r = await TxtCodec.decode(
          Uint8List.fromList([0x48, 0x69, 0x3A, 0xD6, 0xD0]));
      expect(r.text, 'Hi:中');
    });

    test('纯 ASCII 走 UTF-8', () async {
      final r = await TxtCodec.decode(Uint8List.fromList('hello'.codeUnits));
      expect(r.encoding, 'UTF-8');
      expect(r.text, 'hello');
    });
  });

  group('章节识别', () {
    const src = '简介：这是一本书\n\n第一章 起点\n正文一\n\n第二章 转折\n正文二\n\n第三章 结束\n正文三\n';

    test('按“第X章”分章，简介并入第一章', () {
      final b = TxtBook.parse('测试.txt', src);
      expect(b.chapterCount, 3);
      expect(b.chapters[0].start, 0);
      expect(b.chapters[0].title, '第一章 起点');
      expect(b.chapterText(0), contains('简介'));
      expect(b.chapterText(1), contains('正文二'));
    });

    test('章节定位', () {
      final b = TxtBook.parse('测试.txt', src);
      final idx = b.text.indexOf('正文二');
      expect(b.chapterIndexAt(idx), 1);
    });

    test('找不到章节就整本一章', () {
      final b = TxtBook.parse('a.txt', '随便一段文字\n还有一行');
      expect(b.chapterCount, 1);
      expect(b.chapters.single.title, 'a.txt');
    });

    test('正文里带“第一章”的长句子不算标题', () {
      final b = TxtBook.parse('a.txt',
          '他说：“第一章写得很差。”\n这是正文。\n第二章 新开始\n内容\n第三章 尾声\n完\n');
      // 引号里那句不是整行、也没匹配格式，所以只有两个标题命中
      expect(b.chapterCount, 2);
      expect(b.chapters[0].title, '第二章 新开始');
    });
  });


  group('分块（编辑器用）', () {
    test('小块不分', () {
      expect(TxtChunker.split('abc', size: 100), ['abc']);
    });

    test('按换行切，且拼回去等于原文', () {
      final text = List.generate(50, (i) => '第 $i 行内容').join('\n');
      final chunks = TxtChunker.split(text, size: 60);
      expect(chunks.length, greaterThan(1));
      expect(chunks.join(), text);
      for (final c in chunks) {
        expect(c.length, lessThanOrEqualTo(60));
      }
    });

    test('超长单行也不会切出空块', () {
      final text = 'a' * 500;
      final chunks = TxtChunker.split(text, size: 100);
      expect(chunks.join(), text);
      for (final c in chunks) {
        expect(c, isNotEmpty);
        expect(c.length, lessThanOrEqualTo(100));
      }
    });

    test('不切断 emoji / 生僻字的代理对', () {
      // 😀 是代理对；每 2 个字符切一刀必然落在它中间
      final text = '😀' * 9;
      final chunks = TxtChunker.split(text, size: 3);
      expect(chunks.join(), text);
      for (final c in chunks) {
        // 每个块自身必须是合法 UTF-16（没有孤立代理码元）
        for (var i = 0; i < c.length; i++) {
          final u = c.codeUnitAt(i);
          final isHigh = u >= 0xD800 && u <= 0xDBFF;
          final isLow = u >= 0xDC00 && u <= 0xDFFF;
          if (isHigh) {
            expect(i + 1 < c.length, isTrue);
            final n = c.codeUnitAt(i + 1);
            expect(n >= 0xDC00 && n <= 0xDFFF, isTrue);
            i++;
          } else {
            expect(isLow, isFalse);
          }
        }
      }
    });

    test('切点表与分块结果一致', () {
      final text = List.generate(30, (i) => '行 $i').join('\n');
      final starts = TxtChunker.cutStarts(text, size: 40);
      final chunks = TxtChunker.split(text, size: 40);
      expect(starts.length, chunks.length);
      expect(starts.first, 0);
      expect(TxtChunker.indexOfOffset(starts, text.length - 1),
          starts.length - 1);
    });
  });

  group('大文件在 isolate 里分章', () {
    test('几十万字也能分完，且章节表正确', () async {
      final big = List.generate(
        30000,
        (i) => '第${i + 1}章 标题${i + 1}\n这是第 ${i + 1} 章的正文，'
            '放一些字让它有一点长度。',
      ).join('\n');
      expect(big.length, greaterThan(400000)); // 确认走了 isolate 分支
      final book = await TxtBook.parseAsync('big.txt', big);
      expect(book.chapterCount, 30000);
      expect(book.chapters.first.start, 0);
      expect(book.chapters.last.end, book.text.length);
    });
  });

  group('朗读切块（整块合成用）', () {
    test('按标点切，每块不超过上限', () {
      final text = List.generate(
        60,
        (i) => '这是第 $i 句，用来测试朗读切块是不是按标点断开。',
      ).join();
      final chunks = TxtBook.speakChunks(text, 0, maxChars: 200);
      expect(chunks.length, greaterThan(1));
      for (final c in chunks) {
        expect(c.text.length, lessThanOrEqualTo(200 + 20));
        expect(c.text, isNotEmpty);
      }
      // 切点落在句号后
      for (var i = 0; i < chunks.length - 1; i++) {
        expect(chunks[i].text.endsWith('。'), isTrue);
      }
    });

    test('块拼起来就是原文（忽略被裁掉的空白）', () {
      final text = '第一句。第二句！第三句？\n第四句……第五句' * 20;
      final chunks = TxtBook.speakChunks(text, 0, maxChars: 120);
      final joined = chunks.map((e) => e.text).join();
      expect(joined.replaceAll(RegExp(r'\s'), ''),
          text.replaceAll(RegExp(r'\s'), ''));
    });

    test('offset 对得上（块首在原文里的位置）', () {
      const text = '甲乙丙丁。戊己庚辛。壬癸。';
      final chunks = TxtBook.speakChunks(text, 100, maxChars: 6);
      for (final c in chunks) {
        final local = c.offset - 100;
        expect(text.substring(local, local + c.text.length), c.text);
      }
    });

    test('第一块可以更短（点朗读先出声）', () {
      final text = '甲' * 300;
      final chunks = TxtBook.speakChunks(text, 0, maxChars: 200, firstMax: 50);
      expect(chunks.first.text.length, lessThanOrEqualTo(50));
      expect(chunks.length, greaterThan(1));
    });

    test('短文本就一块，空文本没有块', () {
      expect(TxtBook.speakChunks('只有一句话。', 0).length, 1);
      expect(TxtBook.speakChunks('   ', 0), isEmpty);
      expect(TxtBook.speakChunks('', 0), isEmpty);
    });

    test('超长无标点也能切（不会卡在硬切上）', () {
      final text = 'a' * 1000;
      final chunks = TxtBook.speakChunks(text, 0, maxChars: 100);
      expect(chunks.length, 10);
      expect(chunks.map((e) => e.text).join(), text);
    });
  });

  group('逐句切分', () {
    test('按句号问号叹号换行切，偏移正确', () {
      const t = '第一句。第二句！第三句？\n第四句';
      final list = TxtBook.splitSentences(t, 100);
      expect(list.length, 4);
      expect(list.first.text, '第一句。');
      expect(list.first.offset, 100);
      expect(list[1].text, '第二句！');
      expect(list[3].text, '第四句');
    });

    test('空文本不产生句子', () {
      expect(TxtBook.splitSentences('   \n\n', 0), isEmpty);
    });
  });

  group('分页', () {
    test('页首递增、覆盖全文、每页都放得下', () {
      final text = List.generate(60, (i) => '这是第 $i 段文字，用来测试分页是否正确。').join('\n');
      const style = TextStyle(fontSize: 20, height: 1.6);
      final starts = TxtPaginator.pageStarts(text, style, 320, 520);
      expect(starts.first, 0);
      expect(starts.length, greaterThan(1));
      for (var i = 1; i < starts.length; i++) {
        expect(starts[i], greaterThan(starts[i - 1]));
      }
      // 最后一页的起点必须小于全文长度
      expect(starts.last, lessThan(text.length));
      // 每页内容高度都不超过可用高度
      for (var i = 0; i < starts.length; i++) {
        final end = i + 1 < starts.length ? starts[i + 1] : text.length;
        final tp = TextPainter(
          text: TextSpan(text: text.substring(starts[i], end), style: style),
          textDirection: TextDirection.ltr,
        );
        tp.layout(maxWidth: 320);
        expect(tp.height, lessThanOrEqualTo(520 + 0.5));
        tp.dispose();
      }
    });

    test('空文本也有第 0 页', () {
      expect(TxtPaginator.pageStarts('', const TextStyle(), 300, 300), [0]);
    });
  });
}

List<int> _utf8(String s) {
  final out = <int>[];
  for (final r in s.runes) {
    if (r < 0x80) {
      out.add(r);
    } else if (r < 0x800) {
      out.addAll([0xC0 | (r >> 6), 0x80 | (r & 0x3F)]);
    } else if (r < 0x10000) {
      out.addAll([0xE0 | (r >> 12), 0x80 | ((r >> 6) & 0x3F), 0x80 | (r & 0x3F)]);
    } else {
      out.addAll([
        0xF0 | (r >> 18),
        0x80 | ((r >> 12) & 0x3F),
        0x80 | ((r >> 6) & 0x3F),
        0x80 | (r & 0x3F),
      ]);
    }
  }
  return out;
}
