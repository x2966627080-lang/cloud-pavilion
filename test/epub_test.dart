import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cloudpavilion/txt/EpubLoader.dart';

/// 造一本最小可用的 EPUB
Uint8List makeEpub({
  String opf = _opf,
  Map<String, String> extra = const {},
  bool withContainer = true,
}) {
  final a = Archive();
  void add(String name, String content) {
    final bytes = utf8.encode(content);
    a.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  add('mimetype', 'application/epub+zip');
  if (withContainer) {
    add(
      'META-INF/container.xml',
      '<?xml version="1.0"?><container version="1.0" '
      'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
      '<rootfiles><rootfile full-path="OEBPS/content.opf" '
      'media-type="application/oebps-package+xml"/></rootfiles></container>',
    );
  }
  add('OEBPS/content.opf', opf);
  add('OEBPS/c1.xhtml', _xhtml1);
  add('OEBPS/c2.xhtml', _xhtml2);
  add('OEBPS/deep/c3.xhtml', _xhtml3);
  extra.forEach(add);
  return Uint8List.fromList(ZipEncoder().encode(a)!);
}

const String _opf = '''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>测试小说</dc:title>
    <dc:creator>某作者</dc:creator>
  </metadata>
  <manifest>
    <item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>
    <item id="c2" href="c2.xhtml" media-type="application/xhtml+xml"/>
    <item id="c3" href="deep/c3.xhtml" media-type="application/xhtml+xml"/>
    <item id="css" href="style.css" media-type="text/css"/>
  </manifest>
  <spine>
    <itemref idref="c1"/>
    <itemref idref="c2"/>
    <itemref idref="c3"/>
  </spine>
</package>''';

const String _xhtml1 = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>文件标题不该被用</title><style>p{color:red}</style></head>
<body>
<h1>第一章 开端</h1>
<p>第一段文字，包含 &amp; 符号和&nbsp;空格。</p>
<p>第二段：&lt;标签&gt; 与 &#20013; 数字实体。</p>
<script>var x = 1;</script>
</body></html>''';

const String _xhtml2 = '''<html><body>
<h2>第二章 转折</h2>
<div>这是一个 div 段落。</div>
<div>这是另一个<div>嵌套</div>段落。</div>
</body></html>''';

const String _xhtml3 = '''<html><body>
<p>没有标题的一节。</p>
</body></html>''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('解析基本结构：标题、作者、章节顺序', () {
    final doc = EpubLoader.parse(makeEpub());
    expect(doc.title, '测试小说');
    expect(doc.author, '某作者');
    expect(doc.chapters.length, 3);
    expect(doc.chapters[0].title, '第一章 开端');
    expect(doc.chapters[1].title, '第二章 转折');
    // 没有 h1/h2 的那节退化成「第 N 节」
    expect(doc.chapters[2].title, '第 3 节');
    // 章节首尾要和全文对得上
    for (final c in doc.chapters) {
      expect(c.start, greaterThanOrEqualTo(0));
      expect(c.end, lessThanOrEqualTo(doc.text.length));
      expect(c.end, greaterThan(c.start));
    }
  });

  test('正文去掉了标签、脚本、样式，实体解码正确', () {
    final doc = EpubLoader.parse(makeEpub());
    final first = doc.text.substring(doc.chapters[0].start, doc.chapters[0].end);
    expect(first, contains('第一段文字，包含 & 符号和 空格。'));
    expect(first, contains('<标签> 与 中 数字实体。'));
    expect(first, isNot(contains('color:red')));
    expect(first, isNot(contains('var x')));
    expect(first, isNot(contains('<p>')));
  });

  test('manifest 里非 XHTML 的条目（css）不会被当成章节', () {
    final doc = EpubLoader.parse(makeEpub());
    expect(doc.chapters.any((c) => c.title.contains('css')), isFalse);
    expect(doc.text.contains('color:red'), isFalse);
  });

  test('嵌套 div 不会把文字吞掉', () {
    final doc = EpubLoader.parse(makeEpub());
    final second =
        doc.text.substring(doc.chapters[1].start, doc.chapters[1].end);
    expect(second, contains('这是另一个'));
    expect(second, contains('嵌套'));
    expect(second, contains('段落。'));
  });

  test('子目录里的 xhtml 也能读到', () {
    final doc = EpubLoader.parse(makeEpub());
    expect(doc.chapters.length, 3);
    expect(doc.text, contains('没有标题的一节'));
  });

  test('没有 container.xml 时按 .opf 兜底', () {
    final doc = EpubLoader.parse(makeEpub(withContainer: false));
    expect(doc.chapters.length, 3);
    expect(doc.title, '测试小说');
  });

  test('不是 zip 时报清楚的错', () {
    expect(
      () => EpubLoader.parse(Uint8List.fromList(List<int>.filled(1024, 7))),
      throwsA(isA<Exception>()),
    );
  });

  test('没有正文时明确报错', () {
    const emptyOpf = '''<?xml version="1.0"?>
<package><metadata><dc:title>空书</dc:title></metadata>
<manifest></manifest><spine></spine></package>''';
    expect(
      () => EpubLoader.parse(makeEpub(opf: emptyOpf)),
      throwsA(isA<Exception>()),
    );
  });

  test('目录页（properties=nav）不会被当成一章', () {
    const opf = '''<?xml version="1.0"?>
<package><metadata><dc:title>带目录</dc:title></metadata><manifest>
<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
<item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>
</manifest><spine><itemref idref="nav"/><itemref idref="c1"/></spine></package>''';
    final doc = EpubLoader.parse(makeEpub(opf: opf));
    expect(doc.chapters.length, 1);
    expect(doc.chapters.first.title, '第一章 开端');
  });

  test('用 nav.xhtml 的目录标题作为章节名', () {
    const opf = '''<?xml version="1.0"?>
<package><metadata><dc:title>带导航</dc:title></metadata><manifest>
<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
<item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>
<item id="c2" href="c2.xhtml" media-type="application/xhtml+xml"/>
</manifest><spine><itemref idref="c1"/><itemref idref="c2"/></spine></package>''';
    const nav = '''<html><body><nav epub:type="toc"><ol>
<li><a href="c1.xhtml">导航里的第一章</a></li>
<li><a href="c2.xhtml#p1">导航里的第二章</a></li>
</ol></nav></body></html>''';
    final doc = EpubLoader.parse(makeEpub(opf: opf, extra: {'OEBPS/nav.xhtml': nav}));
    expect(doc.chapters.length, 2);
    expect(doc.chapters[0].title, '导航里的第一章');
    expect(doc.chapters[1].title, '导航里的第二章');
  });

  test('没有 nav 时退回正文的 h1 标题', () {
    final doc = EpubLoader.parse(makeEpub());
    expect(doc.chapters[0].title, '第一章 开端');
  });

  test('isEpub 只认 .epub', () {
    expect(EpubLoader.isEpub('a.epub'), isTrue);
    expect(EpubLoader.isEpub('A.EPUB'), isTrue);
    expect(EpubLoader.isEpub('a.txt'), isFalse);
  });
}
