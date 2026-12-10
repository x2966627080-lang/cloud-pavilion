import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart';

import 'package:cloudpavilion/config/AppText.dart';
import 'package:cloudpavilion/config/AppTheme.dart';
import 'package:cloudpavilion/config/AppWidgets.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/txt/TxtChunker.dart';
import 'package:cloudpavilion/txt/TxtCodec.dart';
import 'package:cloudpavilion/txt/TxtLoader.dart';
import 'package:cloudpavilion/txt/TxtStore.dart';
import 'package:cloudpavilion/util/ErrorLog.dart';

/// TXT 编辑器（像笔记一样随改随存）
///
/// 保存分两层，缺一不可：
/// 1. **本地草稿**：每次改动后 100ms 内写进应用私有目录（先写 .tmp 再改名），
///    所以哪怕直接杀掉 App、断电、闪退，重开还能把内容捞回来；
/// 2. **云端同步**：改动停下来 1.2 秒后整文件上传到网盘。失败不丢内容，
///    草稿还在，5 秒后自动重试，同时底部会提示「同步失败」。
///
/// 编辑是**分块**的：只有当前 6000 字进 TextField，其余留在内存里。
/// 一次性把几 MB 文本塞进一个 TextField，Flutter 的文本布局会把 UI 线程
/// 堵死（打开就卡、返回键都按不动），所以必须切块。
class TxtEditorPage extends StatefulWidget {
  const TxtEditorPage({super.key, required this.item});

  final FileItemModel item;

  @override
  State<TxtEditorPage> createState() => _TxtEditorPageState();
}

class _TxtEditorPageState extends State<TxtEditorPage>
    with WidgetsBindingObserver {
  final TextEditingController _c = TextEditingController();

  bool _loading = true;
  String? _loadError;
  String _encoding = '';
  String? _note;

  bool _serverDirty = false;
  bool _saving = false;
  DateTime? _savedAt;
  String? _saveError;

  int _fontSize = 16;

  /// 全文被切成若干块；[TextField] 只装 [_at] 这块
  List<String> _chunks = <String>[''];

  /// 除当前块以外的总字数（省得每次 join 全文）
  int _lenOthers = 0;
  int _at = 0;

  Timer? _draftTimer;
  Timer? _netTimer;
  Timer? _retryTimer;
  Timer? _tickTimer;

  bool _leaving = false;
  bool _disposed = false;
  bool _suspend = false;

  String get _path => widget.item.path;

  int get _totalChars => _lenOthers + _c.text.length;

  /// 全文（保存 / 复制时拼一次）
  String get _fullText {
    if (_chunks.length == 1) return _chunks[0];
    final copy = List<String>.of(_chunks);
    copy[_at] = _c.text;
    return copy.join();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _c.addListener(_onChanged);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // 最后一道保险：临死前把内容同时写进草稿和云端（都不 await，
    // 但草稿是同步取的文本，写入是正常的异步 IO，进程还没被杀就能落盘）
    final text = _fullText;
    final dirty = _serverDirty;
    TxtDraftStore.write(_path, text).catchError((Object _) {});
    if (dirty) {
      TxtLoader.save(_path, text).catchError((Object e) {
        ErrorLog.add(e, StackTrace.current, where: 'TxtEditorPage.disposeSave');
      });
    }
    _disposed = true;
    _draftTimer?.cancel();
    _netTimer?.cancel();
    _retryTimer?.cancel();
    _tickTimer?.cancel();
    _c.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _flush();
    }
  }

  // ---------- 加载 ----------

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    TxtText? doc;
    String? err;
    try {
      doc = await TxtLoader.load(widget.item);
    } catch (e) {
      err = e.toString();
      ErrorLog.add(e, StackTrace.current, where: 'TxtEditorPage.load');
    }
    final draft = await TxtDraftStore.read(_path);
    if (!mounted) return;

    var text = doc?.text ?? '';
    String? note;

    if (draft != null) {
      if (doc == null) {
        text = draft.text;
        note = '云端读取失败，已恢复本地草稿';
      } else if (draft.text != doc.text) {
        if (!mounted) return;
        final restore = await showAppConfirm(
          context: context,
          title: '发现未保存的草稿',
          content: '上次编辑的内容还没同步到云端'
              '（${_fmt(draft.savedAt)}）。要恢复吗？',
          confirmText: '恢复草稿',
          cancelText: '丢弃',
        );
        if (restore == true) {
          text = draft.text;
          note = '已恢复未同步的草稿';
        } else {
          await TxtDraftStore.clear(_path);
        }
      } else {
        // 草稿和云端一致：说明已经存过了
        await TxtDraftStore.clear(_path);
      }
    }

    if (!mounted) return;
    final chunks = TxtChunker.split(text);
    _suspend = true;
    _chunks = chunks;
    _at = 0;
    _lenOthers = text.length - chunks[0].length;
    _c.text = chunks[0];
    _c.selection = TextSelection.collapsed(offset: chunks[0].length);
    _suspend = false;
    setState(() {
      _loading = false;
      _encoding = doc?.encoding ?? '';
      _loadError = doc == null ? (err ?? '读取失败') : null;
      _note = note;
    });
  }

  // ---------- 块切换 ----------

  void _syncCurrentChunk() {
    if (_at >= 0 && _at < _chunks.length) _chunks[_at] = _c.text;
  }

  void _goChunk(int i) {
    if (i < 0 || i >= _chunks.length || i == _at) return;
    _syncCurrentChunk();
    final len = _chunks[i].length;
    _lenOthers = _totalChars - len;
    _at = i;
    _suspend = true;
    _c.text = _chunks[i];
    _c.selection = TextSelection.collapsed(offset: _chunks[i].length);
    _suspend = false;
    setState(() {});
    // 换块等于一次内容改动，立刻写草稿（防止切块后直接被杀）
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 100), _writeDraft);
  }

  void _pickChunk() {
    final controller =
        TextEditingController(text: '${_at + 1}');
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('跳到第几段'),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(hintText: '1 ~ ${_chunks.length}'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              final n = int.tryParse(controller.text.trim());
              Navigator.pop(ctx);
              if (n != null) _goChunk((n - 1).clamp(0, _chunks.length - 1));
            },
            child: const Text('跳转'),
          ),
        ],
      ),
    );
  }

  // ---------- 改动 ----------

  void _onChanged() {
    if (_suspend) return;
    _syncCurrentChunk();
    _serverDirty = true;
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 100), _writeDraft);
    _scheduleServerSave();
    // 状态栏（字数 / 保存中）节流刷新，别每敲一个字重建整页
    if (_tickTimer == null || !_tickTimer!.isActive) {
      _tickTimer = Timer(const Duration(milliseconds: 350), () {
        if (mounted) setState(() {});
      });
    }
  }

  Future<void> _writeDraft() async {
    try {
      await TxtDraftStore.write(_path, _fullText);
    } catch (_) {}
  }

  void _scheduleServerSave() {
    _netTimer?.cancel();
    _netTimer = Timer(const Duration(milliseconds: 1200), _saveServer);
  }

  Future<void> _saveServer() async {
    if (_saving || !_serverDirty || _disposed) return;
    _saving = true;
    _syncCurrentChunk();
    final text = _fullText;
    if (mounted) setState(() {});
    try {
      await TxtLoader.save(_path, text);
      _savedAt = DateTime.now();
      _saveError = null;
      _serverDirty = !_disposed && _fullText != text; // 保存期间又改了
      if (!_serverDirty) await TxtDraftStore.clear(_path);
    } catch (e) {
      _saveError = '同步失败（内容已存在本地草稿，会自动重试）';
      ErrorLog.add(e, StackTrace.current, where: 'TxtEditorPage.save');
      _retryTimer?.cancel();
      _retryTimer = Timer(const Duration(seconds: 5), _saveServer);
    } finally {
      _saving = false;
      if (mounted) setState(() {});
    }
  }

  /// 立刻把两层都刷一次（切后台 / 退出页面）
  Future<void> _flush() async {
    _draftTimer?.cancel();
    _netTimer?.cancel();
    if (_disposed) return; // 已经销毁：dispose 里已经写过一次草稿
    await _writeDraft();
    if (_serverDirty) await _saveServer();
  }

  Future<void> _leave() async {
    if (_leaving) return;
    _leaving = true;
    await _flush();
    if (!mounted) return;
    Navigator.pop(context, true);
  }

  // ---------- UI ----------

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // 系统返回键直接放行：dispose 里会把草稿 + 云端都刷一次；
      // 顶栏返回按钮走 _leave()，会把云端同步也 await 完再退出。
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _flush();
      },
      child: Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(
          backgroundColor: AppColors.surface,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_ios_new, size: 18),
            onPressed: _leave,
          ),
          titleSpacing: 0,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(widget.item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: AppColors.ink)),
              const SizedBox(height: 2),
              Text(_statusText,
                  style: TextStyle(
                      fontSize: 11,
                      color: _saveError != null
                          ? AppColors.danger
                          : AppColors.ink3)),
            ],
          ),
          actions: [
            if (_saving)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 14),
                child: Center(
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              ),
            PopupMenuButton<String>(
              icon: Icon(Icons.more_horiz, color: AppColors.ink2),
              onSelected: _onMenu,
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'reload', child: Text('重新从云端加载')),
                PopupMenuItem(value: 'size', child: Text('字号')),
                PopupMenuItem(value: 'copy', child: Text('复制全文')),
                PopupMenuItem(value: 'draft', child: Text('清空本地草稿')),
              ],
            ),
          ],
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _loadError != null
                ? _errorView()
                : Column(
                    children: [
                      if (_note != null) _noticeBar(_note!),
                      if (_chunks.length > 1) _chunkBar(),
                      Expanded(child: _editor()),
                      _footer(),
                    ],
                  ),
      ),
    );
  }

  String get _statusText {
    if (_loadError != null) return '读取失败';
    if (_saveError != null) return _saveError!;
    if (_saving) return '正在同步到云端…';
    if (_serverDirty) return '未同步';
    final t = _savedAt;
    if (t == null) return '已同步';
    return '已保存 ${_hhmmss(t)}';
  }

  /// 分块导航（大文件才有）
  Widget _chunkBar() {
    return Container(
      color: AppColors.surface,
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 0),
      child: Row(
        children: [
          IconButton(
            iconSize: 20,
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.chevron_left, color: AppColors.ink2),
            onPressed: _at > 0 ? () => _goChunk(_at - 1) : null,
          ),
          Expanded(
            child: GestureDetector(
              onTap: _pickChunk,
              behavior: HitTestBehavior.opaque,
              child: Text(
                '第 ${_at + 1} / ${_chunks.length} 段 · 本段 ${_c.text.length} 字',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11.5, color: AppColors.ink3),
              ),
            ),
          ),
          IconButton(
            iconSize: 20,
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.chevron_right, color: AppColors.ink2),
            onPressed:
                _at < _chunks.length - 1 ? () => _goChunk(_at + 1) : null,
          ),
        ],
      ),
    );
  }

  Widget _editor() {
    return Container(
      color: AppColors.bg,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
      child: TextField(
        controller: _c,
        maxLines: null,
        expands: true,
        textAlignVertical: TextAlignVertical.top,
        keyboardType: TextInputType.multiline,
        style: TextStyle(
          fontSize: _fontSize.toDouble(),
          height: 1.6,
          color: AppColors.ink,
        ),
        cursorColor: AppColors.primary,
        decoration: InputDecoration(
          border: InputBorder.none,
          hintText: '开始输入…',
          hintStyle: TextStyle(color: AppColors.ink3),
        ),
      ),
    );
  }

  Widget _footer() {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
      color: AppColors.surface,
      child: Row(
        children: [
          Text('$_totalChars 字',
              style: TextStyle(fontSize: 11, color: AppColors.ink3)),
          const SizedBox(width: 12),
          if (_encoding.isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: AppColors.primarySoft,
                borderRadius: BorderRadius.circular(4),
              ),
              child:
                  Text(_encoding, style: TextStyle(fontSize: 10, color: AppColors.primary)),
            ),
          const Spacer(),
          Text('自动保存已开启',
              style: TextStyle(fontSize: 11, color: AppColors.ink3)),
        ],
      ),
    );
  }

  Widget _noticeBar(String text) {
    return Container(
      width: double.infinity,
      color: AppColors.warningBg,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          const Icon(Icons.info_outline, size: 15, color: AppColors.warning),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text,
                style: TextStyle(fontSize: 11.5, color: AppColors.ink2)),
          ),
        ],
      ),
    );
  }

  Widget _errorView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off_rounded, size: 40, color: AppColors.ink3),
            const SizedBox(height: 12),
            Text('读取失败：$_loadError',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: AppColors.ink2)),
            const SizedBox(height: 16),
            OutlinedButton(
              onPressed: _load,
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _onMenu(String v) async {
    switch (v) {
      case 'reload':
        if (_serverDirty) {
          final ok = await showAppConfirm(
            context: context,
            title: '重新加载',
            content: '当前有未同步的修改，重新加载会丢掉它们。继续吗？',
            danger: true,
          );
          if (ok != true) return;
        }
        await _load();
        break;
      case 'size':
        _pickFontSize();
        break;
      case 'copy':
        final text = _fullText;
        await Clipboard.setData(ClipboardData(text: text));
        if (!mounted) return;
        ScaffoldMessenger.of(context)
            .showSnackBar(appSnack('已复制 ${text.length} 字'));
        break;
      case 'draft':
        await TxtDraftStore.clear(_path);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(appSnack('已清空本地草稿'));
        break;
    }
  }

  void _pickFontSize() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('字号 $_fontSize',
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: AppColors.ink)),
                Slider(
                  value: _fontSize.toDouble(),
                  min: 12,
                  max: 26,
                  divisions: 14,
                  onChanged: (v) {
                    setSheet(() => _fontSize = v.round());
                    setState(() {});
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static String _hhmmss(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:'
      '${t.minute.toString().padLeft(2, '0')}:'
      '${t.second.toString().padLeft(2, '0')}';

  static String _fmt(DateTime t) => '${t.month}-${t.day} ${_hhmmss(t)}';
}
