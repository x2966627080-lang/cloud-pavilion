import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:cloudpavilion/config/AppPageSurface.dart';
import 'package:cloudpavilion/config/AppTheme.dart';
import 'package:cloudpavilion/config/AppWidgets.dart';
import 'package:cloudpavilion/enums/FileType.dart';
import 'package:cloudpavilion/model/DownloadTaskModel.dart';
import 'package:cloudpavilion/model/UploadTaskModel.dart';
import 'package:cloudpavilion/page/tools/OfflineDownloadPage.dart';
import 'package:cloudpavilion/util/AppBack.dart';
import 'package:cloudpavilion/util/AppRoute.dart';
import 'package:cloudpavilion/util/DownloadManager.dart';
import 'package:cloudpavilion/util/LocalFileActions.dart';
import 'package:cloudpavilion/util/SpUtils.dart';
import 'package:cloudpavilion/util/UploadManager.dart';

/// 传输页（本地下载 + 后台上传任务）
class Download extends StatefulWidget {
  Download({super.key});

  @override
  State<Download> createState() => _DownloadState();
}

class _DownloadState extends State<Download>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;

  /// 列表排序：true = 升序（先添加的在前），false = 降序（最新的在前）
  bool _asc = true;

  /// 多选状态（下载 / 上传任务共用一个集合，按对象身份区分）
  bool _selecting = false;
  final Set<Object> _sel = {};

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _loadSort();
    // 全局返回键 / 侧滑返回：多选时先退出多选，而不是一路退回存储根目录
    AppBack.registerTab(2, _handleBack);
  }

  /// 返回键处理：多选状态下消化掉这次返回
  bool _handleBack() {
    if (!_selecting && _sel.isEmpty) return false;
    _exitSelect();
    return true;
  }

  Future<void> _loadSort() async {
    final asc = await SpUtils.getBool('transferAsc');
    if (!mounted) return;
    setState(() => _asc = asc);
  }

  @override
  void dispose() {
    AppBack.unregisterTab(2);
    _tabController.dispose();
    super.dispose();
  }

  /// 切换升序 / 降序（按任务添加顺序；设置会记住）
  void _toggleSort() {
    setState(() => _asc = !_asc);
    SpUtils.setBool('transferAsc', _asc);
    SmartDialog.showToast(_asc ? '按添加顺序：最早在前' : '按添加顺序：最新在前');
  }

  /// 一键停止所有进行中的任务（下载 + 上传，可稍后续传）
  Future<void> _stopAll() async {
    final ds = DownloadManager.instance.tasks
        .where((t) => t.status == DownloadStatus.downloading)
        .toList();
    final us = UploadManager.instance.tasks
        .where((t) => t.status == UploadStatus.uploading)
        .toList();
    if (ds.isEmpty && us.isEmpty) {
      SmartDialog.showToast('当前没有进行中的任务');
      return;
    }
    final yes = await showAppConfirm(
      context: context,
      title: '停止全部任务',
      content: '将暂停 ${ds.length} 个下载、${us.length} 个上传。\n'
          '进度会保留在本地，之后可以逐个「继续」。',
      confirmText: '全部停止',
      danger: true,
    );
    if (!yes) return;
    for (final t in ds) {
      DownloadManager.instance.cancel(t);
    }
    for (final t in us) {
      UploadManager.instance.cancel(t);
    }
    SmartDialog.showToast('已停止 ${ds.length + us.length} 个任务');
  }

  /// 长按任务 → 进入多选
  void _enterSelect(Object task) {
    setState(() {
      _selecting = true;
      _sel
        ..clear()
        ..add(task);
    });
  }

  void _toggleTask(Object task) {
    setState(() {
      if (_sel.contains(task)) {
        _sel.remove(task);
      } else {
        _sel.add(task);
      }
      if (_sel.isEmpty) _selecting = false;
    });
  }

  void _exitSelect() {
    if (!_selecting && _sel.isEmpty) return;
    setState(() {
      _selecting = false;
      _sel.clear();
    });
  }

  /// 全选当前标签页里的所有任务
  void _selectAll() {
    final List<Object> all = _tabController.index == 0
        ? List<Object>.of(DownloadManager.instance.tasks)
        : List<Object>.of(UploadManager.instance.tasks);
    setState(() {
      _selecting = true;
      _sel
        ..clear()
        ..addAll(all);
    });
  }

  /// 批量分享：下载任务给本地文件，上传任务给源文件
  Future<void> _batchShare() async {
    final items = <({String path, String name})>[];
    for (final t in _sel) {
      if (t is DownloadTaskModel && t.status == DownloadStatus.finished) {
        items.add((path: resolveLocalPath(t.savePath), name: t.name));
      } else if (t is UploadTaskModel &&
          t.status == UploadStatus.finished &&
          File(t.sourcePath).existsSync()) {
        items.add((path: t.sourcePath, name: t.name));
      }
    }
    if (items.isEmpty) {
      SmartDialog.showToast('选中的任务里没有可分享的文件');
      return;
    }
    final err = await LocalFileActions.shareMany(items);
    if (err != null) SmartDialog.showToast(err);
    _exitSelect();
  }

  /// 批量停止（只针对进行中的任务）
  void _batchStop() {
    var n = 0;
    for (final t in List<Object>.of(_sel)) {
      if (t is DownloadTaskModel && t.status == DownloadStatus.downloading) {
        DownloadManager.instance.cancel(t);
        n++;
      } else if (t is UploadTaskModel && t.status == UploadStatus.uploading) {
        UploadManager.instance.cancel(t);
        n++;
      }
    }
    _exitSelect();
    SmartDialog.showToast(n > 0 ? '已停止 $n 个任务' : '选中的任务都不在进行中');
  }

  /// 批量删除：下载完成的连本地文件一起删，其余只移除记录
  Future<void> _batchDelete() async {
    final n = _sel.length;
    final yes = await showAppConfirm(
      context: context,
      title: '删除 $n 项',
      content: '已完成的任务会**删除手机里的文件**，未完成的只移除记录；\n'
          '云端文件不受影响。此操作不可恢复。',
      confirmText: '删除',
      danger: true,
    );
    if (!yes) return;
    for (final t in List<Object>.of(_sel)) {
      if (t is DownloadTaskModel) {
        if (t.status == DownloadStatus.finished) {
          await DownloadManager.instance.deleteWithFile(t);
        } else {
          await DownloadManager.instance.remove(t);
        }
      } else if (t is UploadTaskModel) {
        await UploadManager.instance.remove(t);
      }
    }
    _exitSelect();
    SmartDialog.showToast('已删除 $n 项');
  }

  /// 下拉刷新：重新触发下载 / 上传列表重建
  /// （本地任务实时更新，无需网络请求，仅重绘 UI）
  Future<void> _refresh() async {
    DownloadManager.instance.notifyListeners();
    UploadManager.instance.notifyListeners();
  }

  /// 弹出「并行上传数量」设置弹窗（参考网页版的并发设置，1~20）
  void _showConcurrencySheet() {
    var value = UploadManager.instance.maxConcurrent;
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AppDialogCard(
          header: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '并行上传数量',
                style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink),
              ),
              const SizedBox(height: 5),
              Text(
                '同时上传的任务数（1~20），调大可加快队列进度',
                style: TextStyle(fontSize: 12.5, color: AppColors.ink3),
              ),
            ],
          ),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '$value 个',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: AppColors.primary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              Slider(
                value: value.toDouble(),
                min: 1,
                max: 100,
                divisions: 99,
                label: '$value',
                activeColor: AppColors.primary,
                inactiveColor: AppColors.line,
                onChanged: (v) => setState(() => value = v.toInt()),
              ),
            ],
          ),
          actions: [
            AppDialogButton(
              label: '取消',
              onPressed: () => Navigator.pop(ctx),
            ),
            AppDialogButton(
              label: '保存',
              primary: true,
              onPressed: () {
                UploadManager.instance.setMaxConcurrent(value);
                Navigator.pop(ctx);
              },
            ),
          ],
        ),
      ),
    );
  }

  /// 多选操作条：全选 / 分享 / 停止 / 删除 / 取消
  Widget _buildSelectionBar() {
    return SafeArea(
      top: false,
      child: Container(
        color: AppColors.surface,
        padding: const EdgeInsets.fromLTRB(pagePad, 8, pagePad, 8),
        child: Row(
          children: [
            Text('已选 ${_sel.length} 项',
                style: TextStyle(fontSize: 13, color: AppColors.ink2)),
            const Spacer(),
            TextButton(onPressed: _selectAll, child: const Text('全选')),
            _BarAction(icon: Icons.share_outlined, label: '分享', onTap: _batchShare),
            _BarAction(icon: Icons.pause_circle_outline, label: '停止', onTap: _batchStop),
            _BarAction(
                icon: Icons.delete_outline,
                label: '删除',
                danger: true,
                onTap: _batchDelete),
            TextButton(onPressed: _exitSelect, child: const Text('取消')),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 订阅主题：深浅色切换时重建页面与任务行图标配色
    Theme.of(context);
    return Scaffold(
      backgroundColor: AppColors.bg,
      bottomNavigationBar: _selecting ? _buildSelectionBar() : null,
      body: Column(
        children: [
          HeaderBand(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: pagePad),
              child: PageHeader(
                title: '传输',
                subtitle: '下载与上传任务一览',
                actions: [
                  // 列表排序：升序 / 降序（按添加顺序）
                  IconTile(
                    icon: _asc ? Icons.arrow_upward : Icons.arrow_downward,
                    onTap: _toggleSort,
                  ),
                  // 一键停止所有进行中的任务
                  IconTile(
                    icon: Icons.stop_circle_outlined,
                    onTap: _stopAll,
                  ),
                  // 并行上传数量设置（像网页版一样可自定义并发）
                  IconTile(
                    icon: Icons.speed_outlined,
                    onTap: _showConcurrencySheet,
                  ),
                  // 离线下载：服务器后台下载链接到云盘（任务列表页）
                  IconTile(
                    icon: Icons.cloud_download_outlined,
                    onTap: () => Navigator.push(
                      context,
                      AppRoute(
                          builder: (_) => const AppPageSurface(
                              child: OfflineDownloadPage())),
                    ),
                  ),
                ],
              ),
            ),
          ),
          // 计数徽标 + 选中高亮：监听任务状态与标签切换，轻量刷新不重建整页
          ListenableBuilder(
            listenable: Listenable.merge([
              DownloadManager.instance,
              UploadManager.instance,
              _tabController,
            ]),
            builder: (context, _) {
              final activeD = DownloadManager.instance.tasks
                  .where((t) => t.status == DownloadStatus.downloading)
                  .length;
              final activeU = UploadManager.instance.tasks
                  .where((t) => t.status == UploadStatus.uploading)
                  .length;
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: pagePad),
                child: _Segmented(
                  labels: const ['下载', '上传'],
                  counts: ['$activeD', '$activeU'],
                  index: _tabController.index,
                  onChanged: (i) {
                    if (_selecting) _exitSelect();
                    _tabController.index = i;
                  },
                ),
              );
            },
          ),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _DownloadTab(
                  onRefresh: _refresh,
                  asc: _asc,
                  selecting: _selecting,
                  isSelected: (t) => _sel.contains(t),
                  onToggle: _toggleTask,
                  onLongPress: _enterSelect,
                ),
                _UploadTab(
                  onRefresh: _refresh,
                  asc: _asc,
                  selecting: _selecting,
                  isSelected: (t) => _sel.contains(t),
                  onToggle: _toggleTask,
                  onLongPress: _enterSelect,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 下载任务 Tab：仅监听下载任务变化，独立刷新
class _DownloadTab extends StatefulWidget {
  final Future<void> Function() onRefresh;
  final bool asc;
  final bool selecting;
  final bool Function(Object t) isSelected;
  final void Function(Object t) onToggle;
  final void Function(Object t) onLongPress;

  const _DownloadTab({
    required this.onRefresh,
    required this.asc,
    required this.selecting,
    required this.isSelected,
    required this.onToggle,
    required this.onLongPress,
  });

  @override
  State<_DownloadTab> createState() => _DownloadTabState();
}

class _DownloadTabState extends State<_DownloadTab>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    Theme.of(context);
    // 主题切换时强制重建：EmptyState 的配色由 AppColors 静态令牌计算，
    // 若不复建会在切换瞬间残留旧主题颜色（文字变淡等错乱）
    final brightness = Theme.of(context).brightness;
    return ListenableBuilder(
      key: ValueKey(brightness),
      listenable: DownloadManager.instance,
      builder: (context, _) {
        // 升序 = 原列表顺序（先添加的在前），降序 = 反转（最新的在前）
        final _allD = DownloadManager.instance.tasks;
        final tasks =
            widget.asc ? List<DownloadTaskModel>.of(_allD) : _allD.reversed.toList();
        return RefreshIndicator(
          onRefresh: widget.onRefresh,
          child: tasks.isEmpty
              // 空列表也可下拉刷新：用可滚动容器承载空状态
              ? ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  children: const [
                    SizedBox(height: 150),
                    EmptyState(
                      icon: Icons.download_for_offline_outlined,
                      title: '暂无下载任务',
                      subtitle: '从「存储」页选择文件即可开始下载',
                    ),
                  ],
                )
              : ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(pagePad, 14, pagePad, 20),
                  children: [
                    for (final t in tasks.where((t) =>
                        t.status == DownloadStatus.downloading))
                      _DownloadRow(
                        task: t,
                        selecting: widget.selecting,
                        selected: widget.isSelected(t),
                        onLongPress: () => widget.onLongPress(t),
                        onToggle: () => widget.onToggle(t),
                      ),
                    if (tasks.any((t) =>
                            t.status == DownloadStatus.downloading) &&
                        tasks.any(
                            (t) => t.status != DownloadStatus.downloading))
                      const SizedBox(height: 6),
                    if (tasks
                        .any((t) => t.status != DownloadStatus.downloading)) ...[
                      SectionHeader(
                        title: '已完成',
                        count:
                            '${tasks.where((t) => t.status != DownloadStatus.downloading).length}',
                        trailing: _ClearButton(
                          onTap: () => DownloadManager.instance.clearFinished(),
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (final t in tasks.where((t) =>
                          t.status != DownloadStatus.downloading))
                        _DownloadRow(
                          task: t,
                          selecting: widget.selecting,
                          selected: widget.isSelected(t),
                          onLongPress: () => widget.onLongPress(t),
                          onToggle: () => widget.onToggle(t),
                        ),
                    ],
                  ],
                ),
        );
      },
    );
  }
}

/// 上传任务 Tab：仅监听上传任务变化，独立刷新
class _UploadTab extends StatefulWidget {
  final Future<void> Function() onRefresh;
  final bool asc;
  final bool selecting;
  final bool Function(Object t) isSelected;
  final void Function(Object t) onToggle;
  final void Function(Object t) onLongPress;

  const _UploadTab({
    required this.onRefresh,
    required this.asc,
    required this.selecting,
    required this.isSelected,
    required this.onToggle,
    required this.onLongPress,
  });

  @override
  State<_UploadTab> createState() => _UploadTabState();
}

class _UploadTabState extends State<_UploadTab>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    Theme.of(context);
    // 主题切换时强制重建，避免 EmptyState 残留旧主题配色
    final brightness = Theme.of(context).brightness;
    return ListenableBuilder(
      key: ValueKey(brightness),
      listenable: UploadManager.instance,
      builder: (context, _) {
        final _allU = UploadManager.instance.tasks;
        final tasks =
            widget.asc ? List<UploadTaskModel>.of(_allU) : _allU.reversed.toList();
        return RefreshIndicator(
          onRefresh: widget.onRefresh,
          child: tasks.isEmpty
              // 空列表也可下拉刷新：用可滚动容器承载空状态
              ? ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  children: const [
                    SizedBox(height: 150),
                    EmptyState(
                      icon: Icons.file_upload_outlined,
                      title: '暂无上传任务',
                      subtitle: '从「存储」页点击上传即可开始',
                    ),
                  ],
                )
              : ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(pagePad, 14, pagePad, 20),
                  children: [
                    for (final t in tasks.where(
                        (t) => t.status == UploadStatus.uploading))
                      _UploadRow(
                        task: t,
                        selecting: widget.selecting,
                        selected: widget.isSelected(t),
                        onLongPress: () => widget.onLongPress(t),
                        onToggle: () => widget.onToggle(t),
                      ),
                    if (tasks.any(
                            (t) => t.status == UploadStatus.uploading) &&
                        tasks.any(
                            (t) => t.status != UploadStatus.uploading))
                      const SizedBox(height: 6),
                    if (tasks.any(
                        (t) => t.status != UploadStatus.uploading)) ...[
                      SectionHeader(
                        title: '已完成',
                        count:
                            '${tasks.where((t) => t.status != UploadStatus.uploading).length}',
                        trailing: _ClearButton(
                          onTap: () => UploadManager.instance.clearFinished(),
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (final t in tasks.where(
                          (t) => t.status != UploadStatus.uploading))
                        _UploadRow(
                          task: t,
                          selecting: widget.selecting,
                          selected: widget.isSelected(t),
                          onLongPress: () => widget.onLongPress(t),
                          onToggle: () => widget.onToggle(t),
                        ),
                    ],
                  ],
                ),
        );
      },
    );
  }
}

// -----------------------------------------------------------------------------
// 任务行
// -----------------------------------------------------------------------------

/// 下载任务行：整行可点 → 弹出操作（打开方式 / 分享到其它 APP / 删除）
class _DownloadRow extends StatelessWidget {
  final DownloadTaskModel task;

  /// 多选模式：整行单击 = 勾选 / 取消（不再弹操作面板）
  final bool selecting;
  final bool selected;
  final VoidCallback? onLongPress;
  final VoidCallback? onToggle;

  const _DownloadRow({
    required this.task,
    this.selecting = false,
    this.selected = false,
    this.onLongPress,
    this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    final downloading = task.status == DownloadStatus.downloading;
    final ok = task.status == DownloadStatus.finished;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: selected ? AppColors.primarySoft : AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: selected
              ? BorderSide(color: AppColors.primary, width: 1.6)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          // 下载中不弹菜单（正在写入文件），完成后整行点哪都能出操作；
          // 多选模式下单击 = 勾选 / 取消
          onTap: selecting
              ? onToggle
              : (downloading
                  ? null
                  : () => _showDownloadOptions(context, task)),
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _DownloadThumb(task: task),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        task.name,
                        style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.ink),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 6),
                      if (downloading) ...[
                        ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: LinearProgressIndicator(
                            value: task.progress.clamp(0.0, 1.0),
                            minHeight: 5,
                            color: AppColors.primary,
                            backgroundColor: AppColors.line,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Text(
                              _formatSpeed(task.speed),
                              style: TextStyle(
                                fontSize: 11.5,
                                color: AppColors.ink3,
                                fontFeatures: const [
                                  FontFeature.tabularFigures()
                                ],
                              ),
                            ),
                            const Spacer(),
                            Text(
                              '${formatBytes(task.downloaded)} / ${formatBytes(task.totalSize)}',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: AppColors.ink3,
                                fontFeatures: const [
                                  FontFeature.tabularFigures()
                                ],
                              ),
                            ),
                          ],
                        ),
                      ] else
                        Text(
                          ok
                              ? '${_saveDirLabel(task.savePath)} · ${formatBytes(task.totalSize)}'
                              : task.status == DownloadStatus.paused
                                  ? _pausedLabel(
                                      task.downloaded, task.totalSize)
                                  : '下载失败：${task.error ?? '未知错误'}',
                          style: TextStyle(
                            fontSize: 12,
                            // 暂停不是错误：用中性灰，只有真正失败才用红色
                            color: ok ||
                                    task.status == DownloadStatus.paused
                                ? AppColors.ink3
                                : AppColors.danger,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                if (downloading) ...[
                  Text(
                    '${(task.progress * 100).toStringAsFixed(0)}%',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.primary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(width: 6),
                  _TaskActionButton(
                    icon: Icons.pause,
                    label: '暂停',
                    onTap: () => DownloadManager.instance.cancel(task),
                  ),
                ] else if (!ok)
                  _TaskActionButton(
                    icon: Icons.refresh,
                    label: '继续',
                    primary: true,
                    onTap: () => DownloadManager.instance.retry(task),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 上传任务行：整行可点 → 弹出操作（继续 / 移除记录）
class _UploadRow extends StatelessWidget {
  final UploadTaskModel task;

  /// 多选模式：整行单击 = 勾选 / 取消（不再弹操作面板）
  final bool selecting;
  final bool selected;
  final VoidCallback? onLongPress;
  final VoidCallback? onToggle;

  const _UploadRow({
    required this.task,
    this.selecting = false,
    this.selected = false,
    this.onLongPress,
    this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    final uploading = task.status == UploadStatus.uploading;
    final ok = task.status == UploadStatus.finished;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: selected ? AppColors.primarySoft : AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: selected
              ? BorderSide(color: AppColors.primary, width: 1.6)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: selecting
              ? onToggle
              : (uploading ? null : () => _showUploadOptions(context, task)),
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _UploadThumb(task: task, size: 48),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        task.name,
                        style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.ink),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 6),
                      if (uploading) ...[
                        ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: LinearProgressIndicator(
                            value: task.progress.clamp(0.0, 1.0),
                            minHeight: 5,
                            color: AppColors.primary,
                            backgroundColor: AppColors.line,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Text(
                              _formatSpeed(task.speed),
                              style: TextStyle(
                                fontSize: 11.5,
                                color: AppColors.ink3,
                                fontFeatures: const [
                                  FontFeature.tabularFigures()
                                ],
                              ),
                            ),
                            const Spacer(),
                            Text(
                              '${formatBytes(task.uploaded)} / ${formatBytes(task.size)}',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: AppColors.ink3,
                                fontFeatures: const [
                                  FontFeature.tabularFigures()
                                ],
                              ),
                            ),
                          ],
                        ),
                      ] else
                        Text(
                          ok
                              ? '已上传 · ${formatBytes(task.size)}'
                              : task.status == UploadStatus.paused
                                  ? _pausedLabel(
                                      task.transferredBytes, task.size)
                                  : '上传失败：${task.error ?? '未知错误'}',
                          style: TextStyle(
                            fontSize: 12,
                            color: ok || task.status == UploadStatus.paused
                                ? AppColors.ink3
                                : AppColors.danger,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                if (uploading) ...[
                  Text(
                    '${(task.progress * 100).toStringAsFixed(0)}%',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.primary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(width: 6),
                  _TaskActionButton(
                    icon: Icons.pause,
                    label: '暂停',
                    onTap: () => UploadManager.instance.cancel(task),
                  ),
                ] else if (!ok)
                  _TaskActionButton(
                    icon: Icons.refresh,
                    label: '继续',
                    primary: true,
                    onTap: () => UploadManager.instance.retry(task),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 下载缩略图：已完成的图片直接读本地文件，其余用云端缩略图
class _DownloadThumb extends StatelessWidget {
  final DownloadTaskModel task;

  const _DownloadThumb({required this.task, this.size = 48});

  final double size;

  @override
  Widget build(BuildContext context) {
    final fallback = FileTile(type: 0, name: task.name, size: size);
    final path = task.savePath;
    if (task.status == DownloadStatus.finished &&
        path.isNotEmpty &&
        FileType.isImage(0, task.name)) {
      // 系统下载目录存的是相对路径，先补成绝对路径再读本地缩略图
      final f = File(resolveLocalPath(path));
      if (f.existsSync()) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(size * 0.24),
          child: Image.file(
            f,
            width: size,
            height: size,
            fit: BoxFit.cover,
            cacheWidth: (size * 3).round(),
            errorBuilder: (_, __, ___) => fallback,
          ),
        );
      }
    }
    if (task.sourceUri.isEmpty) return fallback;
    return UriThumb(uri: task.sourceUri, name: task.name, size: size);
  }
}

/// 上传缩略图：优先读手机里的源文件（上传完后台没删它），
/// 源文件没了（换机 / 清理过）才退回云端缩略图。
class _UploadThumb extends StatelessWidget {
  final UploadTaskModel task;
  final double size;

  const _UploadThumb({required this.task, this.size = 48});

  @override
  Widget build(BuildContext context) {
    final fallback = FileTile(type: 0, name: task.name, size: size);
    final p = task.sourcePath;
    if (p.isNotEmpty &&
        !p.startsWith('content://') &&
        FileType.isImage(0, task.name)) {
      final f = File(p);
      if (f.existsSync()) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(size * 0.24),
          child: Image.file(
            f,
            width: size,
            height: size,
            fit: BoxFit.cover,
            cacheWidth: (size * 3).round(),
            gaplessPlayback: true,
            errorBuilder: (_, __, ___) => fallback,
          ),
        );
      }
    }
    return UriThumb(
      uri: task.uri,
      name: task.name,
      size: size,
      // 文件没传完时服务端只有空占位，取到的缩略图不可信
      available: task.status == UploadStatus.finished,
    );
  }
}

/// 整行点击后的操作面板（打开方式 / 分享 / 删除）
Future<void> _showDownloadOptions(
    BuildContext context, DownloadTaskModel task) async {
  final ok = task.status == DownloadStatus.finished;
  await showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(pagePad, 8, pagePad, 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 6),
            const SheetHandle(),
            const SizedBox(height: 14),
            Row(
              children: [
                _DownloadThumb(task: task, size: 44),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        task.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.ink),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        ok
                            ? _saveDirLabel(task.savePath)
                            : '未完成，无法打开或分享',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            TextStyle(fontSize: 11.5, color: AppColors.ink3),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            _SheetAction(
              icon: Icons.open_in_new,
              label: '打开方式',
              hint: '用手机里的其它 App 打开',
              enabled: ok,
              onTap: () {
                Navigator.pop(ctx);
                DownloadManager.instance.openWith(task);
              },
            ),
            _SheetAction(
              icon: Icons.share_outlined,
              label: '分享到其它 App',
              hint: '发送到微信 / QQ / 邮件等',
              enabled: ok,
              onTap: () async {
                Navigator.pop(ctx);
                final err = await LocalFileActions.share(
                  path: task.savePath,
                  name: task.name,
                );
                if (err != null) SmartDialog.showToast(err);
              },
            ),
            if (!ok)
              _SheetAction(
                icon: Icons.play_arrow,
                label: '继续下载',
                hint: task.status == DownloadStatus.paused
                    ? '从断点接着下'
                    : '重新开始这个任务',
                primary: true,
                onTap: () {
                  Navigator.pop(ctx);
                  DownloadManager.instance.retry(task);
                },
              ),
            if (ok)
              _SheetAction(
                icon: Icons.delete_outline,
                label: '删除本地文件',
                hint: '同时移除这条记录（不可恢复）',
                danger: true,
                onTap: () async {
                  Navigator.pop(ctx);
                  final yes = await showAppConfirm(
                    context: context,
                    title: '删除本地文件',
                    content: '将删除手机里的「${task.name}」，并移除这条下载记录。\n'
                        '云端文件不受影响，需要时可重新下载。',
                    confirmText: '删除',
                    danger: true,
                  );
                  if (!yes) return;
                  await DownloadManager.instance.deleteWithFile(task);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context)
                        .showSnackBar(appSnack('已删除本地文件'));
                  }
                },
              ),
            _SheetAction(
              icon: Icons.playlist_remove,
              label: '仅移除记录',
              hint: ok ? '保留手机里的文件，只清掉列表这一条' : '清掉这条任务记录',
              onTap: () {
                Navigator.pop(ctx);
                DownloadManager.instance.remove(task);
              },
            ),
            const SizedBox(height: 4),
          ],
        ),
      ),
    ),
  );
}

/// 上传任务操作面板
Future<void> _showUploadOptions(
    BuildContext context, UploadTaskModel task) async {
  final ok = task.status == UploadStatus.finished;
  await showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(pagePad, 8, pagePad, 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 6),
            const SheetHandle(),
            const SizedBox(height: 14),
            Text(
              task.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink),
            ),
            const SizedBox(height: 4),
            Text(
              ok ? '上传完成 · ${formatBytes(task.size)}' : '未完成',
              style: TextStyle(fontSize: 11.5, color: AppColors.ink3),
            ),
            const SizedBox(height: 10),
            if (!ok)
              _SheetAction(
                icon: Icons.play_arrow,
                label: '继续上传',
                hint: task.status == UploadStatus.paused
                    ? '从断点接着传'
                    : '重新开始这个任务',
                primary: true,
                onTap: () {
                  Navigator.pop(ctx);
                  UploadManager.instance.retry(task);
                },
              ),
            _SheetAction(
              icon: Icons.playlist_remove,
              label: '移除记录',
              hint: '不影响云端已经上传好的文件',
              danger: true,
              onTap: () {
                Navigator.pop(ctx);
                UploadManager.instance.remove(task);
              },
            ),
            const SizedBox(height: 4),
          ],
        ),
      ),
    ),
  );
}

/// 操作面板里的一行
class _SheetAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final String hint;
  final VoidCallback onTap;
  final bool primary;
  final bool danger;
  final bool enabled;

  const _SheetAction({
    required this.icon,
    required this.label,
    required this.hint,
    required this.onTap,
    this.primary = false,
    this.danger = false,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    final color = !enabled
        ? AppColors.ink3
        : danger
            ? AppColors.danger
            : primary
                ? AppColors.primary
                : AppColors.ink;
    final bg = !enabled
        ? AppColors.bg
        : danger
            ? AppColors.dangerBg
            : primary
                ? AppColors.primarySoft
                : AppColors.bg;
    return Opacity(
      opacity: enabled ? 1 : 0.45,
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, size: 20, color: color),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label,
                        style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w500,
                            color: color)),
                    const SizedBox(height: 2),
                    Text(hint,
                        style: TextStyle(
                            fontSize: 11.5, color: AppColors.ink3)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 保存位置提示：只显示所在目录，路径太长在行内放不下
String _saveDirLabel(String path) {
  if (path.isEmpty) return '已保存到本地';
  var dir = path;
  final i = path.lastIndexOf('/');
  if (i > 0) dir = path.substring(0, i);
  if (dir.endsWith('Download') || dir.contains('Download/')) {
    return '已保存到「下载」文件夹';
  }
  final segs = dir.split('/').where((e) => e.isNotEmpty).toList();
  final name = segs.isEmpty ? '' : segs.last;
  return name.isEmpty ? '已保存到本地' : '已保存到 $name 文件夹';
}

/// 上传字节速率格式化（B/s、KB/s、MB/s、GB/s）
String _formatSpeed(double bytesPerSec) {
  if (bytesPerSec <= 0) return '--/s';
  if (bytesPerSec < 1024) return '${bytesPerSec.toStringAsFixed(0)} B/s';
  if (bytesPerSec < 1024 * 1024) {
    return '${(bytesPerSec / 1024).toStringAsFixed(1)} KB/s';
  }
  if (bytesPerSec < 1024 * 1024 * 1024) {
    return '${(bytesPerSec / 1024 / 1024).toStringAsFixed(1)} MB/s';
  }
  return '${(bytesPerSec / 1024 / 1024 / 1024).toStringAsFixed(1)} GB/s';
}

/// 暂停状态文案：显示已完成进度，让用户判断继续是否值得。
/// 例：「已暂停 12.3 MB / 109.0 MB」
String _pausedLabel(int transferred, int total) {
  if (total > 0) {
    return '已暂停 ${formatBytes(transferred)} / ${formatBytes(total)}';
  }
  return transferred > 0
      ? '已暂停 ${formatBytes(transferred)}'
      : '已暂停';
}

/// 任务操作按钮（暂停 / 继续）
///
/// 纯图标 + Tooltip：文字标签在窄屏任务行里容易挤压文件名，
/// 可发现性由 tooltip 与图标本身的通用语义承载。
class _TaskActionButton extends StatelessWidget {
  final IconData icon;

  /// 无障碍与长按提示文案（不渲染在按钮上）
  final String label;
  final VoidCallback onTap;

  /// 主操作（「继续」）用品牌色突出
  final bool primary;

  const _TaskActionButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.primary = false,
  });

  @override
  Widget build(BuildContext context) {
    final color = primary ? AppColors.primary : AppColors.ink2;
    return Tooltip(
      message: label,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: primary ? AppColors.primarySoft : Colors.transparent,
            border: Border.all(
              color: primary ? AppColors.primarySoft : AppColors.line,
            ),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, size: 18, color: color),
        ),
      ),
    );
  }
}

/// 清空已完成记录按钮（仅在已有完成记录时展示）
class _ClearButton extends StatelessWidget {
  final VoidCallback onTap;

  const _ClearButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      // 弹确认框：批量清空不可撤销，先让用户确认，也避免误触
      onTap: () async {
        final ok = await showAppConfirm(
          context: context,
          title: '清空记录',
          content: '确定清空所有已完成（含失败/取消）的记录吗？进行中的任务不会被清除。',
          confirmText: '清空',
          danger: true,
        );
        if (ok) onTap();
      },
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.delete_sweep_outlined, size: 15, color: AppColors.ink3),
            const SizedBox(width: 4),
            Text(
              '清空',
              style: TextStyle(fontSize: 12, color: AppColors.ink3),
            ),
          ],
        ),
      ),
    );
  }
}

/// 胶囊分段控件
class _Segmented extends StatelessWidget {
  final List<String> labels;
  final List<String> counts;
  final int index;
  final ValueChanged<int> onChanged;

  const _Segmented({
    required this.labels,
    required this.counts,
    required this.index,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(color: AppColors.line),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        children: List.generate(labels.length, (i) {
          final active = i == index;
          return Expanded(
            child: GestureDetector(
              onTap: () => onChanged(i),
              child: Container(
                height: 36,
                decoration: BoxDecoration(
                  color: active ? AppColors.primarySoft : Colors.transparent,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      labels[i],
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: active ? AppColors.primary : AppColors.ink2,
                      ),
                    ),
                    if (counts[i].isNotEmpty) ...[
                      const SizedBox(width: 5),
                      Text(
                        counts[i],
                        style: TextStyle(
                          fontSize: 10.5,
                          color: active
                              ? AppColors.primary.withValues(alpha: .75)
                              : AppColors.ink3,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        }),
      ),
    );
  }
}

/// 多选操作条上的图标按钮（图标 + 小字，紧凑排列）
class _BarAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool danger;

  const _BarAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.danger = false,
  });

  @override
  Widget build(BuildContext context) {
    final color = danger ? AppColors.danger : AppColors.ink2;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 20, color: color),
            const SizedBox(height: 2),
            Text(label, style: TextStyle(fontSize: 10.5, color: color)),
          ],
        ),
      ),
    );
  }
}
