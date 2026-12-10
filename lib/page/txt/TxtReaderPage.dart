import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart' hide Text;

import 'package:cloudpavilion/config/AppText.dart';
import 'package:cloudpavilion/config/AppTheme.dart';
import 'package:cloudpavilion/config/AppWidgets.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/txt/EdgeTts.dart';
import 'package:cloudpavilion/txt/TtsSpeaker.dart';
import 'package:cloudpavilion/txt/TxtBook.dart';
import 'package:cloudpavilion/txt/BookLoader.dart';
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

/// 朗读高亮色：纸白 / 米黄 / 夜间三种底色下都够醒目
const Color _kTtsMark = Color(0xFFFF4D4F);

const List<_Skin> _skins = [
  _Skin(Color(0xFFFDFCF9), Color(0xFF1C1B19), Color(0xFF8A867C), '纸白'),
  _Skin(Color(0xFFF4EBD6), Color(0xFF4A3B2A), Color(0xFF9C8B72), '米黄'),
  _Skin(Color(0xFF121212), Color(0xFFB8B8B8), Color(0xFF6C6C6C), '夜间'),
];

/// TXT 小说阅读器
///
/// 三处位置：章 → 段 → 页。
/// **段**是排版的最小单位（[TxtBook.segmentStarts]，约 1800 字）：每次只对
/// 当前段跑 [TxtPaginator]，打开一本几 MB 的书也只需要排一两千字，
/// 而不是把整本当成一章一次性二分排版（那会阻塞 UI 线程几分钟）。
///
/// 翻页是自绘的跟手位移，只渲染当前页 +（拖动时的）相邻页两个 Text，
/// 页数再多也不会增加内存。朗读换成「当前章」逐句，避免整本切句卡住。
class TxtReaderPage extends StatefulWidget {
  const TxtReaderPage({super.key, required this.item});

  final FileItemModel item;

  @override
  State<TxtReaderPage> createState() => _TxtReaderPageState();
}

class _TxtReaderPageState extends State<TxtReaderPage>
    with SingleTickerProviderStateMixin {
  static const double _hPad = 22;
  static const double _vPad = 18;

  TxtBook? _book;
  String _error = '';
  bool _loading = true;
  TxtSettings _s = TxtSettings();
  _Skin _skin = _skins[1];

  // ---- 位置：章 → 段 → 页
  int _chapter = 0;
  String _chapterText = '';
  List<int> _segStarts = const <int>[0];
  int _seg = 0;
  List<int> _pageStarts = const <int>[0];
  int _page = 0;

  Size _layout = Size.zero;
  bool _needsRelayout = false;
  int _pendingOffset = 0;

  // ---- 翻页手势 / 动画
  late final AnimationController _turn;
  final ValueNotifier<double> _dx = ValueNotifier<double>(0);
  int _dragDir = 0; // 1 = 下一页，-1 = 上一页
  String? _incoming;
  double _animFrom = 0;
  double _animTo = 0;

  // ---- 朗读
  TtsSpeaker? _tts;
  bool _showTts = false;

  Timer? _saveTimer;

  @override
  void initState() {
    super.initState();
    _s = TxtStore.settings;
    _skin = _skins[_s.theme.clamp(0, _skins.length - 1)];
    _turn = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )
      ..addListener(_onTurnTick)
      ..addStatusListener(_onTurnStatus);
    _load();
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _tts?.dispose();
    _turn.dispose();
    _dx.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // 加载
  // ---------------------------------------------------------------------------

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      // 统一入口：TXT 走编码识别 + 分章，EPUB 走解包 + spine；
      // 大文件都在后台 isolate 里做，点开不会先卡几百毫秒
      final book = await BookLoader.load(widget.item);
      if (!mounted) return;
      final saved = await TxtStore.progress(widget.item.path);
      if (!mounted) return;
      final ci = (saved?.chapter ?? 0).clamp(0, book.chapterCount - 1);
      final text = book.chapterText(ci);
      setState(() {
        _book = book;
        _loading = false;
        _chapter = ci;
        _chapterText = text;
        _segStarts = TxtBook.segmentStarts(text);
        _seg = 0;
        _pageStarts = const <int>[0];
        _page = 0;
        _pendingOffset = saved?.offset ?? 0;
        _needsRelayout = true;
      });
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

  double get _pageW => math.max(1, _layout.width - _hPad * 2);
  double get _pageH => math.max(1, _layout.height - _vPad * 2);

  // ---------------------------------------------------------------------------
  // 段 / 页
  // ---------------------------------------------------------------------------

  int get _segStart {
    if (_segStarts.isEmpty) return 0;
    return _segStarts[_seg.clamp(0, _segStarts.length - 1)];
  }

  int get _segEnd {
    if (_segStarts.isEmpty) return _chapterText.length;
    final i = _seg.clamp(0, _segStarts.length - 1);
    return i + 1 < _segStarts.length ? _segStarts[i + 1] : _chapterText.length;
  }

  int get _chapterStart => _book?.chapters[_chapter].start ?? 0;

  /// 只看当前段排版（这是「不卡」的关键）
  void _layoutPages({int? keepLocal}) {
    if (_layout.isEmpty) return;
    final a = _segStart;
    final b = _segEnd;
    if (a >= b) {
      _pageStarts = const <int>[0];
      _page = 0;
      return;
    }
    final starts = TxtPaginator.pageStarts(
      _chapterText.substring(a, b),
      _textStyle,
      _pageW,
      _pageH,
    );
    _pageStarts = starts.isEmpty ? const <int>[0] : starts;
    if (keepLocal != null && keepLocal > 0) {
      _page = _pageIndexOf(keepLocal - a);
    }
    _page = _page.clamp(0, _pageStarts.length - 1).toInt();
  }

  void _syncLayout(Size size) {
    final changed = _layout != size || _needsRelayout;
    _layout = size;
    if (!changed) return;
    _needsRelayout = false;
    _layoutPages(keepLocal: _pendingOffset > 0 ? _pendingOffset : null);
    _pendingOffset = 0;
  }

  int _pageIndexOf(int rel) {
    if (_pageStarts.isEmpty) return 0;
    var lo = 0, hi = _pageStarts.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (_pageStarts[mid] <= rel) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  int _segIndexOf(int local) {
    if (_segStarts.isEmpty) return 0;
    var lo = 0, hi = _segStarts.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (_segStarts[mid] <= local) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  String _pageText(int i) {
    if (_pageStarts.isEmpty) return '';
    final idx = i.clamp(0, _pageStarts.length - 1).toInt();
    final a = _segStart + _pageStarts[idx];
    final b = idx + 1 < _pageStarts.length
        ? _segStart + _pageStarts[idx + 1]
        : _segEnd;
    if (a < 0 || b > _chapterText.length || a >= b) return '';
    return _chapterText.substring(a, b);
  }

  String get _currentText => _pageText(_page);

  /// 首/末页文本（用于跨段、跨章预取）
  String _edgeTextOf(String text, List<int> segs, {required bool last}) {
    if (text.isEmpty) return '';
    if (_layout.isEmpty) return '';
    if (segs.isEmpty) return text;
    final i = last ? segs.length - 1 : 0;
    final a = segs[i];
    final b = i + 1 < segs.length ? segs[i + 1] : text.length;
    final seg = text.substring(a, b);
    final starts = TxtPaginator.pageStarts(seg, _textStyle, _pageW, _pageH);
    if (starts.isEmpty) return seg;
    if (last) return seg.substring(starts.last);
    return seg.substring(0, starts.length > 1 ? starts[1] : seg.length);
  }

  /// 预测往 [dir] 翻一页会看到什么（不改状态）
  String? _peek(int dir) {
    if (_layout.isEmpty || _pageStarts.isEmpty) return null;
    if (dir > 0) {
      if (_page < _pageStarts.length - 1) return _pageText(_page + 1);
      if (_seg < _segStarts.length - 1) {
        final a = _segStarts[_seg + 1];
        final b = _seg + 2 < _segStarts.length
            ? _segStarts[_seg + 2]
            : _chapterText.length;
        final seg = _chapterText.substring(a, b);
        final starts = TxtPaginator.pageStarts(seg, _textStyle, _pageW, _pageH);
        return seg.substring(0, starts.length > 1 ? starts[1] : seg.length);
      }
      return _chapterEdgeText(_chapter + 1, last: false);
    }
    if (_page > 0) return _pageText(_page - 1);
    if (_seg > 0) {
      final a = _segStarts[_seg - 1];
      final b = _segStarts[_seg];
      final seg = _chapterText.substring(a, b);
      final starts = TxtPaginator.pageStarts(seg, _textStyle, _pageW, _pageH);
      return seg.substring(starts.isEmpty ? 0 : starts.last);
    }
    return _chapterEdgeText(_chapter - 1, last: true);
  }

  String? _chapterEdgeText(int ci, {required bool last}) {
    final book = _book;
    if (book == null || ci < 0 || ci >= book.chapterCount) return null;
    final text = book.chapterText(ci);
    if (text.isEmpty) return '';
    return _edgeTextOf(text, TxtBook.segmentStarts(text), last: last);
  }

  /// 前进 / 后退一页（跨段、跨章自动续上）；到尽头返回 false
  bool _step(int dir) {
    final book = _book;
    if (dir > 0) {
      if (_page < _pageStarts.length - 1) {
        _page++;
        return true;
      }
      if (_seg < _segStarts.length - 1) {
        _seg++;
        _layoutPages();
        _page = 0;
        return true;
      }
      if (book != null && _chapter < book.chapterCount - 1) {
        _openChapter(_chapter + 1);
        return true;
      }
      return false;
    }
    if (_page > 0) {
      _page--;
      return true;
    }
    if (_seg > 0) {
      _seg--;
      _layoutPages();
      _page = _pageStarts.length - 1;
      return true;
    }
    if (book != null && _chapter > 0) {
      _openChapter(_chapter - 1, atEnd: true);
      return true;
    }
    return false;
  }

  // ---------------------------------------------------------------------------
  // 目录 / 换章 / 进度
  // ---------------------------------------------------------------------------

  /// 切章。[offset] 为章内字符偏移，[atEnd] 为落到最后一页
  void _openChapter(int index, {int offset = 0, bool atEnd = false}) {
    final book = _book;
    if (book == null) return;
    final ci = index.clamp(0, book.chapterCount - 1);
    final text = book.chapterText(ci);
    _chapter = ci;
    _chapterText = text;
    _segStarts = TxtBook.segmentStarts(text);
    _seg = 0;
    _page = 0;
    _needsRelayout = false;
    final want = atEnd && offset == 0 ? math.max(0, text.length - 1) : offset;
    _pendingOffset = 0;
    if (_layout.isEmpty) {
      // 尺寸还没出来：等 LayoutBuilder 里排版时再定位
      _pendingOffset = want;
    } else {
      // 章文本换了，**必须重排当前段**：沿用上一章的分页结果会把这一章的
      // 长段落整段塞进一页（渲染出来就是溢出 / 花屏）
      _seg = want > 0 ? _segIndexOf(want) : 0;
      _layoutPages(keepLocal: want > 0 ? want : null);
    }
    setState(() {});
    _saveProgress();
  }

  /// 跳到章内某个字符位置（朗读跟随 / 恢复进度用）
  void _seekLocal(int local) {
    if (_segStarts.isEmpty) return;
    final seg = _segIndexOf(local);
    if (seg != _seg) {
      _seg = seg;
      _layoutPages(keepLocal: local);
    } else {
      _page = _pageIndexOf(local - _segStart);
      _page = _page.clamp(0, math.max(0, _pageStarts.length - 1)).toInt();
    }
  }

  /// 当前页在全书中的字符偏移
  int get _globalOffset =>
      _chapterStart +
      _segStart +
      (_pageStarts.isEmpty
          ? 0
          : _pageStarts[_page.clamp(0, _pageStarts.length - 1)]);

  void _saveProgress() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 400), () {
      TxtStore.setProgress(
        widget.item.path,
        TxtProgress(_chapter, _page, _globalOffset - _chapterStart),
      );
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

  // ---------------------------------------------------------------------------
  // 翻页手势
  // ---------------------------------------------------------------------------

  void _onTurnTick() {
    final t = Curves.easeOutCubic.transform(_turn.value.clamp(0.0, 1.0));
    _dx.value = _animFrom + (_animTo - _animFrom) * t;
  }

  void _onTurnStatus(AnimationStatus s) {
    if (s == AnimationStatus.completed) _commitTurn();
  }

  void _commitTurn() {
    final dir = _dragDir;
    final turned = _animTo != 0 && dir != 0;
    _dx.value = 0;
    _incoming = null;
    _dragDir = 0;
    _animTo = 0;
    if (!turned) {
      setState(() {});
      return;
    }
    final ok = _step(dir);
    setState(() {});
    if (!ok) return;
    _saveProgress();
    _speakFromCurrentPage();
  }

  /// 手动翻页后：正在朗读的话，从**新这一页的开头**重新读
  ///
  /// 不这么做的话，翻到别的地方声音还在念原来的段落，文字和声音完全对不上。
  void _speakFromCurrentPage() {
    final tts = _tts;
    if (tts == null || !_showTts) return;
    if (!tts.playing && !tts.busy) return;
    final chunks = _sentencesFrom(_globalOffset);
    if (chunks.isEmpty) return;
    tts.start(chunks, 0);
  }

  Future<void> _animateTo(double to) async {
    _animFrom = _dx.value;
    _animTo = to;
    if ((to - _animFrom).abs() < 0.5) {
      _dx.value = to;
      _commitTurn();
      return;
    }
    await _turn.forward(from: 0);
  }

  /// 点一下左右两侧翻页（带滑动动画）
  Future<void> _turnPage(int dir) async {
    if (_loading || _turn.isAnimating) return;
    final w = _layout.width;
    if (w <= 0) return;
    _dragDir = dir;
    final next = _peek(dir);
    if (next == null) return;
    _incoming = next;
    setState(() {});
    await _animateTo(-dir * w);
  }

  void _onDragStart(DragStartDetails d) {
    if (_loading) return;
    _turn.stop();
    _dragDir = 0;
    _incoming = null;
  }

  void _onDragUpdate(DragUpdateDetails d) {
    if (_loading) return;
    final w = _layout.width;
    if (w <= 0) return;
    if (_dragDir == 0) {
      final dx = d.delta.dx;
      if (dx.abs() < 0.6) return;
      _dragDir = dx < 0 ? 1 : -1;
      _incoming = _peek(_dragDir);
      setState(() {});
    }
    var next = _dx.value + d.delta.dx;
    if (_incoming == null) {
      // 到头了：只允许一点点回弹感
      next = next.clamp(-w * 0.09, w * 0.09);
    } else {
      next = next.clamp(-w, w);
    }
    _dx.value = next;
  }

  void _onDragEnd(DragEndDetails d) {
    final w = _layout.width;
    if (w <= 0) {
      _dragDir = 0;
      _incoming = null;
      _dx.value = 0;
      return;
    }
    final v = d.primaryVelocity ?? 0;
    final far = _dx.value.abs() > w * 0.22;
    final fling = v * _dragDir < -650;
    final commit = _incoming != null && (far || fling);
    _animateTo(commit ? _dragDir * w * -1 : 0);
  }

  // ---------------------------------------------------------------------------
  // 朗读
  // ---------------------------------------------------------------------------

  /// 从全书偏移 [global] 起切一批朗读块（每块约 400 字，合计最多 [maxChars] 字）。
  ///
  /// 切块本身只是字符串扫描（几万字 ~ 毫秒级），贵的「合成」是懒做的：
  /// 所以一次给 5 万字（约 120 块，够听好几个小时），中间不会因为续批
  /// 而停一下；真的读完了再由 [TtsSpeaker.onQueueEnd] 切下一批。
  List<TxtSentence> _sentencesFrom(int global, {int maxChars = 50000}) {
    final book = _book;
    if (book == null || book.text.isEmpty) return const <TxtSentence>[];
    final out = <TxtSentence>[];
    var at = global.clamp(0, book.text.length);
    var budget = maxChars;
    while (budget > 0 && at < book.text.length) {
      final ci = book.chapterIndexAt(at);
      final c = book.chapters[ci];
      final start = math.max(at, c.start);
      final end = math.min(c.end, start + budget);
      if (start >= end) break;
      // 按标点切成约 400 字一块：一整块一次合成，块内由服务端自然停顿，
      // 块尾正好在标点上，换块听起来就是正常句间停顿
      out.addAll(TxtBook.speakChunks(book.text.substring(start, end), start,
          maxChars: 420, firstMax: 180));
      budget -= (end - start);
      at = end;
    }
    return out;
  }

  /// 一批读完：接着读后面的（书读完了就不再续）
  void _continueSpeaking() {
    final tts = _tts;
    final book = _book;
    if (tts == null || book == null || !_showTts) return;
    final last = tts.current;
    final from = last == null ? _globalOffset : last.offset + last.text.length;
    if (from >= book.text.length) return;
    final more = _sentencesFrom(from);
    if (more.isEmpty) return;
    tts.start(more, 0);
  }

  Future<void> _toggleTts() async {
    final book = _book;
    if (book == null) return;
    if (_tts == null) {
      _tts = TtsSpeaker(speed: _s.speed);
      _tts!.addListener(_onTtsChanged);
      _tts!.onQueueEnd = _continueSpeaking;
    }
    final tts = _tts!;
    if (_showTts && (tts.playing || tts.busy)) {
      await tts.pause();
      if (mounted) setState(() {});
      return;
    }
    if (_showTts && !tts.playing && tts.index >= 0) {
      await tts.resume();
      if (mounted) setState(() {});
      return;
    }
    final all = _sentencesFrom(_globalOffset);
    if (all.isEmpty) return;
    var idx = all.indexWhere((s) => s.offset >= _globalOffset);
    if (idx < 0) idx = 0;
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
        _openChapter(ci, offset: s.offset - book.chapters[ci].start);
      } else {
        _seekLocal(s.offset - _chapterStart);
      }
    }
    setState(() {});
  }

  Future<void> _stopTts() async {
    await _tts?.stop();
    if (!mounted) return;
    setState(() => _showTts = false);
  }

  // ---------------------------------------------------------------------------
  // 设置
  // ---------------------------------------------------------------------------

  /// 自定义 TTS 服务地址（留空 = 直连微软晓晓）
  ///
  /// 参考 tts-server-android 的思路：把合成交给一个可以自己掌控的服务，
  /// 微软直连被风控 / 被墙时还有条后路，内网自建也不受证书影响。
  Future<void> _editCustomTts() async {
    final c = TextEditingController(text: EdgeTts.customUrl);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('自定义朗读服务'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '留空 = 直连微软晓晓。也可以填一个自建 TTS 服务（例如'
              ' tts-server-android）的地址，改用它合成。',
              style: TextStyle(fontSize: 11.5, color: AppColors.ink3),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: c,
              minLines: 1,
              maxLines: 3,
              style: const TextStyle(fontSize: 12),
              decoration: const InputDecoration(
                hintText: 'http://192.168.1.10:8880/api/tts?text={text}'
                    '&engine=edge&voice={voice}&rate={speed}',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await EdgeTts.setCustomUrl(c.text);
    if (mounted) setState(() {});
  }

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
            // 只在下次 build 时重排当前段（不是整章）
            setState(() => _needsRelayout = true);
            TxtStore.saveSettings();
          }

          return SafeArea(
            // 小屏 / 横屏时面板会放不下，能滚比溢出好
            child: SingleChildScrollView(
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
                    Row(
                      children: [
                        SizedBox(
                          width: 52,
                          child: Text('语速',
                              style: TextStyle(
                                  fontSize: 12.5, color: AppColors.ink2)),
                        ),
                        Expanded(
                          child: Slider(
                            value: _s.speed,
                            min: 0.6,
                            max: 2.0,
                            divisions: 14,
                            label: '${_s.speed.toStringAsFixed(1)}x',
                            onChanged: (v) => apply(() {
                              _s.speed = v;
                              // 合成速率变了：正在读就按新速度重合成当前段
                              if (_showTts) _tts?.setSpeed(v);
                            }),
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
                      title: Text('朗读音源',
                          style: TextStyle(fontSize: 13, color: AppColors.ink)),
                      subtitle: Text(EdgeTts.voiceLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              TextStyle(fontSize: 11, color: AppColors.ink3)),
                      trailing: Icon(Icons.chevron_right,
                          size: 18, color: AppColors.ink3),
                      onTap: () async {
                        await _editCustomTts();
                        if (ctx.mounted) setSheet(() {});
                      },
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      leading: Icon(Icons.cleaning_services_outlined,
                          size: 18, color: AppColors.ink2),
                      title: Text('清理朗读缓存',
                          style: TextStyle(fontSize: 13, color: AppColors.ink)),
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
            ),
          );
        },
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // UI
  // ---------------------------------------------------------------------------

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
                  // 同步排版当前段：一两千字，毫秒级，不需要异步等待
                  _syncLayout(Size(c.maxWidth, c.maxHeight));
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
              book == null || _loading
                  ? widget.item.name
                  : book.chapters[_chapter].title,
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

  /// 当前朗读块落在本页的那一段（相对本页的 起 / 止）
  (int, int)? _highlightInPage() {
    if (!_showTts) return null;
    final seg = _tts?.current;
    if (seg == null) return null;
    final page = _currentText;
    if (page.isEmpty) return null;
    final pageStart = _globalOffset;
    final pageEnd = pageStart + page.length;
    final a = math.max(seg.offset, pageStart);
    final b = math.min(seg.offset + seg.text.length, pageEnd);
    if (a >= b) return null;
    final from = a - pageStart;
    final to = b - pageStart;
    if (from < 0 || to > page.length || from >= to) return null;
    return (from, to);
  }

  Widget _pageContent(String text, {bool highlight = false}) {
    Widget body = Text(text, style: _textStyle);
    if (highlight) {
      final hl = _highlightInPage();
      if (hl != null) {
        final from = hl.$1;
        final to = hl.$2;
        body = Text.rich(
          TextSpan(
            style: _textStyle,
            children: <InlineSpan>[
              if (from > 0) TextSpan(text: text.substring(0, from)),
              TextSpan(
                text: text.substring(from, to),
                // 红色下划线：正在读的这一段
                style: const TextStyle(
                  color: _kTtsMark,
                  decoration: TextDecoration.underline,
                  decorationColor: _kTtsMark,
                  decorationThickness: 2,
                ),
              ),
              if (to < text.length) TextSpan(text: text.substring(to)),
            ],
          ),
        );
      }
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: _hPad, vertical: _vPad),
      child: Align(
        alignment: Alignment.topLeft,
        child: body,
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

    final w = _layout.width;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: (d) {
        final x = d.localPosition.dx;
        if (x < w * 0.3) {
          _turnPage(-1);
        } else if (x > w * 0.7) {
          _turnPage(1);
        }
      },
      onHorizontalDragStart: _onDragStart,
      onHorizontalDragUpdate: _onDragUpdate,
      onHorizontalDragEnd: _onDragEnd,
      child: ClipRect(
        child: Stack(
          children: [
            if (_incoming != null)
              Positioned.fill(
                child: ValueListenableBuilder<double>(
                  valueListenable: _dx,
                  builder: (ctx, _, child) => Transform.translate(
                    offset: Offset(
                      _dx.value + (_dragDir > 0 ? w : -w),
                      0,
                    ),
                    child: child,
                  ),
                  child: _pageContent(_incoming!),
                ),
              ),
            Positioned.fill(
              child: ValueListenableBuilder<double>(
                valueListenable: _dx,
                builder: (ctx, _, child) => Transform.translate(
                  offset: Offset(_dx.value, 0),
                  child: child,
                ),
                child: _pageContent(_currentText, highlight: true),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _footer() {
    final book = _book;
    final pct = book == null || book.text.isEmpty
        ? 0
        : (_globalOffset / book.text.length * 100).clamp(0, 100).round();
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 4, 8, 2),
      child: Row(
        children: [
          Text(
            book == null
                ? ''
                : '${_chapter + 1}/${book.chapterCount} 章 · $pct%',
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
          BoxShadow(
              color: Color(0x14000000), blurRadius: 12, offset: Offset(0, -2)),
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
            icon: Icon(Icons.stop_circle_outlined,
                size: 22, color: AppColors.ink3),
            onPressed: _stopTts,
          ),
        ],
      ),
    );
  }
}
