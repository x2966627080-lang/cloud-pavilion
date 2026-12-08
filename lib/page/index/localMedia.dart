import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:cloudpavilion/config/AppText.dart';
import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:photo_manager/photo_manager.dart';

import 'package:cloudpavilion/config/AppTheme.dart';
import 'package:cloudpavilion/config/AppWidgets.dart';
import 'package:cloudpavilion/page/index/localMediaViewer.dart';
import 'package:cloudpavilion/page/tools/FolderPicker.dart';
import 'package:cloudpavilion/util/AppBack.dart';
import 'package:cloudpavilion/util/LocalThumbCache.dart';
import 'package:cloudpavilion/util/MediaBackupDelete.dart';
import 'package:cloudpavilion/util/MediaDeleteBridge.dart';
import 'package:cloudpavilion/model/UploadTaskModel.dart';
import 'package:cloudpavilion/util/ErrorText.dart';
import 'package:cloudpavilion/util/MediaShare.dart';
import 'package:cloudpavilion/util/SpUtils.dart';
import 'package:cloudpavilion/util/UploadManager.dart';

/// 选中的本机媒体（已解析出真实文件路径）
class LocalMediaPick {
  final String path;
  final String name;
  final int size;

  const LocalMediaPick({
    required this.path,
    required this.name,
    required this.size,
  });
}

/// 本机媒体库：直接浏览手机里的图片 / 视频 / 音频，
/// 多选后一次性交给上传队列（替代在系统文件选择器里翻文件夹）。
class LocalMediaPage extends StatefulWidget {
  /// true：作为底部导航的「相册」页嵌入使用（不显示关闭按钮，选完直接上传）
  final bool embedded;

  /// true：当作「挑一张图」用（如个性化背景图）：标题与按钮改成挑选语义，
  /// 不提供删除 / 分享入口，避免误操作
  final bool pickMode;

  /// 多选状态变化（进入 / 退出）：嵌入模式用它把外层底栏收起来，
  /// 免得下面叠两条操作栏
  final ValueChanged<bool>? onSelectionChanged;

  const LocalMediaPage({
    super.key,
    this.embedded = false,
    this.pickMode = false,
    this.onSelectionChanged,
  });

  @override
  State<LocalMediaPage> createState() => _LocalMediaPageState();
}

class _LocalMediaPageState extends State<LocalMediaPage>
    with WidgetsBindingObserver {
  static const _pageSize = 90;

  /// 每行列数与间距（连选的坐标换算要和 gridDelegate 保持一致）
  static const double _cellGap = 2;
  static const double _cellPad = 2;

  /// 每行几张：可在顶部「缩略图大小」里调（2~6），持久化
  int _cols = 4;

  /// 按日期分组后的结果（近一个月按天、更早按月）。
  ///
  /// **只在 [_assets] 或列数变化后重算**（见 [_ensureGroups]），不在 build 里算：
  /// 以前每帧都重新切组，分组对象每次都是新的，网格随之整棵重建，
  /// 既闪又会让手势换算读到「上一帧的几何」。
  List<_MediaGroup> _groups = [];
  bool _groupsDirty = true;

  /// 分组标题的固定高度：布局与命中测试共用同一个常量，几何一定一致
  static const double _headerH = 44;

  /// 滚动视图自身的 key（只有这一个，位置固定）。
  ///
  /// 以前是「每个分组一个 GlobalKey」去量各自网格的 RenderBox，
  /// 删照片导致分组位移时，同一个 key 会被两个正在挂载的网格同时占用：
  /// 抛重复 key 异常 → 整段不绘制（日期照片不显示）、每帧重建（闪）、
  /// 命中测试全废（选不中、划不动）。改成纯数学换算后这类问题不复存在。
  final GlobalKey _listKey = GlobalKey();

  /// 选中集合的变化计数。格子 / 标题栏 / 操作条各自监听它做局部重建，
  /// 划选时不重建整棵列表（一次手势几十次全量重建必然掉帧）
  final ValueNotifier<int> _selTick = ValueNotifier<int>(0);

  /// 当前格子边长对应的缩略图请求像素（按屏幕密度放大，避免糊）
  int _thumbPx = 300;

  RequestType _type = RequestType.image;
  AssetPathEntity? _path;
  final List<AssetEntity> _assets = [];
  final Set<String> _selectedIds = {};
  final Map<String, AssetEntity> _selected = {};

  final ScrollController _scroll = ScrollController();

  bool _loading = false;
  bool _hasMore = true;
  int _page = 0;
  bool _needPermission = false;

  /// 只有部分访问权限（Android 14「选中的照片和视频」）时，视频列表可能为空
  bool _limited = false;

  /// 相册页上传目标目录（默认跟随「存储」页当前目录，可在此单独指定）
  String _targetMenu = '';

  /// 「备份并删除」进行中：避免重复触发与并发上传
  bool _deleting = false;

  /// 划选进行中（此时手指划过就选中 / 取消，不需要一格格点）
  bool _swiping = false;

  /// 本次划选的方向：true = 选中，false = 取消。
  /// 由起点那一格的状态决定，所以「再划一遍已选的区域」就是整片取消。
  bool? _swipeOn;

  /// 上一次划选经过的格子下标（快速划动时按区间补齐，避免漏格）
  int? _swipeLast;

  /// 划选时手指最后的位置（用于边缘自动滚动）
  Offset? _lastSwipeGlobal;

  /// 本次划选是「长按」起步的吗。
  ///
  /// 只有长按自己起步的划选，才需要由长按的 cancel / end 来收尾；
  /// 否则横向拖动起步的划选会被长按的 cancel 顺手清掉
  /// （手指一移动，长按就判定失败而 cancel —— 这正是「划了只选中第一张」的原因）。
  bool _sweepByLongPress = false;

  /// 震动限流：连续划选时别每格都发一次平台调用，否则低端机明显掉帧
  int _lastHapticMs = 0;

  Timer? _autoScrollTimer;

  /// 从系统设置页返回时的唤醒（引导授权「所有文件访问权限」用）
  Completer<void>? _resumeSignal;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 挑图模式固定看图片
    if (widget.pickMode) _type = RequestType.image;
    // 缩略图大小（每行几张）恢复
    _loadCols();
    // 全局返回键：多选时先退出多选，而不是直接退出 App
    // （只登记嵌入模式：独立打开的相册页是一层路由，返回就是关闭它）
    if (widget.embedded) AppBack.registerTab(3, _handleBack);
    _scroll.addListener(() {
      // 离底部还有 600px 就开始加载下一批：一屏内滑到底不会出现空档
      if (_scroll.position.extentAfter < 600) _loadMore();
    });
    _init();
    if (widget.embedded) _loadTarget();
  }

  Future<void> _loadCols() async {
    final c = await SpUtils.getInt('galleryCols', 4);
    if (!mounted) return;
    final v = c.clamp(2, 6);
    if (v != _cols) setState(() => _cols = v);
  }

  /// 返回键：多选状态下先退出多选
  bool _handleBack() {
    if (!_selectionMode) return false;
    _exitSelection();
    return true;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final s = _resumeSignal;
      if (s != null && !s.isCompleted) s.complete();
      // 回到前台顺便重扫一次：刚拍的照片 / 在别的 App 删掉的图能及时反映，
      // 不重扫时会出现「明明有照片但这天不显示」。多选 / 删除中不动，免打扰。
      if (widget.embedded && !_selectionMode && !_deleting && !_needPermission) {
        _refreshQuietly();
      }
    }
  }

  /// 静默刷新：不清旧数据、不弹进度，只把新结果换进来（不会闪白屏）
  Future<void> _refreshQuietly() async {
    if (_loading) return;
    await _reload();
  }

  /// 等待用户从系统设置页回到 App（最多 [timeout]）
  Future<void> _waitResume(
      {Duration timeout = const Duration(seconds: 90)}) async {
    final c = Completer<void>();
    _resumeSignal = c;
    try {
      await c.future.timeout(timeout);
    } catch (_) {
      // 超时也继续，下面会再查一次权限
    }
    _resumeSignal = null;
  }

  /// 上一次上传到的目录（只作为下次选目录时的起点，不再在顶栏展示）
  Future<void> _loadTarget() async {
    final own = await SpUtils.getString('galleryUploadMenu');
    if (!mounted || own.isEmpty) return;
    setState(() => _targetMenu = own);
  }

  @override
  void dispose() {
    // 只有登记过的嵌入模式才需要撤销，避免误删底部「相册」页的处理器
    if (widget.embedded) AppBack.unregisterTab(3);
    _autoScrollTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _scroll.dispose();
    _selTick.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final ok = await _ensurePermission(_type);
    if (!mounted) return;
    if (!ok) {
      setState(() => _needPermission = true);
      return;
    }
    await _reload();
  }

  /// 申请权限。
  ///
  /// 图片和视频在 Android 13+ 是两个独立权限（READ_MEDIA_IMAGES / READ_MEDIA_VIDEO），
  /// 只按当前 tab 申请会导致「图片能看、切到视频是空列表」。所以只要不是音频，
  /// 一律按 [RequestType.common] 把图片 + 视频一起申请。
  Future<bool> _ensurePermission(RequestType type) async {
    final reqType =
        type == RequestType.audio ? RequestType.audio : RequestType.common;
    final ps = await PhotoManager.requestPermissionExtend(
      requestOption: PermissionRequestOption(
        androidPermission:
            AndroidPermission(type: reqType, mediaLocation: false),
      ),
    );
    _limited = ps.isLimited;
    return ps.isAuth || ps.hasAccess;
  }

  Future<void> _switchType(RequestType type) async {
    if (_type == type) return;
    setState(() {
      _type = type;
      _assets.clear();
      _page = 0;
      _hasMore = true;
      _groupsDirty = true;
      _groups = [];
    });
    // 换类型后列表内容变短，滚动位置要归零，否则会停在空白处
    if (_scroll.hasClients) _scroll.jumpTo(0);
    final ok = await _ensurePermission(type);
    if (!mounted) return;
    if (!ok) {
      setState(() => _needPermission = true);
      return;
    }
    setState(() => _needPermission = false);
    await _reload();
  }

  Future<void> _reload() async {
    setState(() => _loading = true);
    try {
      final paths = await PhotoManager.getAssetPathList(
        type: _type,
        onlyAll: true,
        filterOption: FilterOptionGroup(
          orders: [const OrderOption(type: OrderOptionType.createDate, asc: false)],
        ),
      );
      if (!mounted) return;
      if (paths.isEmpty) {
        setState(() {
          _path = null;
          _assets.clear();
          _hasMore = false;
          _groupsDirty = true;
        });
        return;
      }
      _path = paths.first;
      final list = await _path!.getAssetListPaged(page: 0, size: _pageSize);
      if (!mounted) return;
      setState(() {
        _assets
          ..clear()
          ..addAll(list);
        _page = 0;
        _hasMore = list.length == _pageSize;
        _groupsDirty = true;
      });
    } catch (e) {
      if (!mounted) return;
      SmartDialog.showToast('读取本机媒体失败：$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadMore() async {
    if (_loading || !_hasMore || _path == null) return;
    setState(() => _loading = true);
    try {
      final next = await _path!.getAssetListPaged(page: _page + 1, size: _pageSize);
      if (!mounted) return;
      setState(() {
        _page += 1;
        _assets.addAll(next);
        _hasMore = next.length == _pageSize;
        _groupsDirty = true;
      });
    } catch (_) {
      if (mounted) setState(() => _hasMore = false);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _toggle(AssetEntity a) {
    if (_selectedIds.contains(a.id)) {
      _selectedIds.remove(a.id);
      _selected.remove(a.id);
    } else {
      _selectedIds.add(a.id);
      _selected[a.id] = a;
    }
    _notifySel();
  }

  /// 通知选中集合变化：只让监听的格子 / 标题栏 / 操作条重建
  void _notifySel() {
    if (!mounted) return;
    _selTick.value++;
    // 进出多选时通知外层（收起 / 显示底部导航）
    final now = _selectionMode;
    if (now != _lastSelNotified) {
      _lastSelNotified = now;
      widget.onSelectionChanged?.call(now);
    }
  }

  /// 上一次通知出去的「是否多选」，避免每次勾选都回调外层
  bool _lastSelNotified = false;

  /// 是否处于多选状态（有选中项即视为多选）
  bool get _selectionMode => _selectedIds.isNotEmpty;

  /// 挑图模式：把点中的那张解析成真实路径并直接返回给调用方
  Future<void> _pickAndReturn(AssetEntity a) async {
    try {
      final f = await a.file;
      if (f == null) {
        if (mounted) SmartDialog.showToast('这张图读不出来，换一张试试');
        return;
      }
      final size = await f.length();
      if (!mounted) return;
      Navigator.pop(
        context,
        <LocalMediaPick>[
          LocalMediaPick(
            path: f.path,
            name: a.title ?? f.uri.pathSegments.last,
            size: size,
          ),
        ],
      );
    } catch (_) {
      if (mounted) SmartDialog.showToast('这张图读不出来，换一张试试');
    }
  }

  /// 打开本地看图层（图片可双指缩放、左右滑动切换；视频直接播放）
  ///
  /// 用带淡入的自定义路由 + 半透明（opaque: false），这样缩略图 → 大图的
  /// Hero 飞行过程中，下面的相册网格还看得见，和系统相册的观感一致。
  void _openViewer(AssetEntity a) {
    if (a.type == AssetType.audio) {
      SmartDialog.showToast('音频暂不支持大图预览，长按可选中上传');
      return;
    }
    final list = _assets
        .where((e) => e.type == AssetType.image || e.type == AssetType.video)
        .toList();
    final index = list.indexWhere((e) => e.id == a.id);
    if (index < 0) return;
    Navigator.push(
      context,
      PageRouteBuilder<void>(
        opaque: false,
        barrierColor: Colors.transparent,
        transitionDuration: const Duration(milliseconds: 280),
        reverseTransitionDuration: const Duration(milliseconds: 240),
        pageBuilder: (_, __, ___) =>
            LocalMediaViewer(assets: list, initialIndex: index),
        transitionsBuilder: (_, animation, __, child) {
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          );
          return FadeTransition(opacity: curved, child: child);
        },
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 按日期分组（近一个月按天，更早按月）
  // ---------------------------------------------------------------------------

  /// 从创建时间里取出「某一天」，去掉时分秒，方便按天比较
  DateTime _dayOf(DateTime t) => DateTime(t.year, t.month, t.day);

  /// 日分组标题：今天 / 昨天 / 前天 / 8月12日 周三
  String _dayLabel(DateTime day, DateTime today) {
    final diff = today.difference(day).inDays;
    if (diff == 0) return '今天';
    if (diff == 1) return '昨天';
    if (diff == 2) return '前天';
    const week = ['一', '二', '三', '四', '五', '六', '日'];
    return '${day.month}月${day.day}日 周${week[day.weekday - 1]}';
  }

  /// 由 [_assets]（已按创建时间倒序）切出分组
  List<_MediaGroup> _computeGroups() {
    final today = _dayOf(DateTime.now());
    // 「一个月」按 30 天算：30 天内按天分组，更早的按月合并
    final cutoff = today.subtract(const Duration(days: 30));
    final out = <_MediaGroup>[];
    String? curKey;
    _MediaGroup? cur;
    for (final a in _assets) {
      final t = a.createDateTime.toLocal();
      final day = _dayOf(t);
      final byMonth = day.isBefore(cutoff);
      final key = byMonth
          ? 'M-${t.year}-${t.month}'
          : 'D-${t.year}-${t.month}-${t.day}';
      if (key != curKey) {
        curKey = key;
        cur = _MediaGroup(
          key: key,
          label: byMonth ? '${t.year}年${t.month}月' : _dayLabel(day, today),
          items: <AssetEntity>[],
        );
        out.add(cur);
      }
      cur!.items.add(a);
    }
    return out;
  }

  /// 需要时才重算分组（[_groupsDirty] 由素材 / 列数变化置位）
  void _ensureGroups() {
    if (!_groupsDirty) return;
    _groups = _computeGroups();
    _groupsDirty = false;
  }

  /// 单格边长（正方形，与 SliverGridDelegate 的算法保持一致）
  double _cellExtent(double width) {
    final w = width - _cellPad * 2 - _cellGap * (_cols - 1);
    return w <= 0 ? 0 : w / _cols;
  }

  /// 网格多给 1px 余量：网格按浮点算出的小数行高可能比理论值多出零点几像素，
  /// 少给就会把最后一行裁掉一条边
  static const double _gridSlack = 1;

  /// 一个分组占的总高度（标题 + 网格），布局与命中测试共用这份算法
  double _groupHeight(int count, double extent) {
    if (extent <= 0 || count <= 0) return _headerH;
    final rows = (count + _cols - 1) ~/ _cols;
    return _headerH + rows * extent + (rows - 1) * _cellGap + _gridSlack;
  }

  /// [index] 落在哪个分组：返回 (分组起始下标, 分组长度)
  (int, int) _groupRangeOf(int index) {
    var start = 0;
    for (final g in _groups) {
      if (index < start + g.items.length) return (start, g.items.length);
      start += g.items.length;
    }
    return (0, 0);
  }

  /// 缩略图大小（每行 2~6 张）
  void _showThumbSizeSheet() {
    var v = _cols;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(pagePad, 8, pagePad, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 6),
                const SheetHandle(),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Text('缩略图大小',
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: AppColors.ink)),
                    const Spacer(),
                    Text('每行 $v 张',
                        style: TextStyle(
                            fontSize: 12.5, color: AppColors.ink3)),
                  ],
                ),
                const SizedBox(height: 4),
                Slider(
                  value: v.toDouble(),
                  min: 2,
                  max: 6,
                  divisions: 4,
                  label: '$v 列',
                  activeColor: AppColors.primary,
                  inactiveColor: AppColors.line,
                  onChanged: (x) {
                    final n = x.round();
                    setSheet(() => v = n);
                    setState(() => _cols = n);
                    SpUtils.setInt('galleryCols', n);
                  },
                ),
                const SizedBox(height: 2),
                // 示意格子：直观看到格子变大变小
                Row(
                  children: [
                    for (var i = 0; i < v; i++)
                      Expanded(
                        child: Container(
                          height: 34,
                          margin: const EdgeInsets.symmetric(horizontal: 1.5),
                          decoration: BoxDecoration(
                            color: AppColors.primarySoft,
                            borderRadius: BorderRadius.circular(6),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Text('格子越小，一屏能看到的照片越多',
                    style:
                        TextStyle(fontSize: 11.5, color: AppColors.ink3)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 把选中的媒体解析成真实文件路径。
  /// 嵌入模式（底部「相册」页）直接上传到目标目录；独立模式返回给调用方。
  Future<void> _confirm() async {
    if (_selected.isEmpty) return;
    final picks = <LocalMediaPick>[];
    var failed = 0;
    for (final a in _selected.values) {
      try {
        final f = await a.file;
        if (f == null) {
          failed++;
          continue;
        }
        picks.add(LocalMediaPick(
          path: f.path,
          name: a.title ?? f.uri.pathSegments.last,
          size: await f.length(),
        ));
      } catch (_) {
        failed++;
      }
    }
    if (!mounted) return;
    if (picks.isEmpty) {
      SmartDialog.showToast(failed > 0
          ? '这些文件读不到，可能是云端 / 受保护的照片'
          : '没有可上传的文件');
      return;
    }
    if (widget.embedded) {
      // 上传目标目录在「点上传」这一步才问，不再用顶栏预先选一个。
      // 起点给「存储」页当前目录，省得每次都从根目录翻。
      final cur = await SpUtils.getString('currentMenu');
      if (!mounted) return;
      final picked = await FolderPicker.pick(
        context,
        startUri: _targetMenu.isNotEmpty
            ? _targetMenu
            : (cur.isEmpty ? '/' : cur),
        allowCopy: false,
        title: '上传到',
        confirmLabel: '上传到此文件夹',
      );
      if (picked == null || !mounted) return;
      final dst = picked.uri;
      // 记住这次选的目录，下次选目录时直接从这儿起步
      if (dst != _targetMenu) {
        setState(() => _targetMenu = dst);
        SpUtils.setString('galleryUploadMenu', dst);
      }
      var added = 0;
      for (final p in picks) {
        UploadManager.instance.startUpload(
          name: p.name,
          uri: '$dst/${Uri.encodeComponent(p.name)}',
          sourcePath: p.path,
          size: p.size,
        );
        added++;
      }
      _selected.clear();
      _selectedIds.clear();
      _notifySel();
      SmartDialog.showToast(
          '已添加 $added 个上传任务${failed > 0 ? '，$failed 个读取失败' : ''}');
      return;
    }
    Navigator.pop(context, picks);
  }

  /// 分享选中的文件到其它应用（微信 / QQ / 邮件……）。
  ///
  /// 直接把相册记录的 content Uri 交给系统分享面板，不复制文件：
  /// 秒开，且对方拿到的是原图。选中的顺序就是分享出去的顺序。
  Future<void> _shareSelected() async {
    if (_selected.isEmpty || _deleting) return;
    final err = await MediaShare.share(_selected.values.toList());
    if (err != null) SmartDialog.showToast(err);
  }

  /// 用别的 App 打开选中的文件（系统「打开方式」选择器）。
  ///
  /// 系统一次只接受一个文件，所以多选时只把第一张交出去。
  Future<void> _openWithSelected() async {
    if (_selected.isEmpty || _deleting) return;
    final first = _selected.values.first;
    final err = await MediaShare.openWith(first);
    if (err != null) {
      SmartDialog.showToast(err);
      return;
    }
    if (_selected.length > 1) {
      SmartDialog.showToast('「打开方式」一次只能打开一个，已用选中的第一项');
    }
  }

  /// 上传到指定云端文件夹，成功后删掉手机里的原文件（操作条上的「移到云端」）。
  ///
  /// 与「删除」的区别：这份文件不经过回收站，直接留在用户挑的目标目录里。
  /// 仍然只有确实上传成功的项才会删本地，中途失败不会丢照片。
  Future<void> _uploadToFolderAndDelete() async {
    if (_selected.isEmpty || _deleting) return;

    // 1) 选目标文件夹（起点与「上传」按钮一致，省得每次从根目录翻）
    final cur = await SpUtils.getString('currentMenu');
    if (!mounted) return;
    final picked = await FolderPicker.pick(
      context,
      startUri: _targetMenu.isNotEmpty ? _targetMenu : (cur.isEmpty ? '/' : cur),
      allowCopy: false,
      title: '上传到',
      confirmLabel: '上传到此文件夹',
    );
    if (picked == null || !mounted) return;
    final dst = picked.uri;
    if (dst != _targetMenu) {
      setState(() => _targetMenu = dst);
      SpUtils.setString('galleryUploadMenu', dst);
    }

    // 2) 解析成真实文件（云端 / 受保护的照片拿不到路径，跳过并计数）
    final items = <LocalDeleteItem>[];
    var unreadable = 0;
    for (final a in List.of(_selected.values)) {
      try {
        final f = await a.file;
        if (f == null) {
          unreadable++;
          continue;
        }
        final size = await f.length();
        if (size <= 0) {
          unreadable++;
          continue;
        }
        final title = a.title;
        items.add(LocalDeleteItem(
          asset: a,
          path: f.path,
          name: (title != null && title.isNotEmpty)
              ? title
              : f.uri.pathSegments.last,
          size: size,
        ));
      } catch (_) {
        unreadable++;
      }
    }
    if (!mounted) return;
    if (items.isEmpty) {
      SmartDialog.showToast('这些文件读不到，可能是云端 / 受保护的照片');
      return;
    }

    // 删手机相册同样要过「所有文件访问权限」，否则每张都弹一次系统确认
    await _ensureSilentPermission();
    if (!mounted) return;

    setState(() => _deleting = true);
    try {
      final outcome = await showDialog<BackupDeleteOutcome>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _MoveToCloudDialog(items: items, dirUri: dst),
      );
      if (!mounted || outcome == null) return;

      await _applyDeleteOutcome(outcome, items.map((e) => e.asset).toList());
      if (!mounted) return;

      final parts = <String>[];
      if (outcome.deletedLocal > 0) {
        parts.add('已把 ${outcome.deletedLocal} 项移到云端并删掉本地');
      }
      if (outcome.backedUp > outcome.deletedLocal) {
        parts.add('${outcome.backedUp - outcome.deletedLocal} 项已上传但本地未删');
      }
      if (unreadable > 0) parts.add('$unreadable 项读取失败');
      if (outcome.hasFailure) parts.add('${outcome.failures.length} 项未完成');
      SmartDialog.showToast(parts.isEmpty ? '没有可上传的项目' : parts.join('，'));
      if (outcome.hasFailure) _showDeleteFailures(outcome.failures);
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  /// 删除选中的本机文件。
  ///
  /// 分两种走法：
  /// * 普通照片 / 小视频：先备份到云端回收站，再删手机相册（删错还能恢复）；
  /// * **超过 10 MB 的视频**：不上传云端（省流量，也免得云盘里堆一份大文件），
  ///   直接从手机相册**永久删除**——云端没有副本，所以要先连续确认 3 次。
  Future<void> _deleteSelected() async {
    if (_selected.isEmpty || _deleting) return;
    setState(() => _deleting = true);
    try {
      // 先把选中项解析成真实文件（云端 / 受保护的照片拿不到路径，直接跳过）
      final items = <LocalDeleteItem>[];
      var unreadable = 0;
      for (final a in List.of(_selected.values)) {
        try {
          final f = await a.file;
          if (f == null) {
            unreadable++;
            continue;
          }
          final size = await f.length();
          if (size <= 0) {
            unreadable++;
            continue;
          }
          final title = a.title;
          items.add(LocalDeleteItem(
            asset: a,
            path: f.path,
            name: (title != null && title.isNotEmpty)
                ? title
                : f.uri.pathSegments.last,
            size: size,
          ));
        } catch (_) {
          unreadable++;
        }
      }
      if (!mounted) return;
      if (items.isEmpty) {
        SmartDialog.showToast('这些文件读不到，可能是云端 / 受保护的照片');
        return;
      }

      // 大视频（>10 MB）不上传云端，删掉就是永久删除，所以连确认 3 次
      const bigVideoBytes = 10 * 1024 * 1024;
      bool isBigVideo(LocalDeleteItem it) =>
          it.asset.type == AssetType.video && it.size > bigVideoBytes;
      final purgeItems = items.where(isBigVideo).toList();
      final backupItems = items.where((it) => !isBigVideo(it)).toList();

      if (purgeItems.isNotEmpty) {
        final totalMb = purgeItems.fold<int>(0, (s, it) => s + it.size) ~/
            (1024 * 1024);
        final others = backupItems.length;
        final c1 = await showAppConfirm(
          context: context,
          title: '删除大视频',
          content: '选中的 ${purgeItems.length} 个视频超过 10 MB（共约 $totalMb MB），'
              '不会备份到云端，删除后就是永久删除。'
              '${others > 0 ? '同批另外 $others 项会照常备份到云端回收站。' : ''}',
          confirmText: '继续',
        );
        if (!mounted || !c1) return;
        final c2 = await showAppConfirm(
          context: context,
          title: '再确认一次',
          content: '这些大视频不会上传云端，云端没有任何副本，'
              '删掉之后找不回来。',
          confirmText: '我了解',
          danger: true,
        );
        if (!mounted || !c2) return;
        final c3 = await showAppConfirm(
          context: context,
          title: '最后一次确认',
          content: '共 ${purgeItems.length} 个视频、约 $totalMb MB，'
              '将从本机永久删除且无法恢复。确定删除？',
          confirmText: '永久删除',
          danger: true,
        );
        if (!mounted || !c3) return;
      }

      // 没「所有文件访问权限」时系统每次都强弹确认，这里只引导一次
      await _ensureSilentPermission();
      if (!mounted) return;

      // 累计两类结果，最后合成一个 outcome 统一刷列表 / 提示
      var backedUp = 0;
      var backedDeleted = 0;
      var deletedLocal = 0;
      final deletedIds = <String>[];
      final failures = <String>[];

      // 1) 需要留备份的项：上传 → 云端软删除（进回收站）→ 删本地
      if (backupItems.isNotEmpty) {
        final r = await showDialog<BackupDeleteOutcome>(
          context: context,
          barrierDismissible: false,
          builder: (_) => _BackupDeleteDialog(items: backupItems),
        );
        if (!mounted) return;
        if (r == null) return;
        backedUp += r.backedUp;
        backedDeleted += r.deletedLocal;
        deletedLocal += r.deletedLocal;
        deletedIds.addAll(r.deletedIds);
        failures.addAll(r.failures);
      }

      // 2) 大视频：只删手机本地，云端一概不碰
      if (purgeItems.isNotEmpty) {
        try {
          final r =
              await deleteLocalAssets(purgeItems.map((e) => e.asset).toList());
          deletedLocal += r.deletedIds.length;
          deletedIds.addAll(r.deletedIds);
          if (r.keptIds.isNotEmpty) {
            final names = purgeItems
                .where((e) => r.keptIds.contains(e.asset.id))
                .map((e) => e.name)
                .join('、');
            failures.add('$names：没能从手机相册删掉');
          }
        } catch (e) {
          failures.add('大视频删除失败：${errorText(e, '未知错误')}');
        }
      }

      final outcome = BackupDeleteOutcome(
        backedUp: backedUp,
        deletedLocal: deletedLocal,
        deletedIds: deletedIds,
        failures: failures,
      );
      await _applyDeleteOutcome(outcome, items.map((e) => e.asset).toList());
      if (!mounted) return;

      final parts = <String>[];
      if (deletedLocal > 0) {
        if (purgeItems.isEmpty) {
          parts.add('已删除 $deletedLocal 项（云端回收站可恢复）');
        } else if (backupItems.isEmpty) {
          parts.add('已永久删除 $deletedLocal 项');
        } else {
          parts.add('已删除 $deletedLocal 项（大视频为永久删除）');
        }
      }
      if (backedUp > backedDeleted) {
        parts.add('${backedUp - backedDeleted} 项已备份但本地未删');
      }
      if (unreadable > 0) parts.add('$unreadable 项读取失败');
      if (failures.isNotEmpty) parts.add('${failures.length} 项未完成');
      SmartDialog.showToast(parts.isEmpty ? '没有可删除的项目' : parts.join('，'));
      if (failures.isNotEmpty) _showDeleteFailures(failures);
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  /// 删除后立刻同步网格：把真的删掉的项移出列表。
  ///
  /// 不处理的话，已删的照片还留在格子里：缩略图一直挂着，再点开会提示
  /// 「文件不存在」，必须切到别的 Tab 再回来才消失。这里用「流程结论 + 现场
  /// 复查 MediaStore」双重判定，最后再兜一次整页重扫。
  Future<void> _applyDeleteOutcome(
      BackupDeleteOutcome outcome, List<AssetEntity> submitted) async {
    final gone = outcome.deletedIds.toSet();
    final ids = submitted.map((e) => e.id).toList();

    // photo_manager 的删除返回值不可信，这里直接问 MediaStore 这批 id 还在不在
    if (ids.isNotEmpty) {
      final alive = await MediaDeleteBridge.existingIds(ids);
      if (alive != null) {
        for (final id in ids) {
          if (!alive.contains(id)) gone.add(id);
        }
      } else {
        for (final a in submitted) {
          try {
            if (await AssetEntity.fromId(a.id) == null) gone.add(a.id);
          } catch (_) {
            // 查不到就保持原判，别误删列表项
          }
        }
      }
    }

    if (!mounted) return;
    if (gone.isEmpty) {
      // 一张都没判定为已删：可能被系统拦下，重扫一次让列表回到真实状态
      if (outcome.backedUp > 0) await _reload();
      return;
    }
    // 缩略图字节还留在内存里的话，格子重绘时会先闪一下旧图，一并丢掉
    for (final id in gone) {
      LocalThumbCache.remove(id);
    }
    setState(() {
      _assets.removeWhere((a) => gone.contains(a.id));
      _groupsDirty = true;
    });
    _selectedIds.removeWhere(gone.contains);
    _selected.removeWhere((id, _) => gone.contains(id));
    _notifySel();
    // 整页删空后重新扫一次，避免停在「本机没有找到图片」的旧状态
    if (_assets.isEmpty && !_loading) await _reload();
  }

  /// 引导开启「所有文件访问权限」，只问一次。
  ///
  /// Android 11 起，删除相册里其它 App 创建的照片必须走系统确认
  /// （「要允许云阁删除这张照片吗？」），这是系统强制、绕不过；
  /// 只有拿到该权限才能用 ContentResolver 直接删、全程静默。
  Future<void> _ensureSilentPermission() async {
    if (await MediaDeleteBridge.hasAllFilesAccess()) return;
    if (await SpUtils.getBool('galleryDeletePermAsked')) return;
    if (!mounted) return;
    final go = await showAppConfirm(
      context: context,
      title: '开启静默删除',
      content: 'Android 11 起，删除相册照片会强制弹一次系统确认。'
          '开启「所有文件访问权限」后，云阁备份完就直接删掉，不再打扰。'
          '只需授权一次，之后永久生效。',
      cancelText: '暂不开启',
      confirmText: '去开启',
    );
    await SpUtils.setBool('galleryDeletePermAsked', true);
    if (!go || !mounted) return;
    await MediaDeleteBridge.openAllFilesAccess();
    await _waitResume();
  }

  /// 失败明细：失败项较多时 toast 会截断，用弹窗逐条列出
  void _showDeleteFailures(List<String> failures) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AppDialogCard(
        header: Text(
          '部分项目未完成',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: AppColors.ink,
          ),
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 260),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final f in failures.take(12))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      '· $f',
                      style: TextStyle(
                          fontSize: 13, height: 1.45, color: AppColors.ink2),
                    ),
                  ),
                if (failures.length > 12)
                  Text(
                    '……另有 ${failures.length - 12} 项',
                    style: TextStyle(fontSize: 12.5, color: AppColors.ink3),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          AppDialogButton(
            label: '知道了',
            primary: true,
            onPressed: () => Navigator.pop(ctx),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    // 嵌入模式（底部「相册」Tab）：返回键交给 AppBack，见 _handleBack
    if (widget.embedded) return _buildScaffold();
    // 独立打开的相册页（上传选图）是一层路由：返回先退出多选，再关闭页面。
    // canPop 固定 false（选中状态不再触发本页重建，用它可以判断实时状态）
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_selectionMode) {
          _exitSelection();
        } else {
          Navigator.pop(context);
        }
      },
      child: _buildScaffold(),
    );
  }

  Widget _buildScaffold() {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        // 底色交给 flexibleSpace 里的顶栏皮肤（支持顶栏图 / 透明度 / 模糊）
        backgroundColor: Colors.transparent,
        flexibleSpace: const HeaderSkinLayer(),
        elevation: 0,
        // 多选相关的文案 / 按钮都监听 _selTick：勾选、划选不再整页重建
        title: ValueListenableBuilder<int>(
          valueListenable: _selTick,
          builder: (context, _, __) => Text(
            _selectionMode
                ? '已选 ${_selected.length} 项'
                : (widget.pickMode
                    ? '选择一张图片'
                    : (widget.embedded ? '本机相册' : '本机媒体')),
            style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w500,
                color: AppColors.ink),
          ),
        ),
        leading: ValueListenableBuilder<int>(
          valueListenable: _selTick,
          builder: (context, _, __) {
            if (_selectionMode) {
              return IconButton(
                tooltip: '取消选择',
                icon: const Icon(Icons.close, size: 20),
                color: AppColors.ink,
                onPressed: _exitSelection,
              );
            }
            if (widget.embedded) return const SizedBox.shrink();
            return IconButton(
              icon: const Icon(Icons.close, size: 20),
              color: AppColors.ink,
              onPressed: () => Navigator.pop(context),
            );
          },
        ),
        actions: [
          ValueListenableBuilder<int>(
            valueListenable: _selTick,
            builder: (context, _, __) {
              // 多选时把这两个按钮收起来，给标题让位
              if (_selectionMode) return const SizedBox.shrink();
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 缩略图大小：像小米相册那样可以把格子调大调小
                  IconButton(
                    tooltip: '缩略图大小',
                    icon: Icon(Icons.grid_view_rounded,
                        size: 20, color: AppColors.ink2),
                    onPressed: _showThumbSizeSheet,
                  ),
                  if (widget.embedded)
                    IconButton(
                      tooltip: '刷新',
                      icon: Icon(Icons.refresh,
                          size: 20, color: AppColors.ink2),
                      onPressed: _reload,
                    ),
                ],
              );
            },
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(44),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                height: 44,
                child: Row(
                  children: [
                    // 挑图模式只列图片（背景图不能是视频 / 音频）
                    if (!widget.pickMode) ...[
                      _typeChip('图片', RequestType.image),
                      _typeChip('视频', RequestType.video),
                      _typeChip('音频', RequestType.audio),
                    ],
                    const Spacer(),
                    Padding(
                      padding: const EdgeInsets.only(right: pagePad),
                      child: ValueListenableBuilder<int>(
                        valueListenable: _selTick,
                        builder: (context, _, __) => Text(
                          _selectionMode
                              ? '已选 ${_selected.length} 项 · 划动连选'
                              : '按住后划动可连选',
                          style: TextStyle(
                              fontSize: 11, color: AppColors.ink3),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      body: _needPermission ? _buildPermissionHint() : _buildGrid(),
      // 多选操作条：勾选变化只重建这一条，不动整页
      bottomNavigationBar: ValueListenableBuilder<int>(
        valueListenable: _selTick,
        builder: (context, _, __) => _selected.isEmpty
            ? const SizedBox.shrink()
            : _buildActionBar(),
      ),
    );
  }

  /// 多选操作条：左侧已选数量，右侧分享 / 打开 / 删除 / 上传
  Widget _buildActionBar() {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.line)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(pagePad, 6, pagePad, 6),
          child: Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: AppColors.primarySoft,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '已选 ${_selected.length}',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.primary,
                  ),
                ),
              ),
              const Spacer(),
              // 挑图模式不提供分享 / 打开 / 删除，避免把相册里的照片误删
              if (!widget.pickMode)
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _barAction(Icons.cloud_upload_rounded, '移到云端',
                            _deleting ? null : _uploadToFolderAndDelete),
                        _barAction(Icons.ios_share_rounded, '分享',
                            _deleting ? null : _shareSelected),
                        _barAction(Icons.open_in_new_rounded, '打开',
                            _deleting ? null : _openWithSelected),
                        _barAction(Icons.delete_outline_rounded, '删除',
                            _deleting ? null : _deleteSelected,
                            danger: true),
                      ],
                    ),
                  ),
                ),
              const SizedBox(width: 4),
              FilledButton(
                onPressed: _deleting ? null : _confirm,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 38),
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  visualDensity: VisualDensity.compact,
                  shape: const StadiumBorder(),
                ),
                child: Text(widget.pickMode ? '用这张' : '上传'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 操作条上的图标 + 文字小按钮（比纯文字更好点、也更像系统相册）
  Widget _barAction(
    IconData icon,
    String label,
    VoidCallback? onTap, {
    bool danger = false,
  }) {
    final c = onTap == null
        ? AppColors.ink3
        : (danger ? AppColors.danger : AppColors.ink2);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 20, color: c),
            const SizedBox(height: 2),
            Text(label,
                style: TextStyle(fontSize: 10, height: 1.1, color: c)),
          ],
        ),
      ),
    );
  }

  /// 退出多选
  void _exitSelection() {
    if (!_selectionMode) return;
    _selected.clear();
    _selectedIds.clear();
    _notifySel();
  }

  Widget _typeChip(String label, RequestType type) {
    final active = _type == type;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      child: GestureDetector(
        onTap: () => _switchType(type),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          decoration: BoxDecoration(
            color: active ? AppColors.primarySoft : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: active ? FontWeight.w600 : FontWeight.w400,
              color: active ? AppColors.primary : AppColors.ink2,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPermissionHint() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.photo_library_outlined,
                size: 44, color: AppColors.ink3),
            const SizedBox(height: 12),
            Text('需要相册 / 媒体访问权限才能浏览本机文件',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13.5, color: AppColors.ink2)),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () async {
                await PhotoManager.openSetting();
                await _init();
              },
              child: const Text('去授权'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGrid() {
    if (_type == RequestType.audio) return _buildAudioList();
    if (_assets.isEmpty && _loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_assets.isEmpty) {
      final label = _type == RequestType.image ? '图片' : '视频';
      return _buildEmpty(
        title: _limited ? '只允许访问了部分$label' : '本机没有找到$label',
        hint: _limited
            ? '系统当前只给「选中的照片和视频」权限，视频可能不在其中'
            : '如果相册里确实有$label，点下面的「重新扫描」再试一次',
        actionLabel: _limited ? '选择更多' : '重新扫描',
        onAction: () async {
          if (_limited) {
            await PhotoManager.presentLimited();
            await _init();
          } else {
            await _reload();
          }
        },
      );
    }
    // 手势分工交给 Flutter 的手势竞技场，而不是自己算阈值：
    //
    //   · 横向拖动 → HorizontalDrag 先达到 slop 胜出，列表的竖向拖动
    //     被直接判负 → 页面一像素都不动，拖着就是连续刷选；
    //   · 竖向滑动 → VerticalDrag 胜出，HorizontalDrag 出局 → 正常滚动，不会误选；
    //   · 按住不动 180ms → 长按胜出，进入多选并可直接继续拖着划。
    //
    // 三个识别器互斥，谁赢谁独占这次手势，所以不存在「想选却把页面划走」。
    // 横向拖动只在多选状态下参与竞技，普通模式下横向划不会截走任何手势。
    //
    // 布局：按日期分组，一组 = 一行小标题 + 一个不可独立滚动的小网格。
    // 高度由 [_groupHeight] 算好后写死给网格，命中测试用同一份算法反推，
    // 所以两边几何永远一致（不再给分组挂 GlobalKey 去量 RenderBox）。
    _ensureGroups();
    return RawGestureDetector(
      gestures: <Type, GestureRecognizerFactory>{
        LongPressGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
          () => LongPressGestureRecognizer(
            duration: const Duration(milliseconds: 180),
            debugOwner: this,
          ),
          (r) {
            r.onLongPressStart = _onGridLongPressStart;
            r.onLongPressMoveUpdate = _onGridLongPressMove;
            r.onLongPressEnd = (_) => _onGridLongPressEnd();
            r.onLongPressCancel = _onGridLongPressCancel;
          },
        ),
        // 始终注册：如果只在多选时才注册，一旦「划到全部取消」导致退出多选，
        // 正在追踪这根手指的识别器会被当场注销（dispose 时指针还没抬起）。
        // 进不进划选由 _onSweepDragStart 里的模式判断决定。
        HorizontalDragGestureRecognizer: GestureRecognizerFactoryWithHandlers<
            HorizontalDragGestureRecognizer>(
          () => HorizontalDragGestureRecognizer(debugOwner: this),
          (r) {
            // 从按下的那一点起算，起点格才对准手指按住的那张
            r.dragStartBehavior = DragStartBehavior.down;
            r.onStart = _onSweepDragStart;
            r.onUpdate = _onSweepDragUpdate;
            r.onEnd = (_) => _endSweep();
            r.onCancel = _endSweep;
          },
        ),
      },
      child: LayoutBuilder(
        builder: (context, box) {
          final extent = _cellExtent(box.maxWidth);
          final dpr = MediaQuery.maybeOf(context)?.devicePixelRatio ?? 3.0;
          _thumbPx = (extent * dpr).round().clamp(160, 480);
          return ListView.builder(
            key: _listKey,
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(bottom: 36),
            itemCount: _groups.length,
            // 分组数量通常只有几十个，多缓存一点，滚动更跟手
            cacheExtent: 900,
            itemBuilder: (context, gi) {
              final g = _groups[gi];
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(height: _headerH, child: _groupHeader(g)),
                  SizedBox(
                    // 高度写死：网格不必 shrinkWrap 逐帧测量，滚动更快，
                    // 也不会出现「网格量出来的高度和换算用的行高对不上」
                    height: _groupHeight(g.items.length, extent) - _headerH,
                    child: GridView.builder(
                      padding: const EdgeInsets.symmetric(
                          horizontal: _cellPad),
                      physics: const NeverScrollableScrollPhysics(),
                      gridDelegate:
                          SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: _cols,
                        mainAxisSpacing: _cellGap,
                        crossAxisSpacing: _cellGap,
                      ),
                      itemCount: g.items.length,
                      itemBuilder: (context, i) => _thumbCell(g.items[i]),
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }

  /// 分组小标题：日期 + 张数
  Widget _groupHeader(_MediaGroup g) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(pagePad, 10, pagePad, 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Flexible(
            child: Text(
              g.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.3,
                color: AppColors.ink,
              ),
            ),
          ),
          const SizedBox(width: 7),
          Padding(
            padding: const EdgeInsets.only(bottom: 1.5),
            child: Text(
              '${g.items.length}',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: AppColors.ink3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 把屏幕坐标换算成媒体下标，供连选用。
  ///
  /// 纯数学：视口内 y → 内容坐标 → 逐个分组减去「标题 + 行数×行高」，
  /// 落在哪一组就在那组里算行列。不需要任何分组级的 RenderBox，
  /// 因此也不会再出现「key 冲突 → 整段不渲染 / 命中测试全空」。
  int? _hitIndex(Offset global) {
    final box = _listKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    final local = box.globalToLocal(global);
    if (local.dx < 0 || local.dx > box.size.width) return null;
    if (local.dy < 0 || local.dy > box.size.height) return null;

    _ensureGroups();
    final extent = _cellExtent(box.size.width);
    if (extent <= 0) return null;
    final step = extent + _cellGap;
    final contentY = local.dy + (_scroll.hasClients ? _scroll.offset : 0.0);

    var top = 0.0;
    var base = 0;
    for (final g in _groups) {
      final h = _groupHeight(g.items.length, extent);
      if (contentY < top + h) {
        final dy = contentY - (top + _headerH);
        if (dy < 0) return null; // 落在小标题上
        final row = (dy / step).floor();
        final col = ((local.dx - _cellPad) / step).floor();
        if (col < 0 || col >= _cols || row < 0) return null;
        final i = row * _cols + col;
        if (i >= g.items.length) return null;
        return base + i;
      }
      top += h;
      base += g.items.length;
    }
    return null;
  }


  /// 把一格设为选中 / 取消，返回是否真的发生了变化
  bool _setSelected(AssetEntity a, bool on) {
    if (on) {
      if (_selectedIds.contains(a.id)) return false;
      _selectedIds.add(a.id);
      _selected[a.id] = a;
      return true;
    }
    if (!_selectedIds.remove(a.id)) return false;
    _selected.remove(a.id);
    return true;
  }

  /// 开始一次划选。
  ///
  /// 方向由起点决定：起点未选中 → 本次全程「选中」；
  /// 起点已选中 → 本次全程「取消」。所以对已经选过的一片再划一遍就是取消。
  void _beginSweep(int index) {
    if (_deleting || index < 0 || index >= _assets.length) return;
    final a = _assets[index];
    _swipeOn = !_selectedIds.contains(a.id);
    _swipeLast = index;
    _swiping = true;
    final changed = _setSelected(a, _swipeOn ?? true);
    _notifySel();
    if (changed) _hapticTick();
    _startEdgeScroll();
  }

  void _updateSweep(Offset global) {
    if (!_swiping) return;
    _lastSwipeGlobal = global;
    final i = _hitIndex(global);
    if (i != null) _applySweepTo(i);
  }

  /// 从上一个经过的格子到 [index] 之间，沿直线逐格设置（按当前方向选中 / 取消）。
  ///
  /// 用行列插值而不是简单下标区间：竖向划动时只走那一列，斜着划就是一条斜线，
  /// 不会把中间整行的照片一起带进来。手指划得快（move 事件稀疏）也照样补满。
  void _applySweepTo(int index) {
    final last = _swipeLast;
    if (last == index) return;
    final on = _swipeOn ?? true;
    final cells = <int>{};
    // 分组之后行列坐标只在「同一分组」里连续：跨组时行号从 0 重新开始，
    // 用扁平下标插值会把一整段乱选进来，所以跨组只补当前这一格。
    final range = _groupRangeOf(index);
    final start = range.$1;
    final len = range.$2;
    final sameGroup =
        last != null && len > 0 && last >= start && last < start + len;
    if (last == null || !sameGroup) {
      cells.add(index);
    } else {
      final l0 = last - start, l1 = index - start;
      final r0 = l0 ~/ _cols, c0 = l0 % _cols;
      final r1 = l1 ~/ _cols, c1 = l1 % _cols;
      final dr = r1 - r0, dc = c1 - c0;
      final steps = math.max(dr.abs(), dc.abs());
      if (steps == 0) {
        cells.add(index);
      } else {
        for (var s = 0; s <= steps; s++) {
          final r = r0 + (dr * s / steps).round();
          final c = c0 + (dc * s / steps).round();
          final i = r * _cols + c;
          if (i >= 0 && i < len) cells.add(start + i);
        }
      }
    }
    var changed = false;
    for (final i in cells) {
      if (i >= 0 && i < _assets.length && _setSelected(_assets[i], on)) {
        changed = true;
      }
    }
    _swipeLast = index;
    // 只在真的变了才通知；同一格反复划过不要白白刷一遍格子
    if (changed) {
      _notifySel();
      _hapticTick();
    }
  }

  /// 震动反馈限流：连续刷选时最多每 60ms 震一次，否则低端机上逐格发平台调用会卡
  void _hapticTick() {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastHapticMs < 60) return;
    _lastHapticMs = now;
    HapticFeedback.selectionClick();
  }

  void _endSweep() {
    _autoScrollTimer?.cancel();
    _autoScrollTimer = null;
    _lastSwipeGlobal = null;
    _swipeLast = null;
    _swipeOn = null;
    _sweepByLongPress = false;
    // _swiping 只被逻辑读取，不参与绘制，不需要触发重建
    _swiping = false;
  }

  // ---------------------------------------------------------------------------
  // 多选状态下的「按下即划」
  //
  // 不自己算位移阈值，而是让 HorizontalDrag 识别器和 GridView 的竖向拖动
  // 在竞技场里正面对局：
  //   · 横向先达到 slop（kTouchSlop）→ 它赢，竖向拖动被判定为负，页面完全不动；
  //   · 竖向先达到 slop → 它输，GridView 正常滚动，一次都不会误选。
  // 谁赢谁独占整次手势，所以不会出现中途被抢走的情况。
  // ---------------------------------------------------------------------------

  void _onSweepDragStart(DragStartDetails d) {
    if (_deleting) return;
    // 普通模式下横向划不进入划选：要进多选仍然靠长按（否则手指一碰就多选，
    // 列表也没法正常上下滑）。
    if (!_selectionMode) return;
    final i = _hitIndex(d.globalPosition);
    if (i == null) return;
    _lastSwipeGlobal = d.globalPosition;
    _sweepByLongPress = false;
    _beginSweep(i);
  }

  void _onSweepDragUpdate(DragUpdateDetails d) {
    if (!_swiping) return;
    _updateSweep(d.globalPosition);
  }

  /// 网格上长按（180ms）：普通模式下进入多选，多选模式下直接开始刷选。
  ///
  /// 长按一旦成功，长按识别器就赢得手势竞技场、滚动的 Drag 识别器被拒，
  /// 于是接下来手指怎么拖都是在画选，页面不会跟着动。
  void _onGridLongPressStart(LongPressStartDetails d) {
    if (_deleting) return;
    final i = _hitIndex(d.globalPosition);
    if (i == null) return;
    _lastSwipeGlobal = d.globalPosition;
    _sweepByLongPress = true;
    _beginSweep(i);
  }

  void _onGridLongPressMove(LongPressMoveUpdateDetails d) {
    if (!_swiping) return;
    _updateSweep(d.globalPosition);
  }

  /// 长按抬手。只有长按自己起步的划选才在这里收尾。
  void _onGridLongPressEnd() {
    if (_sweepByLongPress) _endSweep();
  }

  /// 长按被拒（手指一移动超过 slop，长按就判定失败）。
  ///
  /// 这里千万不能无条件 `_endSweep()`：横向拖动起步的划选此刻正在正常进行，
  /// 被它清掉就会变成「划一下只选中第一张」——那正是之前几版失败的原因。
  void _onGridLongPressCancel() {
    if (_sweepByLongPress) _endSweep();
  }

  /// 划选时手指停在上下边缘就自动滚动，一屏选不完也能继续划。
  /// 越靠近边缘滚得越快，手感比固定速度跟手。
  void _startEdgeScroll() {
    _autoScrollTimer ??= Timer.periodic(const Duration(milliseconds: 40), (_) {
      if (!_swiping || !_scroll.hasClients) return;
      final g = _lastSwipeGlobal;
      final box = _listKey.currentContext?.findRenderObject() as RenderBox?;
      if (g == null || box == null || !box.hasSize) return;
      final local = box.globalToLocal(g);
      final h = box.size.height;
      const edge = 90.0;
      double delta = 0;
      if (local.dy < edge) {
        // 顶部：越往上越快，最快 22px / 帧
        final k = ((edge - local.dy) / edge).clamp(0.0, 1.0);
        delta = -(4 + k * 18);
      } else if (local.dy > h - edge) {
        final k = ((local.dy - (h - edge)) / edge).clamp(0.0, 1.0);
        delta = 4 + k * 18;
      }
      if (delta == 0) return;
      final next = (_scroll.offset + delta)
          .clamp(0.0, _scroll.position.maxScrollExtent);
      if (next == _scroll.offset) return;
      _scroll.jumpTo(next);
      final i = _hitIndex(g);
      if (i != null) _applySweepTo(i);
    });
  }

  /// 空态：给出原因 + 一个可点的动作，避免用户以为「应用坏了」
  Widget _buildEmpty({
    required String title,
    required String hint,
    required String actionLabel,
    required Future<void> Function() onAction,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.photo_outlined, size: 40, color: AppColors.ink3),
            const SizedBox(height: 12),
            Text(title,
                style: TextStyle(fontSize: 14, color: AppColors.ink2)),
            const SizedBox(height: 6),
            Text(hint,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: AppColors.ink3)),
            const SizedBox(height: 14),
            OutlinedButton(onPressed: onAction, child: Text(actionLabel)),
          ],
        ),
      ),
    );
  }

  Widget _thumbCell(AssetEntity a) {
    return RepaintBoundary(
      // 按素材 id 给 key：滚动、删除、翻页后元素不会「错位复用」，
      // 缩略图状态永远跟着自己的那张照片走（以前会串图 / 空白）
      key: ValueKey<String>(a.id),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // 点缩略图主体一律是放大看大图（多选模式下也是）；
        // 多选模式下要「选中 / 取消」，请点右上角那个小圆圈。
        onTap: () {
          if (_swiping) return;
          // 挑图模式：点哪张就直接用哪张，不必先进多选再点按钮
          if (widget.pickMode) {
            _pickAndReturn(a);
            return;
          }
          _openViewer(a);
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 缩略图 → 大图的放大动画：两边用同一个 tag，关闭时自动反向缩回去
            Hero(
              tag: 'local-media-${a.id}',
              transitionOnUserGestures: true,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(5),
                child: _AssetThumb(asset: a, sizePx: _thumbPx),
              ),
            ),
            if (a.type == AssetType.video)
              Positioned(
                right: 4,
                bottom: 4,
                child: _DurationBadge(seconds: a.duration),
              ),
            // 选中态只在这一层重建：划选时列表本身不重建，
            // 所以不会整屏闪，也不会重新排版
            ValueListenableBuilder<int>(
              valueListenable: _selTick,
              builder: (context, _, __) {
                final checked = _selectedIds.contains(a.id);
                final selecting = _selectionMode;
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    if (checked)
                      IgnorePointer(
                        child: Container(
                          decoration: BoxDecoration(
                            color: AppColors.primary.withValues(alpha: 0.20),
                            borderRadius: BorderRadius.circular(5),
                            border: Border.all(
                                color: AppColors.primary, width: 2),
                          ),
                        ),
                      ),
                    // 勾选圈只在多选模式出现，平时不挡缩略图。
                    // 圈本身只有 20px，手指很难点准，外面套 36px 透明热区。
                    if (selecting)
                      Positioned(
                        right: 0,
                        top: 0,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            if (_swiping) return;
                            _toggle(a);
                          },
                          child: SizedBox(
                            width: 36,
                            height: 36,
                            child: Align(
                              alignment: Alignment.topRight,
                              child: Padding(
                                padding: const EdgeInsets.all(4),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 140),
                                  width: 20,
                                  height: 20,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: checked
                                        ? AppColors.primary
                                        : Colors.black26,
                                    border: Border.all(
                                        color: Colors.white, width: 1.3),
                                  ),
                                  child: checked
                                      ? const Icon(Icons.check,
                                          size: 13, color: Colors.white)
                                      : null,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAudioList() {
    if (_assets.isEmpty && _loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_assets.isEmpty) {
      return _buildEmpty(
        title: '本机没有找到音频',
        hint: '如果手机里有音乐，点「重新扫描」，或去系统设置里确认已允许访问音乐和音频',
        actionLabel: '重新扫描',
        onAction: () async {
          await _ensurePermission(RequestType.audio);
          await _reload();
        },
      );
    }
    return ListView.separated(
      controller: _scroll,
      itemCount: _assets.length,
      separatorBuilder: (_, __) => Divider(height: 1, color: AppColors.line),
      itemBuilder: (context, i) {
        final a = _assets[i];
        final secs = a.duration;
        // 选中态监听 _selTick：音频列表不需要整页重建
        return ValueListenableBuilder<int>(
          valueListenable: _selTick,
          builder: (context, _, __) {
            final checked = _selectedIds.contains(a.id);
            return ListTile(
              leading: Icon(
                checked ? Icons.check_circle : Icons.music_note,
                color: checked ? AppColors.primary : AppColors.ink3,
              ),
              title: Text(
                a.title ?? '未知音频',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 14),
              ),
              subtitle: Text(
                secs > 0
                    ? '${(secs ~/ 60)}:${(secs % 60).toString().padLeft(2, '0')}'
                    : '',
                style: TextStyle(fontSize: 11.5, color: AppColors.ink3),
              ),
              onTap: () => _toggle(a),
            );
          },
        );
      },
    );
  }
}

/// 「备份并删除」进度弹窗：
/// 自己驱动 [backupAndDeleteLocal]，完成后 pop 出结果给调用页。
///
/// 放在弹窗里跑（而不是页面里）是为了：处理过程中页面不可交互、
/// 也不能被误关，进度与结果始终可见。
/// 「移到云端」进度弹窗：逐个上传到指定目录，成功后删掉手机里的原文件。
///
/// 跑完把结果按 [BackupDeleteOutcome] 交回页面，收尾复用删除流程那套逻辑
/// （复查 MediaStore、摘掉列表项、清缩略图缓存）。
class _MoveToCloudDialog extends StatefulWidget {
  final List<LocalDeleteItem> items;

  /// 目标云文件夹（FolderPicker 返回的 uri）
  final String dirUri;

  const _MoveToCloudDialog({required this.items, required this.dirUri});

  @override
  State<_MoveToCloudDialog> createState() => _MoveToCloudDialogState();
}

class _MoveToCloudDialogState extends State<_MoveToCloudDialog> {
  int _index = 0;
  String _name = '';
  double _ratio = 0;
  String _stage = '上传到云端';

  @override
  void initState() {
    super.initState();
    _run();
  }

  /// 目标目录 + 文件名 → 上传 URI（目录末尾的斜杠先去掉，避免出现双斜杠）
  String _uriOf(String name) {
    final base = widget.dirUri.replaceAll(RegExp(r'/+$'), '');
    return '$base/${Uri.encodeComponent(name)}';
  }

  Future<void> _run() async {
    final uploaded = <LocalDeleteItem>[];
    final failures = <String>[];
    var deletedIds = <String>[];

    try {
      for (var i = 0; i < widget.items.length; i++) {
        final it = widget.items[i];
        if (!mounted) return;
        setState(() {
          _index = i;
          _name = it.name;
          _ratio = 0;
        });
        UploadTaskModel? task;
        // UploadManager 的进度是节流通知，这里按 300ms 轮询任务快照
        final ticker = Timer.periodic(const Duration(milliseconds: 300), (_) {
          final t = task;
          if (t != null && mounted) setState(() => _ratio = t.progress);
        });
        try {
          final t = await UploadManager.instance.startUploadAndWait(
            name: it.name,
            uri: _uriOf(it.name),
            sourcePath: it.path,
            size: it.size,
            onStarted: (x) => task = x,
          );
          if (t.status == UploadStatus.finished) {
            uploaded.add(it);
          } else {
            failures.add('「${it.name}」上传未完成：${t.error ?? '未知原因'}');
          }
        } catch (e) {
          failures.add('「${it.name}」上传失败：${errorText(e, '未知错误')}');
        } finally {
          ticker.cancel();
        }
      }

      // 只有确实上传成功的项才删本地，失败项一律保留
      if (uploaded.isNotEmpty) {
        if (!mounted) return;
        setState(() {
          _stage = '删除手机里的原文件';
          _name = '';
          _ratio = 0;
        });
        final r =
            await deleteLocalAssets(uploaded.map((e) => e.asset).toList());
        deletedIds = r.deletedIds;
        if (r.keptIds.isNotEmpty) {
          final names = uploaded
              .where((e) => r.keptIds.contains(e.asset.id))
              .map((e) => e.name)
              .join('、');
          failures.add('$names：已上传，但手机端没能删掉');
        }
        if (r.error != null && r.keptIds.isEmpty && r.deletedIds.isEmpty) {
          failures.add('手机相册删除失败：${r.error}（文件已在云端）');
        }
      }
    } catch (e) {
      // 兜底：流程异常也要退出弹窗，不能把用户卡在进度界面
      failures.add('处理中断：${errorText(e, '未知错误')}');
    }

    if (!mounted) return;
    Navigator.of(context).pop(BackupDeleteOutcome(
      backedUp: uploaded.length,
      deletedLocal: deletedIds.length,
      deletedIds: deletedIds,
      failures: failures,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.items.length;
    final done = total == 0
        ? 0.0
        : ((_index + _ratio) / total).clamp(0.0, 1.0).toDouble();
    return PopScope(
      // 处理中禁止返回键关闭弹窗，避免流程被中断
      canPop: false,
      child: AppDialogCard(
        header: Text(
          '移到云端',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: AppColors.ink,
          ),
        ),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '$_stage · ${total == 0 ? 0 : (_index + 1).clamp(1, total)}/$total',
              style: TextStyle(fontSize: 13, color: AppColors.ink2),
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: done,
                minHeight: 6,
                backgroundColor: AppColors.line,
                color: AppColors.primary,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              _name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: AppColors.ink3),
            ),
            const SizedBox(height: 12),
            Text(
              '先把选中的文件上传到你挑的云端文件夹，确认上传成功后才删掉手机里的原件；'
              '上传失败的项不会删。',
              style: TextStyle(
                  fontSize: 12, height: 1.45, color: AppColors.ink3),
            ),
          ],
        ),
      ),
    );
  }
}

class _BackupDeleteDialog extends StatefulWidget {
  final List<LocalDeleteItem> items;

  const _BackupDeleteDialog({required this.items});

  @override
  State<_BackupDeleteDialog> createState() => _BackupDeleteDialogState();
}

class _BackupDeleteDialogState extends State<_BackupDeleteDialog> {
  int _index = 0;
  String _name = '';
  double _ratio = 0;
  String _stage = '准备云端备份目录';

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    BackupDeleteOutcome outcome;
    try {
      outcome = await backupAndDeleteLocal(
        widget.items,
        onStage: (s) {
          if (mounted) setState(() => _stage = s);
        },
        onProgress: (i, name, ratio) {
          if (!mounted) return;
          setState(() {
            _index = i;
            _name = name;
            _ratio = ratio;
          });
        },
      );
    } catch (e) {
      // 兜底：流程本身异常也要退出弹窗，不能把用户卡在这里
      outcome = BackupDeleteOutcome(
        backedUp: 0,
        deletedLocal: 0,
        deletedIds: const [],
        failures: ['处理中断：$e'],
      );
    }
    if (!mounted) return;
    Navigator.of(context).pop(outcome);
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.items.length;
    final done = total == 0
        ? 0.0
        : ((_index + _ratio) / total).clamp(0.0, 1.0).toDouble();
    return PopScope(
      // 处理中禁止返回键关闭弹窗，避免流程被中断
      canPop: false,
      child: AppDialogCard(
        header: Text(
          '备份并删除',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: AppColors.ink,
          ),
        ),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '$_stage · ${total == 0 ? 0 : (_index + 1).clamp(1, total)}/$total',
              style: TextStyle(fontSize: 13, color: AppColors.ink2),
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: done,
                minHeight: 6,
                backgroundColor: AppColors.line,
                color: AppColors.primary,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              _name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: AppColors.ink3),
            ),
            const SizedBox(height: 12),
            Text(
              '自动完成：先上传到云端「相册备份」并移入回收站，再从手机删除。'
              '中途失败不会删掉手机里的原件。',
              style: TextStyle(
                  fontSize: 12, height: 1.45, color: AppColors.ink3),
            ),
          ],
        ),
      ),
    );
  }
}

/// 一个日期分组：近一个月按天，更早的按月合并
class _MediaGroup {
  final String key;
  final String label;
  final List<AssetEntity> items;

  _MediaGroup({required this.key, required this.label, required this.items});
}

/// 视频格子右下角的时长角标（毫米:秒），比单个播放图标信息量大
class _DurationBadge extends StatelessWidget {
  final int seconds;

  const _DurationBadge({required this.seconds});

  @override
  Widget build(BuildContext context) {
    final label = seconds <= 0
        ? null
        : seconds >= 3600
            ? '${seconds ~/ 3600}:${((seconds % 3600) ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}'
            : '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.play_arrow_rounded, size: 13, color: Colors.white),
        if (label != null)
          Text(
            label,
            style: const TextStyle(
              fontSize: 9.5,
              color: Colors.white,
              fontWeight: FontWeight.w500,
              shadows: [
                Shadow(color: Colors.black38, blurRadius: 3),
              ],
            ),
          ),
      ],
    );
  }
}

/// 缩略图（异步加载，失败时重试一次，再不行回退到类型图标）
class _AssetThumb extends StatefulWidget {
  final AssetEntity asset;

  /// 请求的解码边长（像素）：格子越小请求越小，图库大时明显更省内存
  final int sizePx;

  const _AssetThumb({required this.asset, this.sizePx = 300});

  @override
  State<_AssetThumb> createState() => _AssetThumbState();
}

class _AssetThumbState extends State<_AssetThumb> {
  Uint8List? _data;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    // 来回滚动时格子会被销毁重建：先用缓存里的缩略图顶上，不闪灰块
    _data = LocalThumbCache.get(widget.asset.id);
    _load();
  }

  @override
  void didUpdateWidget(covariant _AssetThumb old) {
    super.didUpdateWidget(old);
    // 调了缩略图大小（4 列 → 2 列）后要按新尺寸重新取一张，
    // 否则放大看会发虚
    if ((widget.sizePx - old.sizePx).abs() > 80) {
      _failed = false;
      _load();
    }
  }

  Future<void> _load() async {
    final id = widget.asset.id;
    final px = widget.sizePx;
    // 缩略图偶发取不到（刚拍的新图、系统正在生成缩略图）：
    // 直接标失败会让格子一直是图标，所以再试一次
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final d = await widget.asset.thumbnailDataWithSize(
          ThumbnailSize(px, px),
          quality: 82,
        );
        if (!mounted) return;
        if (d != null && d.isNotEmpty) {
          LocalThumbCache.put(id, d);
          setState(() {
            _data = d;
            _failed = false;
          });
          return;
        }
      } catch (_) {
        // 忽略，走重试
      }
      if (!mounted) return;
      await Future<void>.delayed(const Duration(milliseconds: 60));
      if (!mounted) return;
    }
    if (mounted) setState(() => _failed = true);
  }

  @override
  Widget build(BuildContext context) {
    if (_data != null) {
      return Image.memory(
        _data!,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        filterQuality: FilterQuality.low,
        errorBuilder: (_, __, ___) => _placeholder(),
      );
    }
    return _placeholder();
  }

  Widget _placeholder() {
    // 背景图模式下 AppColors.line 太透，这里用固定的中性灰，格子始终看得见
    return Container(
      color: AppColors.canvasDark
          ? const Color(0xFF232833)
          : const Color(0xFFE7EAF0),
      alignment: Alignment.center,
      child: Icon(
        _failed ? Icons.broken_image_outlined : Icons.image_outlined,
        size: 18,
        color: AppColors.ink3,
      ),
    );
  }
}
