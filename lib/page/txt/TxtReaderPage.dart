import 'dart:async';

import 'package:flutter/material.dart' hide Text;

import 'package:cloudpavilion/config/AppText.dart';
import 'package:cloudpavilion/config/AppTheme.dart';
import 'package:cloudpavilion/config/AppWidgets.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/txt/EdgeTts.dart';
import 'package:cloudpavilion/txt/TtsSpeaker.dart';
import 'package:cloudpavilion/txt/TxtBook.dart';
import 'package:cloudpavilion/txt/TxtLoader.dart';
import 'package:cloudpavilion/txt/TxtStore.dart';
import 'package:cloudpavilion/util/ErrorLog.dart';

/// 三种阅读底色
class _Skin {
  const _Skin(this.bg, this.ink, this.sub, this.name);
  final Color bg;
  final Color ink;
  final Color sub;
  final String name;
}

const List<_Skin> _skins = [
  _Skin(Color(0xFFFDFCF9), Color(0xFF1C1B19), Color(0xFF8A867C), '纸白'),
  _Skin(Color(0xFFF4EBD6), Color(0xFF4A3B2A), Color(0xFF9C8B72), '米黄'),
  _Skin(Color(0xFF121212), Color(0xFFB8B8B8), Color(0xFF6C6C6C), '夜间'),
];

/// TXT 小说阅读器
///
/// 分章 → 按屏幕宽高把一章切成页 → PageView 左右翻页；
/// 朗读用微软「晓晓」，逐句合成边播边预取，读到哪页自动翻到哪页。
class TxtReaderPage extends StatefulWidget {
  const TxtReaderPage({super.key, required this.item});

  final FileItemModel item;

  @override
  State<TxtReaderPage> createState() => _TxtReaderPageState();
}

class _TxtReaderPageState extends State<TxtReaderPage> {
  final PageController _pc = PageController();

  TxtBook? _book;
  String _error = '';
  bool _loading = true;
  TxtSettings _s = TxtSettings();
  _Skin _skin = _skins[1];

  int _chapter = 0;
  int _page = 0;
  List<int> _pageStarts = const <int>[];
  String _chapterText = '';
  Size _layout = Size.zero;

  int _restoreOffset = 0;

  TtsSpeaker? _tts;
  List<TxtSentence>? _sentences;
  bool _showTts = false;

  Timer? _saveTimer;
  bool _paginating = false;

  @override
  void initState() {
    super.initState();
    _s = TxtStore.settings;
    _skin = _skins[_s.theme.clamp(0, _skins.length - 1)];
    _load();
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _tts?.dispose();
    _pc.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final doc = await TxtLoader.load(widget.item);
      final book = TxtBook.parse(widget.item.name, doc.text);
      if (!mounted) return;
      final saved = await TxtStore.progress(widget.item.path);
      setState(() {
        _book = book;
        _loading = false;
        _chapter = (saved?.chapter ?? 0).clamp(0, book.chapterCount - 1);
        _page = saved?.page ?? 0;
        _restoreOffset = saved?.offset ?? 0;
        _chapterText = book.chapterText(_chapter);
      });
      // 尺寸出来后再分页，见 LayoutBuilder
    } catch (e) {
      ErrorLog.add(e, StackTrace.current, where: 'TxtReaderPage.load');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  TextStyle get _textStyle => TextStyle(
        fontSize: _s.fontSize,
        height: _s.lineHeight,
        color: _skin.ink,
      );

  // ---------- 分页 ----------

  void _paginate(Size size) {
    final book = _book;
    if (book == null) return;
    const hPad = 22.0;
    const vPad = 18.0;
    final w = size.width - hPad * 2;
    final h = size.height - vPad * 2;
    if (w <= 0 || h <= 0) return;
    if (_layout == size) return;
    _layout = size;
    _paginating = true;
    final starts = TxtPaginator.pageStarts(_chapterText, _textStyle, w, h);
    _pageStarts = starts;
    // 有上次的字符偏移就按偏移定位（换字号 / 换屏幕后页码会变）
    if (_restoreOffset > 0) {
      _page = _pageOfOffset(_restoreOffset);
      _restoreOffset = 0;
    }
    _page = _page.clamp(0, starts.length - 1).toInt();
    _paginating = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pc.hasClients) return;
      final target = _page.clamp(0, (starts.length - 1).clamp(0, 1 << 30));
      if (_pc.page?.round() != target) _pc.jumpToPage(target);
    });
  }

  String _pageText(int i) {
    if (_pageStarts.isEmpty) return '';
    final start = _pageStarts[i];
    final end = i + 1 < _pageStarts.length ? _pageStarts[i + 1] : _chapterText.length;
    return _chapterText.substring(start, end);
  }

  int _pageOfOffset(int localOffset) {
    if (_pageStarts.isEmpty) return 0;
    var lo = 0, hi = _pageStarts.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (_pageStarts[mid] <= localOffset) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  int get _chapterStart => _book?.chapters[_chapter].start ?? 0;

  // ---------- 目录 / 换章 ----------

  Future<void> _openChapter(int index, {int offset = 0}) async {
    final book = _book;
    if (book == null) return;
    final ci = index.clamp(0, book.chapterCount - 1);
    setState(() {
      _chapter = ci;
      _chapterText = book.chapterText(ci);
      _pageStarts = const <int>[];
      _page = 0;
      _layout = Size.zero; // 强制重新分页
    });
    _paginate(_currentSize);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pc.hasClients) return;
      final target = offset > 0 ? _pageOfOffset(offset) : 0;
      _page = target;
      _pc.jumpToPage(target);
    });
    _saveProgress();
  }

  Size _currentSize = Size.zero;

  void _saveProgress() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 400), () {
      var off = 0;
      if (_pageStarts.isNotEmpty) {
        final idx = _page.clamp(0, _pageStarts.length - 1).toInt();
        off = _pageStarts[idx];
      }
      TxtStore.setProgress(widget.item.path,
          TxtProgress(_chapter, _page, off));
    });
  }

  void _showChapters() {
    final book = _book;
    if (book == null) return;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _skin.bg,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SizedBox(
        height: MediaQuery.sizeOf(ctx).height * 0.7,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 8),
              child: Row(
                children: [
                  Text('目录',
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: _skin.ink)),
                  const Spacer(),
                  Text('共 ${book.chapterCount} 章',
                      style: TextStyle(fontSize: 11.5, color: _skin.sub)),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView.builder(
                itemCount: book.chapterCount,
                itemBuilder: (ctx, i) => ListTile(
                  dense: true,
                  title: Text(
                    book.chapters[i].title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      color: i == _chapter ? AppColors.primary : _skin.ink,
                      fontWeight:
                          i == _chapter ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    _openChapter(i);
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------- 朗读 ----------

  List<TxtSentence> _allSentences(TxtBook book) {
    final hit = _sentences;
    if (hit != null) return hit;
    final out = <TxtSentence>[];
    for (final c in book.chapters) {
      out.addAll(TxtBook.splitSentences(
          book.text.substring(c.start, c.end), c.start));
    }
    _sentences = out;
    return out;
  }

  Future<void> _toggleTts() async {
    final book = _book;
    if (book == null) return;
    if (_tts == null) {
      _tts = TtsSpeaker(speed: 1.0);
      _tts!.addListener(_onTtsChanged);
    }
    final tts = _tts!;
    if (_showTts && (tts.playing || tts.busy)) {
      await tts.pause();
      setState(() {});
      return;
    }
    if (_showTts && !tts.playing && tts.index >= 0) {
      await tts.resume();
      setState(() {});
      return;
    }
    final all = _allSentences(book);
    if (all.isEmpty) return;
    // 从当前页的第一个字开始读
    final offset = _chapterStart +
        (_pageStarts.isEmpty ? 0 : _pageStarts[_page.clamp(0, _pageStarts.length - 1)]);
    var idx = all.indexWhere((s) => s.offset >= offset);
    if (idx < 0) idx = all.length - 1;
    setState(() => _showTts = true);
    await tts.start(all, idx);
  }

  void _onTtsChanged() {
    if (!mounted) return;
    final tts = _tts;
    final book = _book;
    if (tts == null || book == null) return;
    final s = tts.current;
    if (s != null && tts.playing) {
      final ci = book.chapterIndexAt(s.offset);
      if (ci != _chapter) {
        final local = s.offset - book.chapters[ci].start;
        _openChapter(ci, offset: local);
      } else {
        final local = s.offset - _chapterStart;
        final p = _pageOfOffset(local);
        if (p != _page && _pc.hasClients) {
          _pc.jumpToPage(p);
          _page = p;
        }
      }
    }
    setState(() {});
  }

  Future<void> _stopTts() async {
    await _tts?.stop();
    if (!mounted) return;
    setState(() => _showTts = false);
  }

  // ---------- 设置 ----------

  void _openSettings() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          void apply(VoidCallback fn) {
            fn();
            setSheet(() {});
            setState(() {
              _layout = Size.zero; // 重新分页
              _paginate(_currentSize);
            });
            TxtStore.saveSettings();
          }

          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('阅读设置',
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: AppColors.ink)),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      SizedBox(
                        width: 52,
                        child: Text('字号',
                            style: TextStyle(
                                fontSize: 12.5, color: AppColors.ink2)),
                      ),
                      Expanded(
                        child: Slider(
                          value: _s.fontSize,
                          min: 16,
                          max: 30,
                          divisions: 14,
                          label: _s.fontSize.toStringAsFixed(0),
                          onChanged: (v) => apply(() => _s.fontSize = v),
                        ),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      SizedBox(
                        width: 52,
                        child: Text('行距',
                            style: TextStyle(
                                fontSize: 12.5, color: AppColors.ink2)),
                      ),
                      Expanded(
                        child: Slider(
                          value: _s.lineHeight,
                          min: 1.2,
                          max: 2.2,
                          divisions: 10,
                          label: _s.lineHeight.toStringAsFixed(1),
                          onChanged: (v) => apply(() => _s.lineHeight = v),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      SizedBox(
                        width: 52,
                        child: Text('背景',
                            style: TextStyle(
                                fontSize: 12.5, color: AppColors.ink2)),
                      ),
                      for (var i = 0; i < _skins.length; i++)
                        Padding(
                          padding: const EdgeInsets.only(right: 10),
                          child: GestureDetector(
                            onTap: () => apply(() {
                              _s.theme = i;
                              _skin = _skins[i];
                            }),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 7),
                              decoration: BoxDecoration(
                                color: _skins[i].bg,
                                borderRadius: BorderRadius.circular(9),
                                border: Border.all(
                                  color: _s.theme == i
                                      ? AppColors.primary
                                      : AppColors.line,
                                  width: _s.theme == i ? 1.6 : 1,
                                ),
                              ),
                              child: Text(_skins[i].name,
                                  style: TextStyle(
                                      fontSize: 12, color: _skins[i].ink)),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Divider(color: AppColors.line),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    leading: Icon(Icons.record_voice_over_outlined,
                        size: 18, color: AppColors.ink2),
                    title: Text('朗读声音',
                        style: TextStyle(
                            fontSize: 13, color: AppColors.ink)),
                    subtitle: Text('微软晓晓（zh-CN-XiaoxiaoNeural）',
                        style: TextStyle(
                            fontSize: 11, color: AppColors.ink3)),
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    leading: Icon(Icons.cleaning_services_outlined,
                        size: 18, color: AppColors.ink2),
                    title: Text('清理朗读缓存',
                        style: TextStyle(
                            fontSize: 13, color: AppColors.ink)),
                    onTap: () async {
                      await EdgeTts.clearCache();
                      if (!ctx.mounted) return;
                      ScaffoldMessenger.of(ctx)
                          .showSnackBar(appSnack('已清理朗读缓存'));
                    },
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  // ---------- UI ----------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _skin.bg,
      body: SafeArea(
        child: Column(
          children: [
            _header(),
            Expanded(
              child: LayoutBuilder(
                builder: (context, c) {
                  final size = Size(c.maxWidth, c.maxHeight);
                  _currentSize = size;
                  if (!_loading && _book != null && _layout != size) {
                    // 布局尺寸变了（旋转 / 改字号）：重排一次
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted) setState(() => _paginate(size));
                    });
                  }
                  return _body();
                },
              ),
            ),
            _footer(),
            if (_showTts) _ttsBar(),
          ],
        ),
      ),
    );
  }

  Widget _header() {
    final book = _book;
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 6, 2),
      child: Row(
        children: [
          IconButton(
            icon: Icon(Icons.arrow_back_ios_new, size: 18, color: _skin.ink),
            onPressed: () => Navigator.pop(context),
          ),
          Expanded(
            child: Text(
              book == null || _loading ? widget.item.name : book.chapters[_chapter].title,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: _skin.ink),
            ),
          ),
          IconButton(
            icon: Icon(Icons.format_list_bulleted_rounded,
                size: 20, color: _skin.ink),
            onPressed: _showChapters,
          ),
        ],
      ),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error.isNotEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.cloud_off_rounded, size: 40, color: _skin.sub),
              const SizedBox(height: 12),
              Text('读取失败：$_error',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12.5, color: _skin.sub)),
              const SizedBox(height: 16),
              OutlinedButton(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    if (_paginating || _pageStarts.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    return Stack(
      children: [
        PageView.builder(
          controller: _pc,
          itemCount: _pageStarts.length,
          onPageChanged: (i) {
            setState(() => _page = i);
            _saveProgress();
          },
          itemBuilder: (context, i) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
            child: Text(_pageText(i), style: _textStyle),
          ),
        ),
        // 左右轻点翻页（中间点不动，避免误触）
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: 28,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: _prevPage,
          ),
        ),
        Positioned(
          right: 0,
          top: 0,
          bottom: 0,
          width: 28,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: _nextPage,
          ),
        ),
      ],
    );
  }

  Future<void> _prevPage() async {
    if (_page > 0) {
      _pc.previousPage(
          duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
      return;
    }
    if (_chapter > 0) {
      // 上一章最后一页
      await _openChapter(_chapter - 1);
      await Future<void>.delayed(const Duration(milliseconds: 90));
      if (!mounted || !_pc.hasClients || _pageStarts.isEmpty) return;
      final last = _pageStarts.length - 1;
      _pc.jumpToPage(last);
      setState(() => _page = last);
    }
  }

  void _nextPage() {
    if (_page < _pageStarts.length - 1) {
      _pc.nextPage(duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
      return;
    }
    if (_book != null && _chapter < _book!.chapterCount - 1) {
      _openChapter(_chapter + 1);
    }
  }

  Widget _footer() {
    final book = _book;
    final pct = book == null || book.chapterCount == 0
        ? 0
        : ((_chapter + 1) / book.chapterCount * 100).round();
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 4, 8, 2),
      child: Row(
        children: [
          Text(
            book == null ? '' : '${_chapter + 1}/${book.chapterCount} 章 · $pct%',
            style: TextStyle(fontSize: 11, color: _skin.sub),
          ),
          const Spacer(),
          IconButton(
            tooltip: '上一章',
            icon: Icon(Icons.skip_previous_rounded, size: 20, color: _skin.sub),
            onPressed: _chapter > 0 ? () => _openChapter(_chapter - 1) : null,
          ),
          IconButton(
            tooltip: '朗读',
            icon: Icon(
              _showTts && (_tts?.playing ?? false)
                  ? Icons.pause_circle_filled_rounded
                  : Icons.headphones_rounded,
              size: 24,
              color: _showTts ? AppColors.primary : _skin.ink,
            ),
            onPressed: _toggleTts,
          ),
          IconButton(
            tooltip: '下一章',
            icon: Icon(Icons.skip_next_rounded, size: 20, color: _skin.sub),
            onPressed: book != null && _chapter < book.chapterCount - 1
                ? () => _openChapter(_chapter + 1)
                : null,
          ),
          IconButton(
            tooltip: '设置',
            icon: Icon(Icons.tune_rounded, size: 19, color: _skin.sub),
            onPressed: _openSettings,
          ),
        ],
      ),
    );
  }

  Widget _ttsBar() {
    final tts = _tts;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
        boxShadow: const [
          BoxShadow(color: Color(0x14000000), blurRadius: 12, offset: Offset(0, -2)),
        ],
      ),
      child: Row(
        children: [
          if (tts?.busy == true)
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            Icon(Icons.graphic_eq, size: 18, color: AppColors.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tts?.error ??
                      (tts?.current?.text ?? '准备朗读…').replaceAll('\n', ' '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12,
                      color: tts?.error != null
                          ? AppColors.danger
                          : AppColors.ink2),
                ),
              ],
            ),
          ),
          IconButton(
            icon: Icon(Icons.stop_circle_outlined, size: 22, color: AppColors.ink3),
            onPressed: _stopTts,
          ),
        ],
      ),
    );
  }
}
