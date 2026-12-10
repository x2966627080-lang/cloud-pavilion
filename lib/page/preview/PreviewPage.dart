import 'dart:io' show Directory, File, Platform;
import 'dart:ui' show ImageFilter;
import 'dart:ui' as ui show ImageDescriptor, ImmutableBuffer, Size;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:cloudpavilion/config/AppText.dart';
import 'package:cloudpavilion/config/L10n.dart';
import 'package:flutter/services.dart';
import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/api/ShareApi.dart';
import 'package:cloudpavilion/config/AppTheme.dart';
import 'package:cloudpavilion/config/AppWidgets.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/page/preview/PdfDocumentView.dart';
import 'package:cloudpavilion/page/preview/PreviewGesture.dart';
import 'package:cloudpavilion/page/tools/ShareSheet.dart';
import 'package:cloudpavilion/util/DownloadManager.dart';
import 'package:cloudpavilion/util/ImageDiskCache.dart';
import 'package:cloudpavilion/util/LocalFileActions.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:cloudpavilion/util/SpUtils.dart';
import 'package:cloudpavilion/util/unlockDelete.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

/// 文件在线预览页（图片 / 视频 / 文本；音频由 AudioPlayerPage 处理）
/// 支持：同目录左右滑动切换、图片沉浸式单击收起/恢复控制栏、底部快捷操作栏
class PreviewPage extends StatefulWidget {
  final String fileUri;
  final String fileName;

  /// 同目录可预览文件列表（为空则单文件预览，无滑动切换）
  final List<FileItemModel>? siblings;

  /// 当前文件在 siblings 中的位置
  final int initialIndex;

  const PreviewPage({
    super.key,
    required this.fileUri,
    required this.fileName,
    this.siblings,
    this.initialIndex = 0,
  });

  /// 打开预览页的专用路由。
  ///
  /// 不直接用 [MaterialPageRoute]：默认转场是「淡入 + 缩放」，动画期间
  /// 上下两层页面都不是完全不透明，铺在 Navigator 底下的自定义背景图
  /// 会从缝里透出来（看起来就是开图时背景闪一下）。这里先用查看器自己的
  /// 底色铺满整屏当垫底，再做淡入缩放，转场全程都不会露出底层背景。
  static Route<bool?> route({
    required String fileUri,
    required String fileName,
    List<FileItemModel>? siblings,
    int initialIndex = 0,
  }) {
    return PageRouteBuilder<bool?>(
      transitionDuration: const Duration(milliseconds: 220),
      reverseTransitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (_, __, ___) => PreviewPage(
        fileUri: fileUri,
        fileName: fileName,
        siblings: siblings,
        initialIndex: initialIndex,
      ),
      transitionsBuilder: (context, animation, secondary, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return ColoredBox(
          // 垫底：整个转场期间都是查看器底色，绝不漏出 App 背景图
          color: AppColors.solidBg,
          // 只做轻微缩放，不做淡入淡出：淡出会把下面那层重新透出来，
          // 恰恰就是「背景闪一下」的来源
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.97, end: 1).animate(curved),
            child: child,
          ),
        );
      },
    );
  }

  @override
  State<PreviewPage> createState() => _PreviewPageState();
}

class _PreviewPageState extends State<PreviewPage> {
  late List<FileItemModel> _items;
  late int _index;
  late PageController _pageController;
  VideoPlayerController? _videoController;
  final TextEditingController _editController = TextEditingController();
  final Map<String, Future<String>> _urls = {};
  bool _editing = false;
  bool _editLoading = false;
  bool _immersive = false;

  /// 「发送到其它 App」正在准备文件（下载原图到缓存），防重复点击
  bool _sendingFile = false;

  /// 当前图片是否处于放大状态。放大时禁用翻页手势，
  /// 把横向手势完整让给缩放 / 平移
  bool _zoomed = false;

  // ---------- 横向翻页手势（自己做，不用 PageView 的拖动） ----------
  //
  // 交给 PageView 自己拖动的问题是：它的识别阈值极低（几像素 + 速度），
  // 双指刚放上来的那一下、或者想放大时手指的轻微横向漂移，
  // 都会被它判成翻页，跟双指缩放抢操作。
  // 这里改成：PageView 完全不接收拖动，翻页只由「单指、明显横向、够长」
  // 的手势在抬手时触发。
  int _pointers = 0;
  double _dx = 0;
  double _dy = 0;
  bool _multiTouch = false;

  /// 视频全屏播放中（横屏 + 隐藏顶栏 / 操作栏）
  bool _videoFullscreen = false;

  /// 全屏时视频控件的显隐
  bool _fsControls = true;

  /// 每张图片各自的缩放状态：放大后翻页需要把离开的那张复位
  final Map<String, GlobalKey<_ZoomableImageViewState>> _zoomKeys = {};

  /// 视频控制条拖拽中的临时进度（毫秒），松手后 seek 并清空
  double? _dragValue;

  /// 视频音量静音切换前记住的原音量
  double _lastVolume = 1.0;

  /// 是否有修改（重命名 / 删除），返回列表时通知刷新
  bool _changed = false;

  /// 文本阅读设置（字号 / 行距）
  double _fontSize = 16;
  double _lineHeight = 1.7;

  static const _imageExts = ['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp'];
  static const _videoExts = ['mp4', 'webm', 'mkv', 'avi', 'mov', '3gp'];
  static const _textExts = [
    'md', 'json', 'js', 'css', 'html', 'xml', 'yaml', 'yml',
    'log', 'csv', 'conf', 'ini', 'sh', 'java', 'py', 'go', 'c', 'cpp',
    'h', 'dart', 'ts', 'php', 'rb',
  ];

  FileItemModel get _current => _items[_index];
  String get _ext => _current.name.split('.').last.toLowerCase();
  bool get _isImage => _imageExts.contains(_ext);
  bool get _isVideo => _videoExts.contains(_ext);
  bool get _isPdf => _ext == 'pdf';
  bool get _hasSiblings => _items.length > 1;

  /// 获取文件预览地址（带缓存）
  Future<String> _urlOf(String path) =>
      _urls.putIfAbsent(path, () => FileApi.getDownloadUrl(path, download: false));

  // ---------- 相邻图片预取 ----------
  //
  // 左右滑动看下一张时，如果每次都从「取直链 → 下载原图」开始，必然卡一下。
  // 提前把邻居的缩略图垫上（便宜，列表页多半已有），原图只预取下一张
  // 且限定 WiFi，避免移动网络下偷偷跑掉几 MB。

  /// 预取当前页左右两侧的图片
  void _prefetchAround(int index) {
    for (final d in const [-1, 1]) {
      final i = index + d;
      if (i < 0 || i >= _items.length) continue;
      final item = _items[i];
      final ext = item.name.split('.').last.toLowerCase();
      if (!_imageExts.contains(ext)) continue;
      // 缩略图：直接垫上，翻过去立刻有内容
      final thumbKey = 'thumb:${item.path}';
      FileApi.getThumbnailUrl(item.path).then((u) async {
        if (u == null || u.isEmpty) return;
        if (await ImageDiskCache.get(u, key: thumbKey) != null) return;
        await ImageDiskCache.fetch(u, key: thumbKey);
      }).catchError((_) {});
      // 原图：只预取紧接着的下一张
      if (d == 1 && item.size <= 20 * 1024 * 1024) _prefetchFull(item);
    }
  }

  static bool? _wifiCache;
  static DateTime _wifiCheckedAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// 当前是否 WiFi（60 秒内复用上次结果，避免每翻一页问一次系统）
  Future<bool> _onWifi() async {
    final now = DateTime.now();
    if (_wifiCache != null &&
        now.difference(_wifiCheckedAt) < const Duration(seconds: 60)) {
      return _wifiCache!;
    }
    try {
      final r = await Connectivity().checkConnectivity();
      _wifiCache = r.contains(ConnectivityResult.wifi) ||
          r.contains(ConnectivityResult.ethernet);
    } catch (_) {
      _wifiCache = false;
    }
    _wifiCheckedAt = now;
    return _wifiCache!;
  }

  Future<void> _prefetchFull(FileItemModel item) async {
    try {
      if (!await _onWifi()) return;
      final url = await _urlOf(item.path);
      final key = 'preview:${item.path}:${item.size}';
      if (await ImageDiskCache.get(url, key: key) != null) return;
      await ImageDiskCache.fetch(url, key: key);
    } catch (_) {}
  }

  @override
  void initState() {
    super.initState();
    if (widget.siblings != null && widget.siblings!.isNotEmpty) {
      _items = List.of(widget.siblings!);
      _index = widget.initialIndex.clamp(0, _items.length - 1);
    } else {
      _items = [
        FileItemModel(
            type: 0, id: '', name: widget.fileName, size: 0, path: widget.fileUri)
      ];
      _index = 0;
    }
    _pageController = PageController(initialPage: _index);
    _setupVideo();
    // 首屏先把邻居的缩略图 / 下一张原图埋上，滑过去就是秒开
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _prefetchAround(_index));
  }

  @override
  void dispose() {
    // 全屏状态下直接离开页面（如被系统销毁）时把方向 / 系统栏还原
    if (_videoFullscreen) _restoreSystemUi();
    _videoController?.dispose();
    _editController.dispose();
    _pageController.dispose();
    super.dispose();
  }

  /// 图片缩放状态变化回调：仅当前图片生效，放大时锁定翻页
  void _onImageZoomChanged(String path, bool zoomed) {
    if (path != _current.path || zoomed == _zoomed) return;
    setState(() => _zoomed = zoomed);
  }

  void _onPagePointerDown(PointerDownEvent e) {
    _pointers++;
    if (_pointers == 1) {
      _dx = 0;
      _dy = 0;
      _multiTouch = false;
    } else {
      _multiTouch = true;
    }
  }

  void _onPagePointerMove(PointerMoveEvent e) {
    if (_pointers != 1 || _multiTouch) return;
    _dx += e.delta.dx;
    _dy += e.delta.dy;
  }

  void _onPagePointerDone(PointerEvent e) {
    if (_pointers > 0) _pointers--;
    if (_pointers > 0) return;
    final dx = _dx;
    final dy = _dy;
    _dx = 0;
    _dy = 0;
    // 判定放在 PreviewSwipe 里（纯函数，有单元测试盯着）：
    // 多指出现过、图片处于放大状态、位移不够长或不够横 —— 都不翻页
    final dir = PreviewSwipe.turnDirection(
      dx: dx,
      dy: dy,
      width: context.size?.width ?? 0,
      multiTouch: _multiTouch,
      zoomed: _zoomed,
    );
    if (dir != null) _pageBySwipe(dir);
  }

  /// 翻到上 / 下一张（手势翻页与放大后拖到边缘翻页共用）
  void _pageBySwipe(int delta) {
    final target = _index + delta;
    if (target < 0 || target >= _items.length) return;
    _pageController.animateToPage(
      target,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  /// 把某张图片的缩放矩阵复位到 1x
  void _resetZoom(String path) => _zoomKeys[path]?.currentState?.resetZoom();

  /// 为当前文件初始化视频播放器（切换文件时重建）
  void _setupVideo() {
    _videoController?.dispose();
    _videoController = null;
    _dragValue = null;
    if (!_isVideo) return;
    _urlOf(_current.path).then((url) {
      if (!mounted) return;
      _videoController = VideoPlayerController.networkUrl(Uri.parse(url));
      _videoController!.initialize().then((_) {
        if (!mounted) return;
        setState(() {});
        _videoController!.play();
      }).catchError((_) {});
    });
  }

  /// 沉浸模式：仅收起 / 恢复应用内顶栏 + 操作栏（系统状态栏保持可见）
  void _setImmersive(bool value) {
    setState(() => _immersive = value);
  }

  /// 退出文本编辑
  void _exitEdit() {
    setState(() => _editing = false);
  }

  /// 进入文本编辑模式（隐藏顶部栏，底部保留取消 / 保存）
  Future<void> _startEdit() async {
    setState(() {
      _editing = true;
      _editLoading = true;
    });
    try {
      final url = await _urlOf(_current.path);
      final r = await Dio()
          .get(url, options: Options(responseType: ResponseType.plain));
      _editController.text = r.data?.toString() ?? '';
    } catch (_) {
      _editController.text = '';
    } finally {
      if (mounted) setState(() => _editLoading = false);
    }
  }

  Future<void> _saveEdit() async {
    try {
      await FileApi.updateFileContent(_current.path, _editController.text);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(appSnack('已保存'));
      _exitEdit();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('保存失败：$e'));
    }
  }

  /// 下载当前文件
  Future<void> _downloadCurrent() async {
    try {
      final url = await FileApi.getDownloadUrl(_current.path);
      DownloadManager.instance.startDownload(_current.name, url, sourceUri: _current.path);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('开始下载 ${_current.name}'));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('下载失败：$e'));
    }
  }

  /// 分享当前文件（完整配置弹窗）
  Future<void> _shareCurrent() async {
    final share = await showShareDialog(context, _current.name);
    if (share == null || !mounted) return;
    try {
      final siteUrl = await SpUtils.getString('CurrentBaseUrl');
      final path = await ShareApi.createShare(
        _current.path,
        isPrivate: share.password.isNotEmpty,
        expireSeconds: share.expireSeconds,
        password: share.password.isEmpty ? null : share.password,
        remainDownloads: share.remainDownloads,
      );
      final fullUrl = ShareApi.buildFullUrl(siteUrl, path);
      await Clipboard.setData(ClipboardData(text: fullUrl));
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('分享链接已复制：$fullUrl'));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('创建分享失败：$e'));
    }
  }

  /// 把当前图片发送到别的 App（微信 / QQ / 百度网盘……）走系统分享面板。
  ///
  /// 预览用的 [Image.network] 只在内存里解码，磁盘上没有文件，所以先把原图
  /// 下到缓存目录再交给系统；同一张图（URI + 大小一致）会复用缓存，
  /// 反复发送不会重复下载。
  Future<void> _sendCurrentToApp() async {
    if (_sendingFile) return;
    setState(() => _sendingFile = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      // 发送的是「当前这张」，下载期间用户可能已翻页，这里先记住
      final item = _current;
      final file = await _localCopyOf(item);
      if (!mounted) return;
      final err = await LocalFileActions.share(path: file.path, name: item.name);
      if (!mounted) return;
      if (err != null) {
        messenger.showSnackBar(appSnack('${L10n.t('发送失败')}：$err'));
      }
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(appSnack('${L10n.t('发送失败')}：$e'));
    } finally {
      if (mounted) setState(() => _sendingFile = false);
    }
  }

  /// 取文件的本地副本（放在应用缓存目录，已在 FileProvider 白名单内）
  Future<File> _localCopyOf(FileItemModel item) async {
    final root = await getTemporaryDirectory();
    final dir = Directory('${root.path}${Platform.pathSeparator}share_cache');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final safeName = item.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final target = File(
        '${dir.path}${Platform.pathSeparator}${_cacheKey(item.path)}_$safeName');
    // 已有同大小缓存直接复用；大小对不上（服务端换过文件）就重下
    if (target.existsSync()) {
      final len = target.lengthSync();
      if (item.size > 0 ? len == item.size : len > 0) return target;
    }
    final url = await FileApi.getDownloadUrl(item.path);
    await Dio().download(
      url,
      target.path,
      options: Options(receiveTimeout: const Duration(minutes: 5)),
    );
    return target;
  }

  /// 缓存文件名用的稳定短哈希（FNV-1a，跨进程一致）
  String _cacheKey(String path) {
    var h = 0x811c9dc5;
    for (final code in path.codeUnits) {
      h ^= code;
      h = (h * 0x01000193) & 0xffffffff;
    }
    return h.toRadixString(16);
  }

  /// 删除当前文件（进回收站，返回列表）
  Future<void> _deleteCurrent() async {
    final confirmed = await showAppConfirm(
      context: context,
      title: '删除',
      content: '确定将「${_current.name}」移入回收站吗？',
      danger: true,
    );
    if (!confirmed || !mounted) return;
    try {
      final ok = await deleteWithUnlock(context, [_current.path]);
      if (!ok || !mounted) return;
      // 返回列表并通知刷新
      _changed = true;
      Navigator.pop(context, _changed);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('删除失败：$e'));
    }
  }

  /// 视频播放 / 暂停
  void _togglePlay() {
    final c = _videoController;
    if (c == null || !c.value.isInitialized) return;
    setState(() {
      c.value.isPlaying ? c.pause() : c.play();
    });
  }

  /// 阅读设置弹窗：字号 / 行距
  void _showReaderSettings() {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(pagePad),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 6),
                const SheetHandle(),
                const SizedBox(height: 16),
                Text('字号',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.ink3)),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 10,
                  children: [
                    for (final s in const [14.0, 16.0, 18.0, 20.0])
                      ChoiceChip(
                        label: Text('${s.round()}'),
                        selected: _fontSize == s,
                        showCheckmark: false,
                        selectedColor: AppColors.primarySoft,
                        labelStyle: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: _fontSize == s
                              ? AppColors.primary
                              : AppColors.ink2,
                        ),
                        onSelected: (_) {
                          setSheet(() {});
                          setState(() => _fontSize = s);
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                Text('行距',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.ink3)),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 10,
                  children: [
                    for (final h in const [1.4, 1.7, 2.0])
                      ChoiceChip(
                        label: Text(
                            h == 1.4 ? '紧凑' : (h == 1.7 ? '标准' : '宽松')),
                        selected: _lineHeight == h,
                        showCheckmark: false,
                        selectedColor: AppColors.primarySoft,
                        labelStyle: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: _lineHeight == h
                              ? AppColors.primary
                              : AppColors.ink2,
                        ),
                        onSelected: (_) {
                          setSheet(() {});
                          setState(() => _lineHeight = h);
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 更多弹窗：重命名 / 详情
  void _showMore() {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(pagePad),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 6),
              const SheetHandle(),
              const SizedBox(height: 16),
              ListTile(
                leading: Icon(Icons.drive_file_rename_outline,
                    color: AppColors.primary),
                title: const Text('重命名'),
                onTap: () {
                  Navigator.pop(ctx);
                  _renameCurrent();
                },
              ),
              ListTile(
                leading: Icon(Icons.info_outline, color: AppColors.ink3),
                title: const Text('详情'),
                onTap: () {
                  Navigator.pop(ctx);
                  showFileDetailSheet(context, _current.path, _current.name);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 重命名当前文件
  Future<void> _renameCurrent() async {
    final name = await _promptRename();
    if (name == null || name.isEmpty || name == _current.name) return;
    try {
      await FileApi.renameFile(_current.path, name);
      if (!mounted) return;
      final old = _current;
      final slash = old.path.lastIndexOf('/');
      final newPath =
          slash <= 0 ? name : '${old.path.substring(0, slash)}/$name';
      setState(() {
        _items[_index] = FileItemModel(
          type: old.type,
          id: old.id,
          name: name,
          size: old.size,
          path: newPath,
          createdAt: old.createdAt,
          updatedAt: old.updatedAt,
          metadata: old.metadata,
        );
        _changed = true;
      });
      ScaffoldMessenger.of(context).showSnackBar(appSnack('已重命名'));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('重命名失败：$e'));
    }
  }

  /// 重命名输入弹窗
  Future<String?> _promptRename() {
    return showAppInput(
      context: context,
      title: '重命名',
      label: '新名称',
      hint: '输入新名称',
      initial: _current.name,
    );
  }

  @override
  Widget build(BuildContext context) {
    // 订阅主题：深浅色切换时重建预览页配色
    Theme.of(context);
    // 全屏视频：独立渲染，顶栏 / 操作栏整体撤出
    if (_videoFullscreen && _isVideo) return _buildFullscreenVideo();
    // 顶栏 / 操作栏作为浮层叠加在内容之上（沉浸时滑出），
    // 内容区始终占满屏幕，避免收起控制栏时图片发生位移
    return Scaffold(
      // 不透明底：开着自定义背景图时 AppColors.bg 是透明的，
      // 图片解码完成前的那几帧会露出底层背景图（= 背景闪一下）
      backgroundColor: AppColors.solidBg,
      body: Stack(
        children: [
          Positioned.fill(
            child: _editing
                ? _buildTextEditor()
                : (_hasSiblings
                    // 拖动交给自己的手势判定（阈值大、必须单指），
                    // PageView 只负责「切到第几页」的动画
                    ? Listener(
                        onPointerDown: _onPagePointerDown,
                        onPointerMove: _onPagePointerMove,
                        onPointerUp: _onPagePointerDone,
                        onPointerCancel: _onPagePointerDone,
                        child: PageView.builder(
                        controller: _pageController,
                        physics: const NeverScrollableScrollPhysics(),
                        onPageChanged: (i) {
                          final prev = _current.path;
                          _setImmersive(false);
                          setState(() {
                            _index = i;
                            _zoomed = false;
                          });
                          // 离开的那张复位，避免回来时还是放大状态
                          _resetZoom(prev);
                          _setupVideo();
                          _prefetchAround(i);
                        },
                        itemCount: _items.length,
                        itemBuilder: (context, i) => _buildPage(_items[i]),
                      ),
                    )
                    : _buildPage(_current)),
          ),
          if (!_editing) _buildTopBar(),
          _buildBottomControlGroup(),
        ],
      ),
    );
  }

  /// 顶部浮层：返回 + 文件名 + 详情（沉浸时滑出屏幕）
  Widget _buildTopBar() {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: AnimatedSlide(
        duration: const Duration(milliseconds: 200),
        offset: _immersive ? const Offset(0, -1) : Offset.zero,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 200),
          opacity: _immersive ? 0 : 1,
          child: IgnorePointer(
            ignoring: _immersive,
            child: Material(
              color: AppColors.surface,
              elevation: 0.5,
              child: SafeArea(
                bottom: false,
                child: SizedBox(
                  height: kToolbarHeight,
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.arrow_back_ios_new, size: 20),
                        color: AppColors.ink,
                        onPressed: () => Navigator.pop(context, _changed),
                      ),
                      Expanded(
                        child: Text(
                          _current.name,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w500,
                              color: AppColors.ink),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 单页内容（图片 / 视频 / 文本 / 其他），非图片类型点击同样切换沉浸
  Widget _buildPage(FileItemModel item) {
    final ext = item.name.split('.').last.toLowerCase();
    final Widget child;
    if (_imageExts.contains(ext)) {
      child = _buildImagePage(item);
    } else if (_videoExts.contains(ext)) {
      child = _buildVideoPage(item);
    } else if (_textExts.contains(ext)) {
      child = _buildTextViewer(item);
    } else if (ext == 'pdf') {
      child = PdfDocumentView(key: ValueKey(item.path), item: item);
    } else {
      child = Center(
        child: Text('暂不支持该类型预览，请下载后查看',
            style: TextStyle(color: AppColors.ink3)),
      );
    }
    // 图片页已自带点击切换沉浸，其余类型统一包裹点击手势
    if (_imageExts.contains(ext)) return child;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _setImmersive(!_immersive),
      child: child,
    );
  }

  Widget _buildImagePage(FileItemModel item) {
    return FutureBuilder<String>(
      future: _urlOf(item.path),
      builder: (context, snapshot) {
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        // 每张图片固定一个 key：既保证翻页后不复用上一张的缩放矩阵，
        // 也让父级能在翻页后把它们复位
        return _ZoomableImageView(
          key: _zoomKeys.putIfAbsent(
              item.path, () => GlobalKey<_ZoomableImageViewState>()),
          url: snapshot.data!,
          path: item.path,
          cacheKey: 'preview:${item.path}:${item.size}',
          onTap: () => _setImmersive(!_immersive),
          onZoomChanged: _onImageZoomChanged,
          onEdgeSwipe: _pageBySwipe,
          onLoadFailed: () => _retryPreviewUrl(item.path),
          retriedAlready: _retriedPaths.contains(item.path),
        );
      },
    );
  }

  /// 预览图加载失败（常见于服务端返回 200 + 0 字节的旧直链）时，
  /// 丢掉缓存的直链重新取一次；同一张图最多自动重试一次，避免死循环
  final Set<String> _retriedPaths = {};
  void _retryPreviewUrl(String path) {
    if (_retriedPaths.contains(path)) return;
    _retriedPaths.add(path);
    _urls.remove(path);
    FileApi.invalidateUrlCache(path, download: false);
    if (mounted) setState(() {});
  }

  Widget _buildVideoPage(FileItemModel item) {
    final c = _videoController;
    if (item.path != _current.path || c == null || !c.value.isInitialized) {
      return const Center(child: CircularProgressIndicator());
    }
    // 视频铺满内容底层，不叠加任何控件；控制胶囊位于底部浮层组中
    return Center(
      child: AspectRatio(
        aspectRatio: c.value.aspectRatio,
        child: VideoPlayer(c),
      ),
    );
  }

  /// 视频播放控制胶囊：系统相册磨砂半透明大圆角胶囊，
  /// 播放 / 当前时间 / 可拖拽进度 / 总时长 / 音量；
  /// 显隐由底部浮层组统一控制，位置跟随底部菜单栏
  Widget _buildVideoControls(VideoPlayerController c) {
    // 拦截点击，避免胶囊空白区域误触发「点击画面切换显隐」
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {},
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
          child: Container(
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(20),
            ),
            child: ValueListenableBuilder<VideoPlayerValue>(
              valueListenable: c,
              builder: (context, value, _) {
                final maxMs = value.duration.inMilliseconds > 0
                    ? value.duration.inMilliseconds.toDouble()
                    : 1.0;
                final curMs = (_dragValue ??
                        value.position.inMilliseconds.toDouble())
                    .clamp(0.0, maxMs);
                return Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
                  child: Row(
                    children: [
                      _ctrlIconButton(
                        icon: value.isPlaying
                            ? Icons.pause
                            : Icons.play_arrow,
                        onTap: _togglePlay,
                      ),
                      const SizedBox(width: 3),
                      Text(_fmt(value.position),
                          style: const TextStyle(
                              fontSize: 11, color: Colors.white)),
                      Expanded(
                        child: SliderTheme(
                          data: SliderThemeData(
                            trackHeight: 2,
                            activeTrackColor: Colors.white,
                            inactiveTrackColor:
                                Colors.white.withValues(alpha: 0.25),
                            thumbColor: Colors.white,
                            thumbShape: const RoundSliderThumbShape(
                                enabledThumbRadius: 5),
                            overlayShape: SliderComponentShape.noOverlay,
                          ),
                          child: Slider(
                            value: curMs,
                            max: maxMs,
                            onChanged: (v) =>
                                setState(() => _dragValue = v),
                            onChangeEnd: (v) {
                              c.seekTo(
                                  Duration(milliseconds: v.round()));
                              setState(() => _dragValue = null);
                            },
                          ),
                        ),
                      ),
                      Text(_fmt(value.duration),
                          style: const TextStyle(
                              fontSize: 11, color: Colors.white)),
                      const SizedBox(width: 3),
                      _ctrlIconButton(
                        icon: value.volume > 0
                            ? Icons.volume_up
                            : Icons.volume_off,
                        onTap: _toggleVolume,
                      ),
                      _ctrlIconButton(
                        icon: _videoFullscreen
                            ? Icons.fullscreen_exit
                            : Icons.fullscreen,
                        onTap: _toggleVideoFullscreen,
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  /// 控制条上的小按钮（白色图标，紧凑）
  Widget _ctrlIconButton({
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return IconButton(
      icon: Icon(icon, color: Colors.white, size: 18),
      onPressed: onTap,
      padding: const EdgeInsets.all(3),
      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
      visualDensity: VisualDensity.compact,
    );
  }

  /// 视频音量静音 / 恢复（记住切换前音量）
  void _toggleVolume() {
    final c = _videoController;
    if (c == null || !c.value.isInitialized) return;
    if (c.value.volume > 0) {
      _lastVolume = c.value.volume;
      c.setVolume(0);
    } else {
      c.setVolume(_lastVolume > 0 ? _lastVolume : 1.0);
    }
  }

  /// 进入 / 退出视频全屏：横屏 + 隐藏系统栏，只有画面和悬浮控制条
  void _toggleVideoFullscreen() {
    final next = !_videoFullscreen;
    setState(() {
      _videoFullscreen = next;
      _fsControls = true;
    });
    if (next) {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      _restoreSystemUi();
    }
  }

  /// 还原屏幕方向与系统栏（退出全屏、离开预览页时调用）
  /// 本 App 全站竖屏（AndroidManifest 锁定 portrait），所以固定回竖屏，
  /// 不能放开成 DeviceOrientation.values —— 否则退出全屏后会跟着重力横过去。
  void _restoreSystemUi() {
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
        overlays: SystemUiOverlay.values);
  }

  /// 全屏视频画面：黑底铺满，点击画面显隐控件
  Widget _buildFullscreenVideo() {
    final c = _videoController;
    final Widget stage;
    if (c != null && c.value.isInitialized) {
      stage = Center(
        child: AspectRatio(
          aspectRatio: c.value.aspectRatio,
          child: VideoPlayer(c),
        ),
      );
    } else {
      stage = const Center(child: CircularProgressIndicator());
    }
    return PopScope(
      // 全屏时返回键先退出全屏，而不是直接关掉预览页
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _toggleVideoFullscreen();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _fsControls = !_fsControls),
          child: Stack(
            children: [
              Positioned.fill(child: stage),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 200),
                  opacity: _fsControls ? 1 : 0,
                  child: IgnorePointer(
                    ignoring: !_fsControls,
                    child: SafeArea(
                      bottom: false,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: IconButton(
                          icon: const Icon(Icons.fullscreen_exit),
                          color: Colors.white,
                          tooltip: '退出全屏',
                          onPressed: _toggleVideoFullscreen,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (c != null && c.value.isInitialized)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 200),
                    opacity: _fsControls ? 1 : 0,
                    child: IgnorePointer(
                      ignoring: !_fsControls,
                      child: SafeArea(
                        top: false,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                          child: _buildVideoControls(c),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 视频时长格式化：mm:ss，超过 1 小时为 h:mm:ss
  String _fmt(Duration d) {    if (d.isNegative) d = Duration.zero;
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60);
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  Widget _buildTextViewer(FileItemModel item) {
    return FutureBuilder<String>(
      future: _urlOf(item.path).then((url) => Dio()
          .get(url, options: Options(responseType: ResponseType.plain))
          .then((r) => r.data?.toString() ?? '')),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
              child: Text('文本加载失败', style: TextStyle(color: AppColors.ink3)));
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        return SingleChildScrollView(
          // 上下加大留白，避免文字贴边 / 底部大段空白
          padding: const EdgeInsets.fromLTRB(20, 32, 20, 48),
          child: SelectableText(
            snapshot.data!,
            style: TextStyle(
              color: AppColors.ink,
              fontSize: _fontSize,
              height: _lineHeight,
            ),
          ),
        );
      },
    );
  }

  Widget _buildTextEditor() {
    if (_editLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    return Padding(
      padding: const EdgeInsets.all(4),
      child: TextField(
        controller: _editController,
        maxLines: null,
        expands: true,
        textAlignVertical: TextAlignVertical.top,
        autofocus: true,
        style: TextStyle(fontSize: 14, height: 1.6, color: AppColors.ink),
        cursorColor: AppColors.primary,
        decoration: InputDecoration(
          border: InputBorder.none,
          hintText: L10n.t('输入内容…'),
          hintStyle: TextStyle(color: AppColors.ink3),
          contentPadding: const EdgeInsets.all(12),
        ),
      ),
    );
  }

  /// 底部浮层组：视频控制胶囊 + 快捷操作栏，成对滑入 / 滑出。
  /// 胶囊位于操作栏上方固定间距，位置由底部菜单栏决定
  Widget _buildBottomControlGroup() {
    return Positioned(
      bottom: 0,
      left: 0,
      right: 0,
      child: AnimatedSlide(
        duration: const Duration(milliseconds: 200),
        offset: _immersive ? const Offset(0, 1) : Offset.zero,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 200),
          opacity: _immersive ? 0 : 1,
          child: IgnorePointer(
            ignoring: _immersive,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 视频控制胶囊：位于操作栏上方、左右留边距，跟随底部组一起滑入 / 滑出
                if (_isVideo && _videoController != null) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: _buildVideoControls(_videoController!),
                  ),
                  const SizedBox(height: 12),
                ],
                _buildActionBarBody(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 底部快捷操作栏主体（样式参考多选功能栏，按文件类型差异化展示）
  /// 文本编辑态替换为「取消 / 保存」
  Widget _buildActionBarBody() {
    final Widget bar;
    if (_editing) {
      bar = Row(
        children: [
          Expanded(
            child: _PreviewAction(
              icon: Icons.close,
              label: '取消',
              onTap: _exitEdit,
            ),
          ),
          Expanded(
            child: _PreviewAction(
              icon: Icons.check,
              label: '保存',
              onTap: _saveEdit,
            ),
          ),
        ],
      );
    } else {
      final items = <Widget>[
        if (_textExts.contains(_ext)) ...[
          _PreviewAction(
            icon: Icons.edit_outlined,
            label: '编辑',
            onTap: _startEdit,
          ),
          _PreviewAction(
            icon: Icons.format_size,
            label: '字号',
            onTap: _showReaderSettings,
          ),
        ],
        _PreviewAction(
          icon: Icons.download_outlined,
          label: '下载',
          onTap: _downloadCurrent,
        ),
        if (_isImage || _isVideo || _isPdf) ...[
          _PreviewAction(
            icon: Icons.share_outlined,
            label: '分享',
            onTap: _shareCurrent,
          ),
          // 「分享」是生成链接，「发送」是把文件本身交给别的 App
          if (_isImage || _isPdf)
            _PreviewAction(
              icon: Icons.send_rounded,
              label: _sendingFile ? '准备中' : '发送',
              busy: _sendingFile,
              onTap: _sendCurrentToApp,
            ),
          _PreviewAction(
            icon: Icons.delete_outline,
            label: '删除',
            danger: true,
            onTap: _deleteCurrent,
          ),
        ],
        _PreviewAction(
          icon: Icons.more_horiz,
          label: '更多',
          onTap: _showMore,
        ),
      ];
      bar = Row(
        children: [for (final it in items) Expanded(child: it)],
      );
    }
    return Container(
      color: AppColors.surface,
      child: SafeArea(
        top: false,
        child: SizedBox(height: 62, child: bar),
      ),
    );
  }
}

/// 预览页底部操作项（样式与存储页多选功能栏保持一致）
class _PreviewAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool danger;
  /// 处理中：图标位置换成转圈，且不可重复点击
  final bool busy;
  final VoidCallback onTap;

  const _PreviewAction({
    required this.icon,
    required this.label,
    this.danger = false,
    this.busy = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = danger ? AppColors.danger : AppColors.ink2;
    return InkWell(
      onTap: busy ? null : onTap,
      child: SizedBox.expand(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (busy)
              SizedBox(
                width: 19,
                height: 19,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation<Color>(color),
                ),
              )
            else
              Icon(icon, size: 21, color: color),
            const SizedBox(height: 4),
            Text(label,
                style: TextStyle(
                    fontSize: 11.5,
                    color: danger ? AppColors.danger : AppColors.ink2)),
          ],
        ),
      ),
    );
  }
}

/// 可缩放图片：双指缩放、放大后拖动平移、双击切换 1x / 2.5x。
/// 自身持有 TransformationController（每张图片各一份），
/// 并把「是否已放大」上报给父级，由父级决定 PageView 能否横滑。
class _ZoomableImageView extends StatefulWidget {
  final String url;
  final String path;
  final VoidCallback onTap;
  final void Function(String path, bool zoomed) onZoomChanged;

  /// 放大后拖到边缘继续划：-1 上一张 / +1 下一张
  final void Function(int delta) onEdgeSwipe;

  /// 图片加载失败（服务端 200 + 0 字节 / 网络异常）时回调，父级换直链重试
  final VoidCallback? onLoadFailed;

  /// 父级是否已经换过直链重试过了（用于区分文案，避免一直显示「正在重试」）
  final bool retriedAlready;

  /// 磁盘缓存的稳定 key：直链带有效期，换一条 URL 不该让缓存落空
  final String cacheKey;

  const _ZoomableImageView({
    super.key,
    required this.url,
    required this.path,
    required this.cacheKey,
    required this.onTap,
    required this.onZoomChanged,
    required this.onEdgeSwipe,
    this.onLoadFailed,
    this.retriedAlready = false,
  });

  @override
  State<_ZoomableImageView> createState() => _ZoomableImageViewState();
}

class _ZoomableImageViewState extends State<_ZoomableImageView> {
  final TransformationController _tc = TransformationController();

  /// 判定「已放大」的阈值：留一点余量，避免回弹到 1.0 时反复抖动
  static const double _zoomThreshold = 1.01;
  static const double _maxScale = 5;
  static const double _doubleTapScale = 2.5;

  /// 放大状态下，横向累计拖动超过该距离且已顶到图片边缘 → 翻页
  static const double _edgeSwipeThreshold = 56;

  Offset _doubleTapPos = Offset.zero;

  /// 当前按下的手指数 / 本次手势累计横向位移 / 是否出现过多指
  int _pointers = 0;
  double _dragDx = 0;
  bool _multiTouch = false;

  @override
  void initState() {
    super.initState();
    _tc.addListener(_handleTransform);
    _load();
  }

  @override
  void didUpdateWidget(covariant _ZoomableImageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 直链失效后父级会换一条新 URL 重试
    if (oldWidget.url != widget.url) {
      _loadError = null;
      _load();
    }
  }

  /// 原图文件 / 先垫上的缩略图 / 加载失败
  File? _fullFile;

  /// 原图的真实像素尺寸（只读文件头，不解码整张）
  ///
  /// 有了它才能：① 按真实分辨率解码，超高清图不再一放大就糊；
  /// ② 算出「最多能放大到几倍」——以前固定 5 倍，8000px 的图也放不到原生像素。
  ui.Size? _native;

  File? _thumbFile;  Object? _loadError;

  /// 先摸缩略图：列表页多半已经下过，磁盘命中就能立刻出图，
  /// 不用盯着黑屏等几 MB 的原图——「点开图片半天没反应」的观感主要来自这里。
  Future<void> _loadThumb() async {
    try {
      final u = await FileApi.getThumbnailUrl(widget.path);
      if (u == null || u.isEmpty || !mounted) return;
      final f = await ImageDiskCache.get(u, key: 'thumb:${widget.path}');
      if (!mounted || f == null) return;
      setState(() => _thumbFile = f);
    } catch (_) {
      // 缩略图只是垫场，失败无所谓
    }
  }

  /// 原图走磁盘缓存：命中直接读文件（重看一张图不再走网络），
  /// 未命中才下载；下载完成后写入缓存，下次秒开。
  ///
  /// 下载失败先自己重试一次（服务端偶发 5xx / 连接被掐断），
  /// 直链失效（403/404）则直接交给父级换一条新直链。
  Future<void> _load() async {
    _loadThumb();
    final url = widget.url;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final cached = await ImageDiskCache.get(url, key: widget.cacheKey);
        if (!mounted || url != widget.url) return;
        if (cached != null) {
          setState(() {
            _fullFile = cached;
            _loadError = null;
          });
          _probeNative(cached);
          return;
        }
        final file = await ImageDiskCache.fetch(url, key: widget.cacheKey);
        if (!mounted || url != widget.url) return;
        setState(() {
          _fullFile = file;
          _loadError = null;
        });
        _probeNative(file);
        return;
      } catch (e) {
        if (!mounted || url != widget.url) return;
        final expired = e is HttpStatusException && e.isLinkExpired;
        if (expired || attempt == 1) {
          setState(() => _loadError = e);
          widget.onLoadFailed?.call();
          return;
        }
        await Future.delayed(const Duration(milliseconds: 500));
      }
    }
  }

  /// 只读文件头拿真实像素尺寸（比解码整张快几个数量级）
  Future<void> _probeNative(File f) async {
    if (_native != null) return;
    try {
      final buf = await ui.ImmutableBuffer.fromFilePath(f.path);
      final desc = await ui.ImageDescriptor.encoded(buf);
      final w = desc.width;
      final h = desc.height;
      desc.dispose();
      buf.dispose();
      if (!mounted || w <= 0 || h <= 0) return;
      setState(() => _native = ui.Size(w.toDouble(), h.toDouble()));
    } catch (_) {
      // 探测失败就退回「按屏幕宽度解码」的老策略
    }
  }

  @override
  void dispose() {
    _tc.removeListener(_handleTransform);
    _tc.dispose();
    super.dispose();
  }

  double get _scale => _tc.value.getMaxScaleOnAxis();
  bool get _isZoomed => _scale > _zoomThreshold;

  /// 供父级在翻页后把这张图复位
  void resetZoom() {
    if (_tc.value != Matrix4.identity()) _tc.value = Matrix4.identity();
  }

  void _handleTransform() {
    // 手势未结束前不撤掉「已放大」锁：双指往回收的过程中缩放会短暂回到 1.0，
    // 若此刻立刻把 PageView 的横滑还回去，剩下的手指会被它抢走，
    // 表现就是「放大之后缩不回去 / 一收就翻页」。等手抬起再解锁（见 _onPointerDone）。
    if (!_isZoomed && _pointers > 0) return;
    widget.onZoomChanged(widget.path, _isZoomed);
  }

  /// 双击：已放大则还原，否则以点击位置为中心放大
  void _handleDoubleTap() {
    if (_isZoomed) {
      resetZoom();
      return;
    }
    const s = _doubleTapScale;
    final m = Matrix4.identity()
      ..setEntry(0, 0, s)
      ..setEntry(1, 1, s)
      // 让点击位置在缩放前后保持不动：t = p * (1 - s)
      ..setEntry(0, 3, _doubleTapPos.dx * (1 - s))
      ..setEntry(1, 3, _doubleTapPos.dy * (1 - s));
    _tc.value = m;
  }

  void _onPointerDown(PointerDownEvent e) {
    _pointers++;
    if (_pointers == 1) {
      _dragDx = 0;
      _multiTouch = false;
    } else {
      _multiTouch = true;
    }
  }

  void _onPointerMove(PointerMoveEvent e) {
    // 只统计单指横移，双指缩放不参与翻页判定
    if (_pointers == 1 && !_multiTouch) _dragDx += e.delta.dx;
  }

  void _onPointerDone(PointerEvent e) {
    if (_pointers > 0) _pointers--;
    if (_pointers > 0) return;
    // 手全部抬起：补一次缩放状态上报（手势中可能被 _handleTransform 跳过），
    // 让父级在确实回到 1x 时恢复 PageView 横滑
    widget.onZoomChanged(widget.path, _isZoomed);
    _maybeSwipeToSibling();
  }

  /// 放大后拖到图片左右边缘仍继续划 → 交给父级翻页。
  /// InteractiveViewer 会把平移夹在边界内，所以「顶到边界 + 有横向位移」
  /// 正是用户想翻页的信号。
  void _maybeSwipeToSibling() {
    final dx = _dragDx;
    _dragDx = 0;
    if (!_isZoomed || _multiTouch) return;
    if (dx.abs() < _edgeSwipeThreshold) return;
    final width = context.size?.width ?? 0;
    if (width <= 0) return;
    final tx = _tc.value.getTranslation().x;
    // 平移范围：minTx = 右边缘贴合，0 = 左边缘贴合
    final minTx = width * (1 - _scale);
    const eps = 2.0;
    if (dx < 0 && tx <= minTx + eps) {
      widget.onEdgeSwipe(1); // 向左划 → 下一张
    } else if (dx > 0 && tx >= -eps) {
      widget.onEdgeSwipe(-1); // 向右划 → 上一张
    }
  }

  @override
  Widget build(BuildContext context) {
    // Listener 只旁听指针事件、不参与手势竞技场，
    // 因此不会影响 InteractiveViewer 的缩放 / 平移
    return Listener(
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerDone,
      onPointerCancel: _onPointerDone,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onDoubleTapDown: (d) => _doubleTapPos = d.localPosition,
        onDoubleTap: _handleDoubleTap,
        child: LayoutBuilder(
          builder: (context, cons) {
            // 最多放大到「一个原生像素对应一个屏幕像素」左右：
            // 8000px 的超高清图可以放到 7 倍以上，1000px 的小图放到 3 倍就够，
            // 不再是一刀切的 5 倍
            final maxScale = PreviewZoom.maxScale(
              _native,
              cons.maxWidth,
              cons.maxHeight,
              fallback: _maxScale,
            );
            return InteractiveViewer(
              transformationController: _tc,
              // 缩到刚好铺满即停，不再往下缩，边界更符合相册直觉
              minScale: 1,
              maxScale: maxScale,
              clipBehavior: Clip.hardEdge,
              child: Center(
                child: _buildImageLayer(context),
              ),
            );
          },
        ),
      ),
    );
  }

  /// 图片层：缩略图先顶上，原图到了再淡入替换
  Widget _buildImageLayer(BuildContext context) {
    final full = _fullFile;
    final thumb = _thumbFile;
    if (full == null && thumb == null) {
      if (_loadError != null) return _buildLoadError();
      return SizedBox(
        width: 26,
        height: 26,
        child: CircularProgressIndicator(
            strokeWidth: 2.2, color: AppColors.ink3),
      );
    }
    // 解码宽度：知道真实尺寸就按它来（封顶 4096，够铺满 2K 屏、放大也清楚），
    // 不知道才退回「按屏幕物理像素宽」——以前固定压到 2400，
    // 8000px 的照片一放大就是糊的，就是这个原因
    final mq = MediaQuery.of(context);
    final screenPx = (mq.size.width * mq.devicePixelRatio).round();
    final decodeW = PreviewZoom.decodeWidth(_native, screenPx);
    return Stack(
      alignment: Alignment.center,
      children: [
        if (thumb != null)
          Image.file(
            thumb,
            fit: BoxFit.contain,
            gaplessPlayback: true,
            filterQuality: FilterQuality.low,
          ),
        if (full != null)
          Image.file(
            full,
            fit: BoxFit.contain,
            cacheWidth: decodeW,
            gaplessPlayback: true,
            // 放大后低质量插值就是「糊」的主因，缩放越大越明显
            filterQuality:
                _isZoomed ? FilterQuality.medium : FilterQuality.low,
            // 解码完成后再淡入，而不是「啪」一下整张出现
            frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
              if (wasSynchronouslyLoaded) return child;
              return AnimatedOpacity(
                opacity: frame == null ? 0 : 1,
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOut,
                child: child,
              );
            },
            errorBuilder: (_, __, ___) => _buildLoadError(),
          ),
      ],
    );
  }

  Widget _buildLoadError() {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Text(
        widget.retriedAlready
            ? '这张图在服务器上只有 0 字节，不是显示问题；\n多半是之前空文件上传留下的，重新上传一次即可'
            : '图片加载失败，正在重试…',
        textAlign: TextAlign.center,
        style: TextStyle(color: AppColors.ink3, fontSize: 13),
      ),
    );
  }
}