import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'TxtBook.dart';

/// 解析后的 EPUB
class EpubDoc {
  const EpubDoc(this.title, this.author, this.text, this.chapters);

  final String title;
  final String author;

  /// 全书正文（章节已按 spine 顺序拼好，章节之间两个换行）
  final String text;

  /// 章节表，下标与 [text] 对应 —— 直接交给阅读器用
  final List<TxtChapter> chapters;
}

/// EPUB 解析（EPUB 就是「zip + 一堆 XHTML」）
///
/// 流程：`META-INF/container.xml` → OPF → `manifest` 找 XHTML → 按 `spine`
/// 的顺序逐个抽正文 → 拼成一本「带章节的 TXT」，阅读器完全不用改。
///
/// 只用正则解 XML 而不是引 xml 包：真实世界的 EPUB 里带 BOM、带未转义字符、
/// 带奇怪命名空间前缀的很多，严格解析器会直接抛错；而 OPF / container 的
/// 结构简单到正则足够稳。
class EpubLoader {
  EpubLoader._();

  static bool isEpub(String name) => name.toLowerCase().endsWith('.epub');

  /// 测试用：替换掉网络读取
  static Future<Uint8List> Function(String path)? bytesOverride;

  static Future<EpubDoc> parseAsync(Uint8List bytes) async {
    if (bytes.isEmpty) throw Exception('EPUB 是空的');
    // 小文件直接解，省掉 isolate 启动开销；大文件（几十 MB 的图文小说）
    // 解压 + 几万个正则匹配要几百毫秒，丢后台
    if (bytes.length < 512 * 1024) return parse(bytes);
    return Isolate.run(() => parse(bytes));
  }

  /// 纯函数，可以在后台 isolate 里跑
  static EpubDoc parse(Uint8List bytes) {
    final Archive zip;
    try {
      zip = ZipDecoder().decodeBytes(bytes, verify: false);
    } catch (e) {
      throw Exception('打不开这个 EPUB（不是有效的 zip / 文件损坏）');
    }

    // 路径统一小写做键：EPUB 里 href 的大小写经常和 zip 里的不一致
    final files = <String, List<int>>{};
    for (final f in zip.files) {
      if (!f.isFile) continue;
      final data = f.content;
      if (data is List<int>) {
        files[f.name.replaceAll('\\', '/').toLowerCase()] = data;
      }
    }
    if (files.isEmpty) throw Exception('EPUB 里没有文件');

    // 1) container.xml → OPF 路径
    var opfPath = '';
    final container = _text(files['meta-inf/container.xml']);
    if (container != null) {
      final m = RegExp(r'''full-path\s*=\s*["']([^"']+)["']''')
          .firstMatch(container);
      opfPath = m?.group(1) ?? '';
    }
    if (opfPath.isEmpty) {
      opfPath = files.keys.firstWhere(
        (k) => k.endsWith('.opf'),
        orElse: () => '',
      );
    }
    if (opfPath.isEmpty) throw Exception('EPUB 缺少 OPF，不是标准电子书');

    final opf = _text(files[opfPath.toLowerCase()]);
    if (opf == null) throw Exception('EPUB 的 OPF 读不出来');

    final title = _tagText(opf, 'dc:title').ifEmpty(_baseName(opfPath));
    final author = _tagText(opf, 'dc:creator');

    // 2) manifest：id → href（只要 XHTML）
    final manifest = <String, String>{};
    final tocFiles = <String>[]; // 目录文件（nav.xhtml / toc.ncx）
    for (final m in RegExp(r'<item\b[^>]*>', caseSensitive: false).allMatches(opf)) {
      final tag = m.group(0)!;
      final id = _attr(tag, 'id');
      final href = _attr(tag, 'href');
      if (id == null || href == null) continue;
      final mt = (_attr(tag, 'media-type') ?? '').toLowerCase();
      final lower = href.toLowerCase();
      final isHtml = mt.contains('xhtml') ||
          mt.contains('html') ||
          lower.endsWith('.xhtml') ||
          lower.endsWith('.html') ||
          lower.endsWith('.htm');
      // properties="nav" 是目录页，不是正文，读进去会多出一章「目录」
      final props = (_attr(tag, 'properties') ?? '').toLowerCase();
      if (props.split(' ').contains('nav')) {
        tocFiles.add(href);
        continue;
      }
      if (mt.contains('dtbncx') || lower.endsWith('.ncx')) {
        tocFiles.add(href);
        continue;
      }
      if (isHtml) manifest[id] = href;
    }

    // 3) spine：阅读顺序
    final order = <String>[];
    for (final m
        in RegExp(r'<itemref\b[^>]*>', caseSensitive: false).allMatches(opf)) {
      final idref = _attr(m.group(0)!, 'idref');
      final href = idref == null ? null : manifest[idref];
      if (href != null) order.add(href);
    }
    if (order.isEmpty) order.addAll(manifest.values);
    if (order.isEmpty) throw Exception('这本 EPUB 没有正文（spine 是空的）');

    final opfDir = _dirOf(opfPath);
    final toc = _tocTitles(files, tocFiles, opfDir);
    final sb = StringBuffer();
    final chapters = <TxtChapter>[];
    var index = 0;

    for (final href in order) {
      final path = _join(opfDir, href);
      final raw = _text(files[path.toLowerCase()]);
      if (raw == null) continue;
      final body = _htmlToText(raw);
      final heading = _headingOf(raw);
      if (body.isEmpty && heading.isEmpty) continue;

      index++;
      // 目录（nav / ncx）里的标题最可信，其次正文的 h1-h3，最后才编号
      final fromToc = toc[path.toLowerCase()] ?? '';
      final name = fromToc.isNotEmpty
          ? fromToc
          : (heading.isNotEmpty ? heading : '第 $index 节');
      final start = sb.length;
      sb.write(name);
      sb.write('\n\n');
      sb.write(body);
      sb.write('\n\n');
      chapters.add(TxtChapter(name, start, sb.length));
    }

    if (chapters.isEmpty) throw Exception('这本 EPUB 里没有可读的正文');
    return EpubDoc(title, author, sb.toString(), chapters);
  }

  /// 目录标题表：目标文件路径（小写）→ 章节名
  ///
  /// EPUB3 用 nav.xhtml（`<a href>`），EPUB2 用 toc.ncx（`<content src>` + 
  /// `<text>`）。这些标题通常比正文里的 h1 更准，有的书正文根本没有标题标签。
  static Map<String, String> _tocTitles(
      Map<String, List<int>> files, List<String> tocHrefs, String opfDir) {
    final out = <String, String>{};
    for (final href in tocHrefs) {
      final path = _join(opfDir, href).toLowerCase();
      final raw = _text(files[path]);
      if (raw == null) continue;

      // EPUB3 nav：<a href="xxx.xhtml#a">标题</a>
      for (final m in RegExp(
          r'''<a\b[^>]*href\s*=\s*["']([^"']+)["'][^>]*>([\s\S]*?)</a>''',
              caseSensitive: false)
          .allMatches(raw)) {
        final key = _tocKey(opfDir, m.group(1)!);
        final title = _plain(m.group(2)!);
        if (key.isNotEmpty && title.isNotEmpty) {
          out.putIfAbsent(key, () => title);
        }
      }

      // EPUB2 ncx：<navPoint><navLabel><text>标题</text></navLabel>
      //            <content src="xxx.xhtml"/></navPoint>
      for (final m in RegExp(r'<navPoint\b[\s\S]*?</navPoint>',
              caseSensitive: false)
          .allMatches(raw)) {
        final block = m.group(0)!;
        final src = RegExp(
                r'''<content\b[^>]*src\s*=\s*["']([^"']+)["']''',
                caseSensitive: false)
            .firstMatch(block)
            ?.group(1);
        final text = RegExp(r'<text\b[^>]*>([\s\S]*?)</text>',
                caseSensitive: false)
            .firstMatch(block)
            ?.group(1);
        if (src == null || text == null) continue;
        final key = _tocKey(opfDir, src);
        final title = _plain(text);
        if (key.isNotEmpty && title.isNotEmpty) {
          out.putIfAbsent(key, () => title);
        }
      }
    }
    return out;
  }

  /// 目录里的 href → zip 内路径（小写、去锚点）
  static String _tocKey(String opfDir, String href) {
    var h = href;
    final hash = h.indexOf('#');
    if (hash >= 0) h = h.substring(0, hash);
    if (h.isEmpty) return '';
    h = Uri.decodeComponent(h);
    return _join(opfDir, h).toLowerCase();
  }

  static String _plain(String html) => _decodeEntities(
          html.replaceAll(RegExp(r'<[^>]*>'), ''))
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  // ---------------------------------------------------------------------------
  // HTML → 纯文本
  // ---------------------------------------------------------------------------

  /// XHTML 正文 → 纯文本：去脚本样式、块级标签转换行、解实体、压空白
  static String _htmlToText(String html) {
    var s = html;
    // 注释先干掉（里面可能有 <p> 之类干扰）
    s = s.replaceAll(RegExp(r'<!--[\s\S]*?-->'), '');
    s = s.replaceAll(
        RegExp(r'<(head|script|style|svg)\b[^>]*>[\s\S]*?</\1>',
            caseSensitive: false),
        '');
    // 块级元素结束 → 换行（段落之间保留一个空行）
    s = s.replaceAll(
        RegExp(
            r'</(p|div|section|article|h[1-6]|li|tr|blockquote|pre)\s*>',
            caseSensitive: false),
        '\n\n');
    s = s.replaceAll(
        RegExp(r'<(br|hr)\s*/?\s*>', caseSensitive: false), '\n');
    // 其余标签直接去掉
    s = s.replaceAll(RegExp(r'<[^>]*>'), '');

    s = _decodeEntities(s);

    // 缩进 / 多余空格 / 过多空行
    s = s.replaceAll(RegExp(r'[ \t\u00a0\u3000]+'), ' ');
    s = s.replaceAll(RegExp(r' *\n *'), '\n');
    s = s.replaceAll(RegExp(r'\n{3,}'), '\n\n');
    return s.trim();
  }

  /// 标题：优先 h1 / h2 / h3，其次 `<title>`
  static String _headingOf(String html) {
    for (final tag in const ['h1', 'h2', 'h3']) {
      final m = RegExp('<$tag\\b[^>]*>([\\s\\S]*?)</$tag>',
              caseSensitive: false)
          .firstMatch(html);
      if (m == null) continue;
      final t = _decodeEntities(
              m.group(1)!.replaceAll(RegExp(r'<[^>]*>'), ''))
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (t.isNotEmpty && t.length <= 60) return t;
    }
    final m = RegExp(r'<title\b[^>]*>([\s\S]*?)</title>',
            caseSensitive: false)
        .firstMatch(html);
    if (m != null) {
      final t = _decodeEntities(m.group(1)!)
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (t.isNotEmpty && t.length <= 60) return t;
    }
    return '';
  }

  static String _decodeEntities(String s) {
    var out = s
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&ensp;', ' ')
        .replaceAll('&emsp;', ' ')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&hellip;', '…')
        .replaceAll('&mdash;', '—')
        .replaceAll('&ndash;', '–')
        .replaceAll('&ldquo;', '“')
        .replaceAll('&rdquo;', '”')
        .replaceAll('&lsquo;', '‘')
        .replaceAll('&rsquo;', '’')
        .replaceAll('&amp;', '&');
    // 数字实体
    out = out.replaceAllMapped(
      RegExp(r'&#(x?[0-9a-fA-F]+);'),
      (m) {
        final raw = m.group(1)!;
        final code = raw.startsWith('x') || raw.startsWith('X')
            ? int.tryParse(raw.substring(1), radix: 16)
            : int.tryParse(raw);
        if (code == null || code <= 0 || code > 0x10FFFF) return '';
        return String.fromCharCode(code);
      },
    );
    return out;
  }

  // ---------------------------------------------------------------------------
  // XML 小工具
  // ---------------------------------------------------------------------------

  static String? _text(List<int>? bytes) {
    if (bytes == null || bytes.isEmpty) return null;
    return utf8.decode(bytes, allowMalformed: true);
  }

  /// 取 `<tag>...</tag>` 里的纯文本（去掉内部标签与实体）
  static String _tagText(String xml, String tag) {
    final m = RegExp('<$tag\\b[^>]*>([\\s\\S]*?)</$tag>',
            caseSensitive: false)
        .firstMatch(xml);
    if (m == null) return '';
    return _decodeEntities(m.group(1)!.replaceAll(RegExp(r'<[^>]*>'), ''))
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// 标签里的某个属性值（单双引号都认）
  static String? _attr(String tag, String name) {
    final m = RegExp('$name\\s*=\\s*["\']([^"\']*)["\']', caseSensitive: false)
        .firstMatch(tag);
    return m?.group(1);
  }

  static String _baseName(String path) {
    final i = path.lastIndexOf('/');
    final n = i < 0 ? path : path.substring(i + 1);
    return n.replaceAll(RegExp(r'\.[^.]+$'), '');
  }

  static String _dirOf(String path) {
    final i = path.lastIndexOf('/');
    return i < 0 ? '' : path.substring(0, i + 1);
  }

  /// 把 OPF 目录下的相对 href 拼成 zip 里的绝对路径（处理 ../）
  static String _join(String dir, String href) {
    final parts = <String>[];
    for (final seg in '$dir$href'.replaceAll('\\', '/').split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (parts.isNotEmpty) parts.removeLast();
        continue;
      }
      parts.add(seg);
    }
    return parts.join('/');
  }
}

extension _IfEmpty on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}
