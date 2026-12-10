import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart' hide FileType;
import 'package:flutter/material.dart' hide Text;
import 'package:cloudpavilion/config/AppText.dart';
import 'package:flutter/services.dart';
import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/api/WorkflowApi.dart';
import 'package:cloudpavilion/config/AppTheme.dart';
import 'package:cloudpavilion/config/AppPageSurface.dart';
import 'package:cloudpavilion/config/AppWidgets.dart';
import 'package:cloudpavilion/config/ThemeController.dart';
import 'package:cloudpavilion/enums/FileType.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/model/FileListPage.dart';
import 'package:cloudpavilion/page/index/FileSelectionMixin.dart';
import 'package:cloudpavilion/page/index/localMedia.dart';
import 'package:cloudpavilion/page/index/trash.dart';
import 'package:cloudpavilion/page/index/search.dart';
import 'package:cloudpavilion/page/preview/AudioPlayerPage.dart';
import 'package:cloudpavilion/page/preview/PreviewPage.dart';
import 'package:cloudpavilion/page/tools/FolderPicker.dart';
import 'package:cloudpavilion/page/tools/OfflineDownloadPage.dart';
import 'package:cloudpavilion/page/tools/ErrorLogPage.dart';
import 'package:cloudpavilion/page/txt/TxtOpen.dart';
import '../../util/AudioPlayerService.dart';
import '../../util/AppBack.dart';
import '../../util/CategoryFilter.dart';
import '../../util/AppRoute.dart';
import '../../util/DownloadManager.dart';
import '../../util/ErrorText.dart';
import '../../util/SpUtils.dart';
import '../../util/ThumbDiag.dart';
import '../../thumb/FolderPreviewService.dart';
import '../../thumb/ThumbService.dart';
import '../../util/UploadManager.dart';
import '../../util/WorkflowTaskManager.dart';

/// 存储主页（列表 / 网格 / 多选）
/// 存储页视图：列表 / 网格 / 画廊（画廊为纯缩略图墙，全局共用）
enum _View { list, grid, gallery }

class Index extends StatefulWidget {
  /// 多选状态变化回调（用于隐藏底部主导航栏）
  final ValueChanged<bool>? onSelectionChanged;

  Index({super.key, this.onSelectionChanged});

  @override
  State<Index> createState() => _IndexState();
}

class _IndexState extends State<Index>
    with AutomaticKeepAliveClientMixin, FileSelectionMixin<Index> {
  late List<FileItemModel> currentList = [];
  // 视图与排序
  bool _isGridView = false;
  // 画廊模式（纯缩略图墙，全局共用）
  bool _isGallery = false;
  // 网格图标边长（滑块调节，全局共用）
  double _tileExtent = 96;
  String _orderBy = '';
  String _orderDirection = '';
  // 文件夹导航栈（用于面包屑与返回上级）
  final List<FileItemModel> _folderStack = [];

  /// 下一页游标（游标分页；空串表示已到末页）
  String _nextToken = '';
  /// 列表总条数（服务端 pagination 返回值，0 表示未知）
  int _totalItems = 0;
  /// 是否正在加载下一页（防重复触发）
  bool _loadingMore = false;
  /// 续页失败（服务端 5xx / 断网）：停下自动续拉，改成页脚「点击重试」
  bool _loadMoreFailed = false;
  /// 上次续页失败时间，用于冷却，避免一失败就疯狂重试
  DateTime? _loadMoreFailedAt;

  /// 目录切换动画：每次换目录 serial +1（AnimatedSwitcher 的 key），
  /// dir 为 +1 表示进入更深一层（新页从右侧推入，旧页向左退出），
  /// -1 表示返回上一层（方向相反）。
  int _navSerial = 0;
  int _navDir = 1;
  /// 正在切换目录（请求中）：顶栏下方显示一条细进度条，先把反馈给出去
  bool _dirLoading = false;

  /// 是否还有更多文件可加载
  bool get _hasMore => _nextToken.isNotEmpty;

  /// 当前生效的视图
  _View get _currentView {
    if (_isGallery) return _View.gallery;
    return _isGridView ? _View.grid : _View.list;
  }

  /// 网格列数：按「目标边长」算，滑块一改立刻重排
  int get _gridCount {
    final w = MediaQuery.sizeOf(context).width - pagePad * 2;
    if (w <= 0) return 3;
    return (w / (_tileExtent + 12)).floor().clamp(2, 8);
  }

  /// 格子宽高比：上半是方图，下半留给两行文件名
  double get _gridRatio {
    final w = MediaQuery.sizeOf(context).width - pagePad * 2;
    if (w <= 0) return 0.74;
    final cw = (w - 12 * (_gridCount - 1)) / _gridCount;
    // 方图（cw-8）+ 6 间距 + 两行 12sp 文件名 + 上下 6 内边距
    return (cw / (cw + 48)).clamp(0.5, 0.95);
  }

  /// 网格里图片的边长（格子宽度去掉左右各 4 的内边距）
  double get _thumbSide {
    final w = MediaQuery.sizeOf(context).width - pagePad * 2;
    if (w <= 0) return 88;
    final cw = (w - 12 * (_gridCount - 1)) / _gridCount;
    return (cw - 8).clamp(40.0, 200.0).toDouble();
  }

  /// 视图切换图标：显示「下一档」的图标（列表→网格→画廊→列表）
  IconData get _viewIcon {
    switch (_currentView) {
      case _View.list:
        return Icons.grid_view_outlined;
      case _View.grid:
        return Icons.photo_library_outlined;
      case _View.gallery:
        return Icons.view_list_outlined;
    }
  }

  @override
  ValueChanged<bool>? get onSelectionChanged => widget.onSelectionChanged;

  /// 批量操作完成后的列表刷新
  @override
  void afterAction() => _refresh();

  // 控件被创建的时候，会执行 initState
  @override
  void initState() {
    super.initState();
    // 文件夹打包下载（服务器压缩后自动下载）
    onFolderDownload = _downloadFolder;
    getRootFileList();
    _loadGridView();
    // 全局返回键：多选先退出多选，子目录直接回到「全部文件」根目录
    AppBack.registerTab(0, _handleBack);
    AppBack.goStorageRoot.addListener(_onBackToRoot);
    // 上传任务结束（完成/失败/取消）时刷新当前目录列表。
    // 监听 listChanged 而非 UploadManager 本身：后者在进度回调中每 250ms
    // 通知一次，直接监听会让上传期间持续重新拉取整个目录。
    UploadManager.instance.listChanged.addListener(_onUploadChanged);
    // 服务器端压缩/解压任务完成时刷新当前目录列表
    WorkflowTaskManager.instance.addListener(_onWorkflowTaskChanged);
  }

  /// 系统返回键 / 侧滑返回（当前页能处理的部分）
  ///
  /// 规则：**逐级回退**。子文件夹 → 上一级文件夹 → … → 全部文件根目录；
  /// 到根目录后返回交给 Bottom 的「再按一次退出」，不再一次跳到根。
  bool _handleBack() {
    if (selectionMode) {
      setSelectionMode(false);
      return true;
    }
    if (_folderStack.isNotEmpty) {
      _jumpToLevel(_folderStack.length - 1);
      return true;
    }
    return false;
  }

  /// 切回存储 Tab 时把目录拉回根目录
  void _onBackToRoot() {
    if (!mounted) return;
    if (selectionMode) setSelectionMode(false);
    if (_folderStack.isNotEmpty) _jumpToLevel(0);
  }

  /// 恢复全局视图模式（列表 / 网格 / 画廊）
  Future<void> _loadGridView() async {
    final grid = await SpUtils.getBool('gridView');
    final gallery = await SpUtils.getBool('galleryView');
    final extent = await SpUtils.getDouble('gridTileExtent', 96);
    if (!mounted) return;
    setState(() {
      if (grid != _isGridView) _isGridView = grid;
      if (gallery != _isGallery) _isGallery = gallery;
      _tileExtent = extent.clamp(62.0, 160.0);
    });
  }

  @override
  void dispose() {
    AppBack.unregisterTab(0);
    AppBack.goStorageRoot.removeListener(_onBackToRoot);
    UploadManager.instance.listChanged.removeListener(_onUploadChanged);
    WorkflowTaskManager.instance.removeListener(_onWorkflowTaskChanged);
    _warmTimer?.cancel();
    _sweepTimer?.cancel();
    super.dispose();
  }

  /// 上传任务结束时刷新当前目录列表
  void _onUploadChanged() {
    // 当前目录新增了文件：它在父目录里的格子（文件夹预览）也要重取
    FolderPreviewService.instance.invalidate(
        _folderStack.isEmpty ? FileApi.myRootUri : _folderStack.last.path);
    if (mounted) _refresh();
  }

  /// 服务器端压缩/解压任务完成时刷新当前目录列表
  void _onWorkflowTaskChanged() {
    if (mounted) _refresh();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    // 订阅主题：深浅色切换时重建页面与文件图标配色
    Theme.of(context);
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: Column(
        children: [
          HeaderBand(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: pagePad),
              child: _buildHeader(),
            ),
          ),
          // 目录切换中：顶栏下一条 2px 进度线，点击后立刻有反馈
          SizedBox(
            height: 2,
            child: _dirLoading
                ? LinearProgressIndicator(
                    minHeight: 2,
                    backgroundColor: Colors.transparent,
                    color: AppColors.primary,
                  )
                : const SizedBox.shrink(),
          ),
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: RefreshIndicator(
                    onRefresh: _refresh,
              child: NotificationListener<ScrollNotification>(
                onNotification: _onScroll,
                // 换目录时整页做横向翻页：进入子目录向左推，返回上一层向右推
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 300),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  layoutBuilder: (current, previous) => Stack(
                    alignment: Alignment.topCenter,
                    children: [
                      ...previous,
                      if (current != null) current,
                    ],
                  ),
                  transitionBuilder: _dirTransition,
                  child: CustomScrollView(
                key: ValueKey<String>('dir-$_navSerial'),
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  if (currentList.isNotEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(pagePad,
                            _folderStack.isEmpty ? 20 : 0, pagePad, 6),
                        child: SectionHeader(
                          title: '全部文件',
                          // 分页后 currentList 只是已加载部分：有总数时显示
                          // 「已加载/总数」，让用户知道下方还可继续加载
                          count: _totalItems > currentList.length
                              ? '${currentList.length}/$_totalItems'
                              : '${currentList.length}',
                          trailing: SortChip(
                            options: const [
                              SortOption('', '默认排序'),
                              SortOption('name', '按名称'),
                              SortOption('size', '按大小'),
                              SortOption('updated_at', '按修改时间'),
                            ],
                            value: _orderBy,
                            direction: _orderDirection,
                            onChanged: _setOrder,
                            onToggleDirection: () {
                              setState(() {
                                _orderDirection = _orderDirection == 'desc'
                                    ? 'asc'
                                    : 'desc';
                              });
                              _refresh();
                            },
                          ),
                        ),
                      ),
                    ),
                  if (currentList.isEmpty)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: EmptyState(
                        icon: Icons.cloud_outlined,
                        title: '这里空空如也',
                        subtitle: '上传你的第一个文件，开启云端之旅',
                        actionLabel: '上传文件',
                        onAction: onUpload,
                      ),
                    )
                  else if (_currentView == _View.gallery)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(4, 6, 4, 16),
                      sliver: SliverGrid(
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisSpacing: 4,
                          crossAxisSpacing: 4,
                          childAspectRatio: 1,
                        ),
                        delegate: SliverChildBuilderDelegate(
                          (context, index) =>
                              _buildGalleryItem(currentList[index]),
                          childCount: currentList.length,
                        ),
                      ),
                    )
                  else if (_isGridView)
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                          pagePad, 6, pagePad, 16),
                      sliver: SliverGrid(
                        gridDelegate:
                            SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: _gridCount,
                          mainAxisSpacing: 14,
                          crossAxisSpacing: 12,
                          childAspectRatio: _gridRatio,
                        ),
                        delegate: SliverChildBuilderDelegate(
                          _buildGridItem,
                          childCount: currentList.length,
                        ),
                      ),
                    )
                  else
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                          pagePad, 6, pagePad, 16),
                      sliver: SliverList(
                        delegate: SliverChildBuilderDelegate(
                          _buildListItem,
                          childCount: currentList.length,
                        ),
                      ),
                    ),
                  // 底部续页状态：失败时给出「点击重试」，不再无限自动重试
                  if (_loadMoreFailed)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 18),
                        child: Center(
                          child: TextButton.icon(
                            onPressed: _retryLoadMore,
                            icon: Icon(Icons.refresh_rounded,
                                size: 16, color: AppColors.primary),
                            label: Text('加载失败，点这里重试',
                                style: TextStyle(
                                    fontSize: 13, color: AppColors.primary)),
                          ),
                        ),
                      ),
                    )
                  else if (_hasMore)
                    const SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.symmetric(vertical: 16),
                        child: Center(
                          child: SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
                  ),
                ),
                ),
                // 缩略图失败提示条（数量为 0 时自动隐藏）
                const Positioned(
                  left: pagePad,
                  bottom: 10,
                  child: ThumbRetryPill(),
                ),
              ],
            ),
          ),
        ],
      ),
      floatingActionButton: selectionMode
          ? null
          : FloatingActionButton(
              onPressed: _showQuickMenu,
              backgroundColor: AppColors.primarySoft,
              foregroundColor: AppColors.primary,
              elevation: 0,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18)),
              child: const Icon(Icons.add, size: 26),
            ),
      bottomNavigationBar: selectionMode ? buildActionBar() : null,
    );
  }

  /// 目录切换的横向翻页过渡
  ///
  /// [animation] 对「新页」是 0→1、对「旧页」是 1→0；靠 key 是否等于当前
  /// [_navSerial] 区分。进入子目录时新页从右侧推入、旧页向左退开（观感是
  /// 整页向左翻），返回上一层时方向相反。
  Widget _dirTransition(Widget child, Animation<double> animation) {
    final key = child.key;
    final incoming = key is ValueKey<String> && key.value == 'dir-$_navSerial';
    // +1：向左翻；-1：向右翻
    final dx = _navDir >= 0 ? 1.0 : -1.0;
    final begin = incoming ? Offset(dx, 0) : Offset(-dx * 0.28, 0);
    final curved = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    return SlideTransition(
      position: Tween<Offset>(begin: begin, end: Offset.zero).animate(curved),
      child: FadeTransition(
        opacity: Tween<double>(begin: 0.35, end: 1).animate(curved),
        child: child,
      ),
    );
  }

  /// 自定义头部
  Widget _buildHeader() {
    if (selectionMode) {
      return PageHeader(
        leading: IconTile(
          icon: Icons.close,
          onTap: exitSelection,
        ),
        title: '已选 ${selected.length} 项',
        actions: [
          TextButton(
            onPressed: () => selectAll(currentList),
            style: TextButton.styleFrom(
              foregroundColor: AppColors.primary,
              textStyle: const TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w600),
            ),
            child: const Text('全选'),
          ),
        ],
      );
    }
    // 顶部两行布局：上行返回箭头 + 右侧功能图标；下行独立面包屑
    return Padding(
      padding: EdgeInsets.only(
        top: MediaQuery.of(context).padding.top + 12,
        bottom: 8,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (_folderStack.isEmpty)
                Text(
                  '存储',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                    color: AppColors.ink,
                  ),
                )
              else
                IconTile(
                  icon: Icons.arrow_back_ios_new,
                  filled: false,
                  compact: true,
                  onTap: _goUp,
                ),
              const Spacer(),
              // 音乐悬浮入口：仅后台播放时显示，节省顶部空间
              ListenableBuilder(
                listenable: AudioPlayerService.instance,
                builder: (context, _) {
                  if (!AudioPlayerService.instance.isActive) {
                    return const SizedBox.shrink();
                  }
                  return _headerAction(
                    IconTile(
                      icon: Icons.music_note,
                      onTap: () => Navigator.push(
                        context,
                        AppSlideRoute(
                            builder: (_) => AppPageSurface(
                                child: const AudioPlayerPage())),
                      ),
                      child: Icon(Icons.music_note,
                          size: 22, color: AppColors.primary),
                    ),
                  );
                },
              ),
              _headerAction(
                IconTile(
                  icon: Icons.search,
                  onTap: () => _openPage(const SearchPage()),
                ),
              ),
              // 视图切换：三态循环（列表→网格→画廊）
              _headerAction(
                IconTile(
                  icon: _viewIcon,
                  onTap: _cycleView,
                ),
              ),
              // 显示方式 / 图标大小（滑块）
              _headerAction(
                IconTile(
                  icon: Icons.tune,
                  onTap: _openViewSheet,
                ),
              ),
              // 回收站入口（原三点菜单功能已分散到排序胶囊 / 悬浮按钮）
              _headerAction(
                IconTile(
                  icon: Icons.delete_outline,
                  onTap: () => _openPage(const TrashPage()),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // 面包屑独立成行，单行可横向滑动查看完整路径
          _buildBreadcrumb(),
        ],
      ),
    );
  }

  /// 打开二级页面；关闭后回到打开它的位置（不再强行跳根目录）
  Future<void> _openPage(Widget page) async {
    await Navigator.push(
      context,
      AppRoute(builder: (_) => AppPageSurface(child: page)),
    );
    if (!mounted) return;
    // 二级页里可能删/移动过文件，回来刷新一下当前目录
    _refresh();
  }

  /// 头部操作项（与 PageHeader 一致的行间距）
  Widget _headerAction(Widget child) {
    return Padding(padding: const EdgeInsets.only(left: 6), child: child);
  }

  /// 悬浮按钮快捷菜单
  void _showQuickMenu() {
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
              Text(
                '快速操作',
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink3),
              ),
              const SizedBox(height: 12),
              _QuickAction(
                icon: Icons.file_upload_outlined,
                color: AppColors.primary,
                bg: AppColors.primarySoft,
                label: '上传文件',
                onTap: () {
                  Navigator.pop(ctx);
                  onUpload();
                },
              ),
              _QuickAction(
                icon: Icons.create_new_folder_outlined,
                color: FileType.IMAGE.fg,
                bg: FileType.IMAGE.bg,
                label: '新建文件夹',
                onTap: () {
                  Navigator.pop(ctx);
                  onCreateFolder();
                },
              ),
              _QuickAction(
                icon: Icons.note_add_outlined,
                color: FileType.AUDIO.fg,
                bg: FileType.AUDIO.bg,
                label: '新建文件',
                onTap: () {
                  Navigator.pop(ctx);
                  onCreateFile();
                },
              ),
              _QuickAction(
                icon: Icons.cloud_download_outlined,
                color: FileType.DOC.fg,
                bg: FileType.DOC.bg,
                label: '离线下载',
                onTap: () {
                  Navigator.pop(ctx);
                  _offlineDownload();
                },
              ),
              // 深浅色一键切换（与「我的 → 外观偏好」同一个开关）
              _QuickAction(
                icon: AppColors.dark
                    ? Icons.light_mode_outlined
                    : Icons.dark_mode_outlined,
                color: FileType.AUDIO.fg,
                bg: FileType.AUDIO.bg,
                label: AppColors.dark ? '切换到浅色模式' : '切换到深色模式',
                onTap: () async {
                  Navigator.pop(ctx);
                  await ThemeController.set(
                      AppColors.dark ? ThemeMode.light : ThemeMode.dark);
                },
              ),
              // 出错时的调用栈（复制发给开发者定位）
              _QuickAction(
                icon: Icons.bug_report_outlined,
                color: FileType.UNKNOWN.fg,
                bg: FileType.UNKNOWN.bg,
                label: '错误日志',
                onTap: () {
                  Navigator.pop(ctx);
                  _openPage(const ErrorLogPage());
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  void getRootFileList() async {
    String menu = await SpUtils.getString('currentMenu');
    if (menu.isEmpty) {
      menu = FileApi.myRootUri;
      await SpUtils.setString('currentMenu', menu);
    }
    // 恢复上次浏览路径（面包屑栈）
    final restored = await _loadFolderStack();
    if (restored.isNotEmpty && restored.last.path != menu) {
      // 与当前目录不一致（如切换账号），丢弃旧栈
      restored.clear();
    }
    setState(() {
      _folderStack
        ..clear()
        ..addAll(restored);
    });
    _saveFolderStack();
    try {
      final data = await FileApi.listFiles(menu,
          orderBy: _orderBy, orderDirection: _orderDirection);
      if (!mounted) return;
      // 新目录已就绪：上一个目录还没开始做的文件夹预览任务全部作废，
      // 别让它们跟当前目录的缩略图抢通道
      FolderPreviewService.instance.bumpEpoch();
      final page = FileListPage.fromData(data);
      setState(() {
        currentList = page.items;
        _nextToken = page.nextToken;
        _totalItems = page.totalItems;
      });
    } catch (e) {
      _showLoadError(e);
    }
  }

  void inDir(FileItemModel obj) async {
    if (!obj.isDir) return;
    _changeDir(obj.path, dir: 1, apply: () => _folderStack.add(obj));
  }

  /// 预热首屏的缩略图直链。
  ///
  /// 不给格子「各自去排队」：列表数据刚到手就把前两屏的直链请求压进队列，
  /// 等格子建出来时多半已是内存命中，直接开下图片。并发由 FileApi 的闸门
  /// 控制，同一 URI 在途只发一次，不会重复打服务端。
  void _warmThumbs() {
    // 预热的是**格子要读的那份状态**（ThumbService），不是另外去拉一遍直链。
    // 同一个 URI 在 store 里只有一条链，所以预热和格子谁先到都只发一次请求。
    _warmTimer?.cancel();
    _warmTimer = Timer(const Duration(milliseconds: 400), () {
      if (!mounted) return;
      ThumbService.instance.sweep(currentList, limit: 24);
    });
  }

  Timer? _warmTimer;

  /// 翻页动画结束（约 320ms）后再扫一遍。
  ///
  /// 首次进目录时，格子的第一轮加载可能赶在动画/布局过程中，某些条目会
  /// 因为时序原因没真正跑起来；动画收尾时补一次扫描，把「该有图却什么都没
  /// 发生」的条目重新推起来。store 内部幂等，已经有结果/正在跑的直接跳过。
  void _sweepAfterNav() {
    _sweepTimer?.cancel();
    _sweepTimer = Timer(const Duration(milliseconds: 520), () {
      if (!mounted) return;
      ThumbService.instance.sweep(currentList);
      _sweepTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) ThumbService.instance.sweep(currentList);
      });
    });
  }

  Timer? _sweepTimer;

  /// 切换目录的统一入口：先给「正在加载」的反馈，拿到数据后再播横向翻页动画。
  ///
  /// [dir] 为 +1 表示进入更深一层（新页从右侧推入、当前页向左退出，观感就是
  /// 「整页向左翻」），-1 表示返回上一层（方向相反）。
  Future<void> _changeDir(
    String menu, {
    required int dir,
    VoidCallback? apply,
  }) async {
    if (_dirLoading) return;
    // 换目录：上一目录的缩略图失败数不该挂在新目录上
    ThumbDiag.reset();
    setState(() {
      _dirLoading = true;
      _loadMoreFailed = false;
    });
    await SpUtils.setString('currentMenu', menu);
    try {
      final data = await FileApi.listFiles(menu,
          orderBy: _orderBy, orderDirection: _orderDirection);
      if (!mounted) return;
      final page = FileListPage.fromData(data);
      setState(() {
        apply?.call();
        currentList = page.items;
        _nextToken = page.nextToken;
        _totalItems = page.totalItems;
        _dirLoading = false;
        _navDir = dir;
        _navSerial++;
      });
      _warmThumbs();
      _sweepAfterNav();
      _saveFolderStack();
    } catch (e) {
      if (mounted) setState(() => _dirLoading = false);
      _showLoadError(e);
    }
  }

  /// 返回上级目录：整页向右翻出
  void _goUp() {
    if (_folderStack.isEmpty || _dirLoading) return;
    final parent =
        _folderStack.length > 1 ? _folderStack[_folderStack.length - 2] : null;
    final menu = parent == null ? FileApi.myRootUri : parent.path;
    // 从某个文件夹退出来：它的「里面有什么」可能已经变了（上传/删除/新建），
    // 父目录里那个格子要重取一次预览
    _invalidateLeavingFolders(_folderStack.length - 1);
    _changeDir(menu, dir: -1, apply: () => _folderStack.removeLast());
  }

  /// 面包屑导航（置于头部，每段可点击跳转；根目录显示「我的存储」）
  Widget _buildBreadcrumb() {
    final segments = <Widget>[
      _BreadcrumbSegment(
        label: '我的存储',
        active: _folderStack.isEmpty,
        onTap: _folderStack.isEmpty ? null : () => _jumpToLevel(0),
      ),
    ];
    for (var i = 0; i < _folderStack.length; i++) {
      final isLast = i == _folderStack.length - 1;
      segments.add(Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Text('›',
            style: TextStyle(
                fontSize: 16,
                height: 1,
                color: AppColors.ink3.withValues(alpha: 0.7))),
      ));
      segments.add(_BreadcrumbSegment(
        label: _folderStack[i].name,
        active: isLast,
        onTap: isLast ? null : () => _jumpToLevel(i + 1),
      ));
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: segments),
    );
  }

  /// 跳转到面包屑指定层级（index 为段序号，0 = 根目录）
  void _jumpToLevel(int index) {
    if (index < 0 || index > _folderStack.length) return;
    if (index == _folderStack.length) return;
    final target = index == 0 ? null : _folderStack[index - 1];
    final menu = target == null ? FileApi.myRootUri : target.path;
    // 面包屑只会往上跳，所以永远是「向右翻」。这里一次可能跨好几层，
    // 被跳过的每一层都要让预览失效，否则父目录的格子会继续显示
    // 已经删掉的图片（以前只在「返回键」那条路径上做了失效）。
    _invalidateLeavingFolders(index);
    _changeDir(menu,
        dir: -1, apply: () => _folderStack.removeRange(index, _folderStack.length));
  }

  /// 离开 `from` 及其之后的所有目录：它们的「里面有什么」需要重新取。
  ///
  /// 只是清缓存（[FolderPreviewService.invalidate] 在格子不在屏幕上时不会
  /// 发请求），所以一次清几层也不会有额外开销。
  void _invalidateLeavingFolders(int from) {
    if (from < 0) return;
    for (var i = from; i < _folderStack.length; i++) {
      FolderPreviewService.instance.invalidate(_folderStack[i].path);
    }
  }

  /// 持久化面包屑栈（保存 {name, path} 列表，重启后恢复）
  Future<void> _saveFolderStack() {
    final data =
        _folderStack.map((e) => {'name': e.name, 'path': e.path}).toList();
    return SpUtils.setString('folderStack', jsonEncode(data));
  }

  /// 读取持久化的面包屑栈
  Future<List<FileItemModel>> _loadFolderStack() async {
    final raw = await SpUtils.getString('folderStack');
    if (raw.isEmpty) return [];
    try {
      final list = jsonDecode(raw) as List;
      return list.map((e) {
        final m = e as Map<String, dynamic>;
        return FileItemModel(
          type: 1,
          id: '',
          name: m['name']?.toString() ?? '',
          size: 0,
          path: m['path']?.toString() ?? '',
        );
      }).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _refresh() async {
    String menu = await SpUtils.getString('currentMenu');
    if (menu.isEmpty) menu = FileApi.myRootUri;
    // 下拉刷新：绕过列表缓存，成功后自动更新缓存
    try {
      final data = await FileApi.listFiles(menu,
          orderBy: _orderBy,
          orderDirection: _orderDirection,
          useCache: false);
      if (!mounted) return;
      final page = FileListPage.fromData(data);
      setState(() {
        currentList = page.items;
        _nextToken = page.nextToken;
        _totalItems = page.totalItems;
        _loadMoreFailed = false;
      });
      _warmThumbs();
    } catch (e) {
      _showLoadError(e);
    }
  }

  /// 加载下一页（滚动到底部时触发）
  ///
  /// Cloudreve V4 默认游标分页，翻页靠 [_nextToken]；末页时 [_nextToken]
  /// 为空串，直接短路。
  Future<void> _loadMore() async {
    if (_loadingMore || _dirLoading || !_hasMore || _loadMoreFailed) return;
    _loadingMore = true;
    try {
      String menu = await SpUtils.getString('currentMenu');
      if (menu.isEmpty) menu = FileApi.myRootUri;
      final data = await FileApi.listFiles(menu,
          orderBy: _orderBy,
          orderDirection: _orderDirection,
          nextPageToken: _nextToken,
          useCache: false);
      if (!mounted) return;
      final page = FileListPage.fromData(data,
          loadedBefore: currentList.length);
      setState(() {
        currentList = [...currentList, ...page.items];
        _nextToken = page.nextToken;
        _totalItems = page.totalItems;
        _loadMoreFailed = false;
      });
      _warmThumbs();
      // 服务端返回空页但仍有 token：防止无限续拉，视为末页
      if (page.items.isEmpty) {
        setState(() => _nextToken = '');
      }
    } catch (e) {
      // 续页失败不再弹 snackbar（下拉时连着弹，很吵）也不再自动重试，
      // 改成列表底部的「加载失败，点这里重试」
      _loadMoreFailedAt = DateTime.now();
      if (mounted) setState(() => _loadMoreFailed = true);
    } finally {
      _loadingMore = false;
    }
  }

  /// 手动重试续页（点页脚）
  void _retryLoadMore() {
    if (_loadingMore) return;
    setState(() => _loadMoreFailed = false);
    _loadMore();
  }

  /// 列表加载失败提示（如登录态失效 / 网络异常），不打断页面状态
  void _showLoadError(Object e) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(appSnack('加载失败：${errorText(e, '请下拉刷新重试')}'));
  }

  /// 滚动到底部时自动加载下一页
  ///
  /// 只在「确实能滚动」且滚到接近底部时才续页：列表短到无法滚动时
  /// [ScrollMetrics.extentAfter] 恒为 0，以前下拉刷新产生的每一条滚动通知
  /// 都会去打一次下一页接口，服务端扛不住就返回 503，界面一直弹
  /// 「加载更多失败」。现在短列表根本不会触发续页，失败后也停下自动重试。
  bool _onScroll(ScrollNotification n) {
    if (_dirLoading || _loadingMore || _loadMoreFailed) return false;
    if (n.metrics.maxScrollExtent <= 0) return false;
    if (n.metrics.extentAfter >= 400) return false;
    _loadMore();
    return false;
  }

  /// 设置排序字段并刷新
  void _setOrder(String field) {
    setState(() {
      _orderBy = field;
      if (field.isEmpty) _orderDirection = '';
    });
    _refresh();
  }

  /// 切换视图模式（全局生效并持久化）
  void _setGridView(bool grid) {
    setState(() => _isGridView = grid);
    SpUtils.setBool('gridView', grid);
  }

  /// 三态循环视图：列表→网格→画廊→列表
  void _cycleView() {
    switch (_currentView) {
      case _View.gallery:
        // 画廊 → 列表
        setState(() {
          _isGallery = false;
          _isGridView = false;
        });
        SpUtils.setBool('galleryView', false);
        SpUtils.setBool('gridView', false);
      case _View.grid:
        // 网格 → 画廊
        setState(() => _isGallery = true);
        SpUtils.setBool('galleryView', true);
      case _View.list:
        // 列表 → 网格
        _setGridView(true);
    }
  }

  /// 直接切到某个视图（底部「显示方式」里的三个选项）
  void _switchTo(_View v) {
    setState(() {
      _isGallery = v == _View.gallery;
      _isGridView = v != _View.list;
    });
    SpUtils.setBool('galleryView', v == _View.gallery);
    SpUtils.setBool('gridView', v != _View.list);
  }

  /// 视图与图标大小设置面板：
  /// 列表 / 网格 / 画廊三选一，网格和画廊下可以用滑块调图标大小。
  void _openViewSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheet) {
            final big = _isGridView || _isGallery;
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '显示方式',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: AppColors.ink,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        _viewChip(setSheet, _View.list,
                            Icons.view_list_outlined, '列表'),
                        const SizedBox(width: 10),
                        _viewChip(
                            setSheet, _View.grid, Icons.grid_view_outlined, '网格'),
                        const SizedBox(width: 10),
                        _viewChip(setSheet, _View.gallery,
                            Icons.photo_library_outlined, '画廊'),
                      ],
                    ),
                    if (big) ...[
                      const SizedBox(height: 18),
                      Row(
                        children: [
                          Text('图标大小',
                              style: TextStyle(
                                  fontSize: 13, color: AppColors.ink2)),
                          const Spacer(),
                          Text('${_tileExtent.round()}',
                              style: TextStyle(
                                  fontSize: 13, color: AppColors.ink3)),
                        ],
                      ),
                      SliderTheme(
                        data: SliderTheme.of(ctx).copyWith(
                          trackHeight: 3,
                          overlayShape:
                              const RoundSliderOverlayShape(overlayRadius: 14),
                        ),
                        child: Slider(
                          value: _tileExtent.clamp(62.0, 160.0),
                          min: 62,
                          max: 160,
                          divisions: 14,
                          activeColor: AppColors.primary,
                          onChanged: (v) {
                            setState(() => _tileExtent = v);
                            setSheet(() {});
                            SpUtils.setDouble('gridTileExtent', v);
                          },
                        ),
                      ),
                      Text(
                        '图标越大，一屏显示得越少；文件夹图标里会显示里面的图片',
                        style: TextStyle(fontSize: 11.5, color: AppColors.ink3),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _viewChip(
      StateSetter setSheet, _View v, IconData icon, String label) {
    final on = _currentView == v;
    return Expanded(
      child: GestureDetector(
        onTap: () {
          _switchTo(v);
          setSheet(() {});
        },
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: on ? AppColors.primarySoft : AppColors.bg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: on ? AppColors.primary : AppColors.line,
              width: on ? 1.5 : 1,
            ),
          ),
          child: Column(
            children: [
              Icon(icon,
                  size: 20, color: on ? AppColors.primary : AppColors.ink3),
              const SizedBox(height: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                  color: on ? AppColors.primary : AppColors.ink2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 拖动状态：本次拖动是否真的移动过手指。
  ///
  /// 长按之后「一动不动就松手」是原来的「进入多选」，只有真的拖了才算拖动，
  /// 两者的区分全靠这个标记（Draggable 的 onDragEnd 都会回调）。
  bool _dragMoved = false;

  /// 本次拖动累计移动的距离（像素）。
  ///
  /// 手指按在屏幕上几乎不可能完全静止，几百毫秒里飘 1~2px 是常态；
  /// 只看「有没有 onDragUpdate」会把这种微动当成拖动 —— 用户想长按进多选，
  /// 结果文件被拖起来、松手还可能落进某个文件夹里被移走。
  double _dragDistance = 0;

  /// 超过这个距离才算「真的在拖」
  static const double _dragThreshold = 14;

  /// 非多选态才允许拖动（多选态里长按是用来连选的）
  bool get _canDrag => !selectionMode;

  /// 文件行 / 格子的缩略图。图片、视频、音频、文档都会去取缩略图，
  /// 其它类型 GridThumb 内部自动回退成类型图标。
  Widget _thumb(FileItemModel obj, {double size = 44, double radius = 10}) {
    return GridThumb(
      key: ValueKey('thumb-${obj.path}-$size'),
      file: obj,
      size: size,
      borderRadius: radius,
    );
  }

  /// 拖动外壳：长按抓起 → 松手落在文件夹上就移动过去。
  ///
  /// 文件夹自己既是「可拖走的东西」，也是「可放进去的目标」，
  /// 所以先包 DragTarget 再包 LongPressDraggable。
  Widget _wrapDrag(FileItemModel obj, Widget child) {
    final body = obj.isDir ? _dropZone(obj, child) : child;
    if (!_canDrag) return body;
    return LongPressDraggable<FileItemModel>(
      data: obj,
      delay: const Duration(milliseconds: 650),
      hapticFeedbackOnStart: true,
      feedback: _dragFeedback(obj),
      childWhenDragging: Opacity(opacity: 0.35, child: body),
      // 650ms 才允许抓起：给「长按进多选」留足反应时间
      onDragStarted: () {
        _dragMoved = false;
        _dragDistance = 0;
      },
      onDragUpdate: (details) {
        _dragDistance += details.delta.distance;
        if (_dragDistance > _dragThreshold) _dragMoved = true;
      },
      onDragEnd: (details) {
        if (details.wasAccepted || _dragMoved) return;
        // 长按没挪动就松手：进入多选并选中这一项
        setSelectionMode(true);
        toggleSelect(obj);
      },
      child: body,
    );
  }

  /// 文件夹作为放置目标：有东西悬在上面时描边高亮
  Widget _dropZone(FileItemModel folder, Widget child) {
    return DragTarget<FileItemModel>(
      // 只有真的拖动过才接受放置：长按没挪动的松手不该移动文件
      onWillAcceptWithDetails: (d) => _dragMoved && _canDropInto(d.data, folder),
      onAcceptWithDetails: (d) => _dropInto(d.data, folder),
      builder: (context, candidate, rejected) {
        final hot = candidate.isNotEmpty;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          curve: Curves.easeOut,
          decoration: BoxDecoration(
            color: hot ? AppColors.primarySoft : Colors.transparent,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: hot ? AppColors.primary : Colors.transparent,
              width: 1.4,
            ),
          ),
          child: child,
        );
      },
    );
  }

  bool _canDropInto(FileItemModel src, FileItemModel folder) {
    if (!folder.isDir) return false;
    if (src.path == folder.path) return false;
    // 不能把文件夹塞进它自己的子目录里
    if (folder.path.startsWith('$src.path/')) return false;
    // 本来就在这个文件夹里，没必要动
    if (_parentOf(src.path) == folder.path) return false;
    return true;
  }

  String _parentOf(String path) {
    final i = path.lastIndexOf('/');
    return i <= 0 ? '/' : path.substring(0, i);
  }

  /// 拖到文件夹上松手 → 真正移动
  Future<void> _dropInto(FileItemModel src, FileItemModel folder) async {
    HapticFeedback.mediumImpact();
    try {
      await FileApi.moveOrCopyFiles([src.path], folder.path);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          appSnack('移动到「${folder.name}」失败：${errorText(e, '未知错误')}'));
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(appSnack('已把「${src.name}」移到「${folder.name}」'));
    await _refresh();
  }

  /// 跟着手指走的小卡片（不用缩略图，避免拖动期间再发缩略图请求）
  Widget _dragFeedback(FileItemModel obj) {
    return Material(
      color: Colors.transparent,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 220),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.primary, width: 1.2),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: .12),
              blurRadius: 14,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(FileType.getIconByTypeAndName(obj.type, obj.name),
                size: 18,
                color: FileType.getColorByValue(obj.type, obj.name)),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                obj.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: AppColors.ink),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 列表视图项（外壳只负责拖动，内容在 _listItemInner）
  Widget _buildListItem(BuildContext context, int index) =>
      _wrapDrag(currentList[index], _listItemInner(currentList[index]));

  Widget _listItemInner(FileItemModel obj) {
    final isSelected = selectionMode && selected.contains(obj);
    return ItemEnter(
      child: FileRow(
      type: obj.type,
      name: obj.name,
      meta: _metaOf(obj),
      selected: isSelected,
      leading: selectionMode
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                GestureDetector(
                  onTap: () => toggleSelect(obj),
                  child: RoundCheck(on: isSelected),
                ),
                const SizedBox(width: 12),
                _thumb(obj),
              ],
            )
          // 列表里也画真实缩略图（图片/视频/音频/文档），其它类型自动回退图标
          : _thumb(obj),
      trailing: selectionMode
          ? null
          : Icon(Icons.chevron_right, size: 20, color: AppColors.ink3),
      onTap: () {
        if (selectionMode) {
          toggleSelect(obj);
        } else {
          _openFile(obj);
        }
      },
      // 可拖动时长按交给 LongPressDraggable；长按不动松手仍会进多选
      onLongPress: _canDrag
          ? null
          : (details) {
              if (!selectionMode) {
                setSelectionMode(true);
              }
              toggleSelect(obj);
            },
      ),
    );
  }

  /// 网格视图项（外壳只负责拖动，内容在 _gridItemInner）
  Widget _buildGridItem(BuildContext context, int index) =>
      _wrapDrag(currentList[index], _gridItemInner(currentList[index]));

  Widget _gridItemInner(FileItemModel obj) {
    final isSelected = selectionMode && selected.contains(obj);
    return ItemEnter(
      child: GestureDetector(
        onLongPressStart: _canDrag
            ? null
            : (details) {
                if (!selectionMode) {
                  setSelectionMode(true);
                }
                toggleSelect(obj);
              },
        onTap: () {
          if (selectionMode) {
            toggleSelect(obj);
          } else {
            _openFile(obj);
          }
        },
        child: Container(
          decoration: BoxDecoration(
            color: isSelected ? AppColors.primarySoft : Colors.transparent,
            borderRadius: BorderRadius.circular(16),
          ),
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Stack(
                children: [
                  GridThumb(
                    key: ValueKey(obj.path),
                    file: obj,
                    size: _thumbSide,
                    borderRadius: 14,
                  ),
                  if (selectionMode)
                    Positioned(
                      right: -2,
                      top: -2,
                      child: RoundCheck(on: isSelected),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                obj.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 12, color: AppColors.ink, height: 1.3),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 画廊项（外壳只负责拖动，内容在 _galleryItemInner）
  Widget _buildGalleryItem(FileItemModel obj) =>
      _wrapDrag(obj, _galleryItemInner(obj));

  Widget _galleryItemInner(FileItemModel obj) {
    final isSelected = selectionMode && selected.contains(obj);
    return LayoutBuilder(
      builder: (context, constraints) {
        final tile = constraints.maxWidth;
        return GestureDetector(
          onLongPressStart: _canDrag
              ? null
              : (details) {
                  if (!selectionMode) {
                    setSelectionMode(true);
                  }
                  toggleSelect(obj);
                },
          onTap: () {
            if (selectionMode) {
              toggleSelect(obj);
            } else {
              _openFile(obj);
            }
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(
                color: AppColors.surface,
                child: GridThumb(
                    key: ValueKey(obj.path),
                    file: obj,
                    size: tile,
                    borderRadius: 0),
              ),
              // 视频小播放角标
              if (FileType.isVideo(obj.type, obj.name))
                Positioned(
                  right: 6,
                  bottom: 6,
                  child: Container(
                    padding: const EdgeInsets.all(3),
                    decoration: const BoxDecoration(
                      color: Colors.black54,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.play_arrow,
                        size: 14, color: Colors.white),
                  ),
                ),
              // 多选勾选与选中高亮
              if (selectionMode)
                Positioned(
                  left: 6,
                  top: 6,
                  child: RoundCheck(on: isSelected),
                ),
              if (isSelected)
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: AppColors.primary.withValues(alpha: 0.22),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  String _metaOf(FileItemModel obj) {
    if (obj.isDir) {
      return '文件夹 · ${_formatTime(obj.updatedAt)}';
    }
    return '${formatBytes(obj.size)} · ${_formatTime(obj.updatedAt)}';
  }

  /// 打开文件（文件夹进入，文件预览；音频进入播放页）
  void _openFile(FileItemModel obj) {
    if (obj.isDir) {
      inDir(obj);
      return;
    }
    if (FileType.isAudio(obj.type, obj.name)) {
      // 音频：以全站音频库为播放列表，定位到当前歌曲开始播放
      AudioPlayerService.instance.playFromLibrary(obj);
      Navigator.push(
        context,
        AppSlideRoute(
            builder: (_) => AppPageSurface(
                child: const AudioPlayerPage())),
      );
      return;
    }
    // TXT 走独立的编辑器 / 阅读器（先选打开方式）
    if (TxtOpen.isTxt(obj)) {
      TxtOpen.open(context, obj).then((changed) {
        if (changed && mounted) _refresh();
      });
      return;
    }
    _openPreview(obj);
  }

  /// 打开文件预览（传入同目录列表以支持左右滑动切换；删除后返回刷新）
  Future<void> _openPreview(FileItemModel obj) async {
    final refreshed = await Navigator.push<bool?>(
      context,
      PreviewPage.route(
        fileUri: obj.path,
        fileName: obj.name,
        siblings: currentList,
        initialIndex: currentList.indexOf(obj),
      ),
    );
    if (refreshed == true && mounted) _refresh();
  }

  /// 批量压缩为 ZIP
  Future<void> _batchCompress() async {
    final items = selected.toList();
    exitSelection();
    await onCompress(items);
  }

  /// 当前选中的条目是否**全部**已被排除在分类之外
  bool get _allSelectedHidden {
    if (selected.isEmpty) return false;
    return selected.every((e) => CategoryFilter.instance.isHiddenUri(e.path));
  }

  /// 低频操作弹窗：压缩 / 解压
  void showMoreActions() {
    final hasArchive = selected.any((e) => _isArchiveFile(e.name));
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
              Text(
                '更多操作',
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink3),
              ),
              const SizedBox(height: 12),
              _QuickAction(
                icon: Icons.drive_file_rename_outline,
                color: AppColors.primary,
                bg: AppColors.primarySoft,
                label: '重命名',
                onTap: () {
                  Navigator.pop(ctx);
                  batchRename(selected.toList());
                },
              ),
              _QuickAction(
                icon: Icons.archive_outlined,
                color: FileType.DOC.fg,
                bg: FileType.DOC.bg,
                label: '压缩为 ZIP',
                onTap: () {
                  Navigator.pop(ctx);
                  _batchCompress();
                },
              ),
              if (hasArchive)
                _QuickAction(
                  icon: Icons.unarchive_outlined,
                  color: FileType.AUDIO.fg,
                  bg: FileType.AUDIO.bg,
                  label: '解压',
                  onTap: () {
                    Navigator.pop(ctx);
                    _batchExtract();
                  },
                ),
              _QuickAction(
                icon: Icons.info_outline,
                color: AppColors.info,
                bg: AppColors.infoBg,
                label: '详情',
                onTap: () {
                  Navigator.pop(ctx);
                  if (selected.length != 1) {
                    if (!mounted) return;
                    ScaffoldMessenger.of(context)
                        .showSnackBar(appSnack('详情仅支持选择单个文件'));
                    return;
                  }
                  final obj = selected.first;
                  showFileDetailSheet(context, obj.path, obj.name);
                },
              ),
              // 分类里不显示：只影响「分类」页的列表，存储页照常可见
              _QuickAction(
                icon: _allSelectedHidden
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
                color: AppColors.ink2,
                bg: AppColors.primarySoft,
                label: _allSelectedHidden ? '在分类中显示回来' : '不在分类里显示',
                onTap: () async {
                  Navigator.pop(ctx);
                  final uris = selected.map((e) => e.path).toList();
                  final wasHidden = _allSelectedHidden;
                  if (wasHidden) {
                    await CategoryFilter.instance.show(uris);
                  } else {
                    await CategoryFilter.instance.hide(uris);
                  }
                  if (!mounted) return;
                  exitSelection();
                  ScaffoldMessenger.of(context).showSnackBar(appSnack(wasHidden
                      ? '已在分类中恢复 ${uris.length} 项'
                      : '已把 ${uris.length} 项从分类里隐藏'));
                },
              ),
              if (CategoryFilter.instance.hasAny)
                _QuickAction(
                  icon: Icons.restore,
                  color: AppColors.warning,
                  bg: AppColors.primarySoft,
                  label:
                      '清空隐藏清单（${CategoryFilter.instance.hidden.length}）',
                  onTap: () async {
                    Navigator.pop(ctx);
                    final n = CategoryFilter.instance.hidden.length;
                    await CategoryFilter.instance.clear();
                    if (!mounted) return;
                    ScaffoldMessenger.of(context)
                        .showSnackBar(appSnack('已恢复全部 $n 项'));
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 批量解压（选中的压缩包解压到当前目录）
  Future<void> _batchExtract() async {
    final archives =
        selected.where((e) => _isArchiveFile(e.name)).toList();
    if (archives.isEmpty) return;
    final confirmed = await showConfirmDialog(
        '解压', '确定将选中的 ${archives.length} 个压缩包解压到所选目录吗？');
    if (confirmed != true) return;
    final dir = await SpUtils.getString('currentMenu');
    if (!mounted) return;
    // 选择解压目标目录（默认当前目录）
    final pick = await FolderPicker.pick(
      context,
      startUri: dir.isEmpty ? FileApi.myRootUri : dir,
      allowCopy: false,
      title: '解压到',
      confirmLabel: '解压到此',
    );
    if (pick == null) return;
    exitSelection();
    for (final obj in archives) {
      try {
        final task = await WorkflowApi.extractArchive(obj.path, pick.uri);
        final id = task['id']?.toString() ?? '';
        WorkflowTaskManager.instance.track(id, '解压 ${obj.name}');
      } catch (_) {}
    }
    _refresh();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
        appSnack('已创建解压任务，后台处理中，完成后将通知你'));
  }

  /// 是否为可解压的压缩包
  bool _isArchiveFile(String name) {
    final dot = name.lastIndexOf('.');
    if (dot == -1 || dot == name.length - 1) return false;
    return const {'zip', '7z', 'rar'}
        .contains(name.substring(dot + 1).toLowerCase());
  }

  /// 轮询后台任务直到完成（超时返回 false）
  Future<bool> _pollTask(String id, {int timeoutSeconds = 120}) async {
    final deadline = DateTime.now().add(Duration(seconds: timeoutSeconds));
    while (DateTime.now().isBefore(deadline)) {
      await Future.delayed(const Duration(seconds: 2));
      try {
        final task = await WorkflowApi.findTaskById(id);
        if (task == null) continue;
        final status = task['status']?.toString() ?? '';
        if (status == 'completed') return true;
        if (status == 'error' || status == 'failed' || status == 'cancelled') {
          return false;
        }
      } catch (_) {}
    }
    return false;
  }

  String _formatTime(String? time) {
    if (time == null || time.isEmpty) return '';
    final dt = DateTime.tryParse(time);
    if (dt == null) return '';
    final local = dt.toLocal();
    return '${local.month.toString().padLeft(2, '0')}/${local.day.toString().padLeft(2, '0')}';
  }

  /// 文件夹打包下载：服务器压缩为 zip → 任务完成后自动下载
  Future<void> _downloadFolder(FileItemModel obj) async {
    final confirmed = await showConfirmDialog(
        '打包下载', '将「${obj.name}」压缩为 zip 后自动下载到本地？');
    if (confirmed != true) return;
    final dir = await SpUtils.getString('currentMenu');
    if (dir.isEmpty) return;
    final zipUri = '$dir/${Uri.encodeComponent('${obj.name}.zip')}';
    try {
      final task = await WorkflowApi.createArchive([obj.path], zipUri);
      final taskId = task['id']?.toString() ?? '';
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('已创建打包任务，完成后将自动开始下载'));
      if (taskId.isNotEmpty) {
        final ok = await _pollTask(taskId);
        if (!mounted) return;
        if (!ok) {
          ScaffoldMessenger.of(context)
              .showSnackBar(appSnack('打包失败，请稍后重试'));
          return;
        }
      }
      final url = await FileApi.getDownloadUrl(zipUri);
      DownloadManager.instance.startDownload('${obj.name}.zip', url, sourceUri: zipUri);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('开始下载 ${obj.name}.zip'));
      _refresh();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('打包下载失败：$e'));
    }
  }

  /// 压缩为 ZIP（单个或批量，可选输出目录）
  Future<void> onCompress(List<FileItemModel> items) async {
    final dir = await SpUtils.getString('currentMenu');
    if (!mounted) return;
    final pick = await FolderPicker.pick(
      context,
      startUri: dir.isEmpty ? FileApi.myRootUri : dir,
      allowCopy: false,
      title: '压缩到',
      confirmLabel: '压缩到此',
    );
    if (pick == null) return;
    var name = await showInputDialog('压缩为 ZIP', '压缩包名称',
        initial: 'archive.zip');
    if (name == null || name.isEmpty) return;
    if (!name.toLowerCase().endsWith('.zip')) name = '$name.zip';
    final dst = '${pick.uri}/${Uri.encodeComponent(name)}';
    try {
      final task = await WorkflowApi.createArchive(
          items.map((e) => e.path).toList(), dst);
      final id = task['id']?.toString() ?? '';
      WorkflowTaskManager.instance.track(id, '压缩 $name');
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('压缩任务创建失败：$e'));
      return;
    }
    _refresh();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(appSnack('已创建压缩任务，后台处理中，完成后将通知你'));
  }

  /// 新建文件夹
  void onCreateFolder() async {
    final name = await showInputDialog('新建文件夹', '文件夹名称');
    if (name == null || name.isEmpty) return;
    final menu = await SpUtils.getString('currentMenu');
    if (menu.isEmpty) return;
    try {
      await FileApi.createFolder(menu, name);
    } catch (e) {
      // 网络 / 业务失败：明确提示，避免「已创建」但实际未创建
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('新建文件夹失败：${errorText(e, '未知错误')}'));
      return;
    }
    _refresh();
  }

  /// 上传文件（后台静默，任务进入「传输」页，不阻塞操作）
  /// 先选来源：本机媒体（相册 / 视频 / 音频，直接看缩略图挑）或文件管理
  void onUpload() async {
    final menu = await SpUtils.getString('currentMenu');
    if (menu.isEmpty) return;
    final source = await _askUploadSource();
    if (source == null) return;

    final picked = <({String name, String path, int size})>[];
    if (source == 'media') {
      final res = await Navigator.push<List<LocalMediaPick>>(
        context,
        MaterialPageRoute(builder: (_) => const LocalMediaPage()),
      );
      if (res == null || res.isEmpty) return;
      for (final f in res) {
        picked.add((name: f.name, path: f.path, size: f.size));
      }
    } else {
      final res = await FilePicker.platform
          .pickFiles(allowMultiple: true, withData: false);
      if (res == null || res.files.isEmpty) return;
      for (final f in res.files) {
        final path = f.path;
        if (path == null) continue;
        picked.add((name: f.name, path: path, size: f.size));
      }
    }
    if (picked.isEmpty || !mounted) return;

    var added = 0;
    for (final f in picked) {
      final uri = '$menu/${Uri.encodeComponent(f.name)}';
      UploadManager.instance.startUpload(
        name: f.name,
        uri: uri,
        sourcePath: f.path,
        size: f.size,
      );
      added++;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(appSnack('已添加 $added 个上传任务，可在「传输」页查看进度'));
  }

  /// 选择上传来源：本机媒体 / 文件管理
  Future<String?> _askUploadSource() {
    return showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(pagePad, 10, pagePad, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 4),
              const SheetHandle(),
              const SizedBox(height: 14),
              Text('上传到当前目录',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.ink3)),
              const SizedBox(height: 10),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading:
                    Icon(Icons.photo_library_outlined, color: AppColors.primary),
                title: const Text('本机媒体（照片 / 视频 / 音频）'),
                subtitle: const Text('按缩略图挑选，无需在文件夹里翻',
                    style: TextStyle(fontSize: 11.5)),
                onTap: () => Navigator.pop(ctx, 'media'),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.folder_open_outlined, color: AppColors.ink2),
                title: const Text('文件管理'),
                subtitle: const Text('选任意文件 / 文档',
                    style: TextStyle(fontSize: 11.5)),
                onTap: () => Navigator.pop(ctx, 'files'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 新建文件（创建空文本文件）
  void onCreateFile() async {
    final name = await showInputDialog('新建文件', '文件名（如：笔记.txt）',
        initial: '新建文件.txt');
    if (name == null || name.isEmpty) return;
    final menu = await SpUtils.getString('currentMenu');
    if (menu.isEmpty) return;
    final uri = '$menu/${Uri.encodeComponent(name)}';
    try {
      await FileApi.updateFileContent(uri, '');
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('新建文件失败：$e'));
      return;
    }
    _refresh();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(appSnack('已创建「$name」'));
  }

  /// 离线下载：服务器后台下载链接到当前目录
  Future<void> _offlineDownload() async {
    final dir = await SpUtils.getString('currentMenu');
    if (dir.isEmpty) return;
    if (!mounted) return;
    final created = await showCreateRemoteDownloadDialog(
      context,
      startUri: dir,
    );
    // 创建成功后刷新列表（新文件会出现在当前目录）
    if (created && mounted) _refresh();
  }

  /// 保持页面状态
  @override
  bool get wantKeepAlive => true;
}

/// 面包屑段（可点击跳转；当前层级为高亮不可点）
class _BreadcrumbSegment extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback? onTap;

  const _BreadcrumbSegment({
    required this.label,
    this.active = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        // 所有段（含选中态胶囊）水平内边距一律归零，保证面包屑与
        // 标题、「全部文件」等统计行保持同一左对齐边距，全页面无错位
        padding: const EdgeInsets.symmetric(vertical: 5),
        decoration: active
            ? BoxDecoration(
                color: AppColors.primarySoft.withValues(alpha: 0.8),
                borderRadius: BorderRadius.circular(999),
              )
            : null,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 15,
            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            color: active ? AppColors.primary : AppColors.ink2,
          ),
        ),
      ),
    );
  }
}

/// 快捷操作行
class _QuickAction extends StatelessWidget {
  final IconData icon;
  final Color color;
  final Color bg;
  final String label;
  final VoidCallback onTap;

  const _QuickAction({
    required this.icon,
    required this.color,
    required this.bg,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, size: 21, color: color),
            ),
            const SizedBox(width: 14),
            Text(
              label,
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: AppColors.ink),
            ),
          ],
        ),
      ),
    );
  }
}
