import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:cloudpavilion/config/AppText.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/config/AppTheme.dart';
import 'package:cloudpavilion/config/AppWidgets.dart';
import 'package:cloudpavilion/enums/FileType.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/model/FileListPage.dart';
import 'package:cloudpavilion/util/MediaBackupDelete.dart';
import 'package:cloudpavilion/util/SpUtils.dart';
import 'package:cloudpavilion/util/TrashThumbCache.dart';
import 'package:cloudpavilion/util/ErrorText.dart';
import 'package:cloudpavilion/util/unlockDelete.dart';

/// 回收站管理页
class TrashPage extends StatefulWidget {
  const TrashPage({super.key});

  @override
  State<TrashPage> createState() => _TrashPageState();
}

class _TrashPageState extends State<TrashPage> {
  List<FileItemModel> _items = [];
  bool _loading = true;
  // 排序：默认按删除时间升序（最早删的排最前），仍可在右上角切换
  String _orderBy = 'updated_at';
  String _orderDirection = 'asc';
  /// 下一页游标（游标分页；空串表示已到末页）
  String _nextToken = '';
  /// 是否正在加载下一页（防重复触发）
  bool _loadingMore = false;

  /// 是否还有更多文件可加载
  bool get _hasMore => _nextToken.isNotEmpty;

  @override
  void initState() {
    super.initState();
    // 回收站里的「相册备份」拿不到云端缩略图，读本地缓存那份
    TrashThumbCache.warmUp().then((_) {
      if (mounted) setState(() {});
    });
    _restoreSort();
  }

  /// 读上次用过的排序方式（字段 + 方向），读完再拉列表；
  /// 以前每次进来都回到默认，用户改过的排序记不住。
  Future<void> _restoreSort() async {
    final by = await SpUtils.getString('trashOrderBy', 'updated_at');
    final dir = await SpUtils.getString('trashOrderDir', 'asc');
    if (!mounted) return;
    setState(() {
      _orderBy = by;
      _orderDirection = dir;
    });
    _load();
  }

  /// 记住当前排序方式，下次进入沿用
  void _saveSort() {
    SpUtils.setString('trashOrderBy', _orderBy);
    SpUtils.setString('trashOrderDir', _orderDirection);
  }

  Future<void> _load({bool showLoading = true, bool useCache = true}) async {
    if (showLoading) setState(() => _loading = true);
    try {
      final data = await FileApi.listFiles(FileApi.trashUri,
          orderBy: _orderBy, orderDirection: _orderDirection, useCache: useCache);
      if (!mounted) return;
      final page = FileListPage.fromData(data);
      setState(() {
        _items = page.items;
        _nextToken = page.nextToken;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  /// 加载下一页（滚动到底部时触发）
  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    _loadingMore = true;
    try {
      final data = await FileApi.listFiles(FileApi.trashUri,
          orderBy: _orderBy,
          orderDirection: _orderDirection,
          nextPageToken: _nextToken,
          useCache: false);
      if (!mounted) return;
      final page =
          FileListPage.fromData(data, loadedBefore: _items.length);
      setState(() {
        _items = [..._items, ...page.items];
        _nextToken = page.nextToken;
      });
      if (page.items.isEmpty) setState(() => _nextToken = '');
    } catch (_) {
      // 加载更多失败不打断已有列表
    } finally {
      _loadingMore = false;
    }
  }

  /// 设置排序字段并刷新
  void _setOrder(String field) {
    setState(() {
      _orderBy = field;
      if (field.isEmpty) _orderDirection = '';
    });
    _saveSort();
    _load(showLoading: false);
  }

  /// 恢复文件。
  ///
  /// 从手机相册「备份并删除」来的照片 / 视频，恢复时除了在云端撤销删除，
  /// 还要把文件重新写回手机相册 —— 否则用户点了恢复，手机相册里还是空的，
  /// 文件其实躺回了云端「相册备份」文件夹里。
  Future<void> _restore(FileItemModel obj) async {
    final fromAlbum = TrashThumbCache.isAlbumBackupName(obj.name) ||
        obj.path.contains('相册备份');
    try {
      await FileApi.restoreFiles([obj.path]);
    } catch (e) {
      // 网络 / 业务失败：明确提示，避免「已恢复」但实际未恢复
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('恢复失败：${errorText(e, '未知错误')}'));
      return;
    }

    if (fromAlbum) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('正在把「${obj.name}」写回手机相册…'));
      final err = await _writeBackToGallery(obj);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(appSnack(err == null
          ? '已恢复到手机相册「CloudPavilion」，云端「相册备份」保留一份'
          : '已在云端恢复，但写回手机相册失败：$err'));
      if (err == null) await TrashThumbCache.forget(obj.name);
    } else {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('已恢复「${obj.name}」'));
    }

    _load(showLoading: false, useCache: false);
  }

  /// 把回收站里恢复出来的相册备份下载回手机相册（MediaStore 插图库）。
  /// 成功返回 null，失败返回给用户看的原因。
  Future<String?> _writeBackToGallery(FileItemModel obj) async {
    File? tmp;
    try {
      // 恢复后文件回到了「相册备份」，用它的真实路径取直链（回收站 URI 不能下载）
      final session = MediaBackupSession();
      await session.prepare();
      final data = await FileApi.listFiles(session.dirUri, useCache: false);
      final page = FileListPage.fromData(data);
      FileItemModel? target;
      for (final it in page.items) {
        if (it.name == obj.name) {
          target = it;
          break;
        }
      }
      if (target == null) return '云端「相册备份」里没找到同名文件';

      final url = await FileApi.getDownloadUrl(target.path, download: false);
      final dir = await getTemporaryDirectory();
      final safeName = obj.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      tmp = File('${dir.path}${Platform.pathSeparator}restore_$safeName');
      await Dio().download(url, tmp.path);
      if (!tmp.existsSync() || await tmp.length() == 0) return '下载到的文件是空的';

      if (FileType.isVideo(obj.type, obj.name)) {
        await PhotoManager.editor.saveVideo(tmp,
            title: obj.name, relativePath: 'CloudPavilion');
      } else {
        await PhotoManager.editor.saveImageWithPath(tmp.path,
            title: obj.name, relativePath: 'CloudPavilion');
      }
      return null;
    } catch (e) {
      return errorText(e, '未知错误');
    } finally {
      if (tmp != null) {
        try {
          if (tmp.existsSync()) await tmp.delete();
        } catch (_) {}
      }
    }
  }

  /// 行首：相册备份来的用本地缓存的缩略图（云端回收站取不到图），其余走云缩略图
  Widget _leadingOf(FileItemModel obj) {
    final local = TrashThumbCache.thumbFile(obj.name);
    if (local != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Image.file(
          local,
          width: 44,
          height: 44,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) =>
              FileTile(type: obj.type, name: obj.name),
        ),
      );
    }
    return GridThumb(
      key: ValueKey('trash-${obj.path}'),
      file: obj,
      size: 44,
      borderRadius: 10,
    );
  }

  /// 彻底删除
  Future<void> _deleteForever(FileItemModel obj) async {
    final confirmed = await _confirm('彻底删除',
        '确定永久删除「${obj.name}」吗？此操作不可恢复');
    if (confirmed != true) return;
    if (!mounted) return;
    final ok = await deleteWithUnlock(context, [obj.path], skipSoftDelete: true);
    if (!ok || !mounted) return;
    _load(showLoading: false, useCache: false);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(appSnack('已永久删除「${obj.name}」'));
  }

  /// 一键清空
  Future<void> _emptyTrash() async {
    if (_items.isEmpty) return;
    final confirmed = await _confirm('清空回收站',
        '确定永久删除回收站中的全部 ${_items.length} 项吗？此操作不可恢复');
    if (confirmed != true) return;
    if (!mounted) return;
    final ok = await deleteWithUnlock(
        context, _items.map((e) => e.path).toList(),
        skipSoftDelete: true);
    if (!ok || !mounted) return;
    _load(showLoading: false, useCache: false);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(appSnack('已清空回收站'));
  }

  Future<bool?> _confirm(String title, String content) {
    return showAppConfirm(
      context: context,
      title: title,
      content: content,
      danger: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    // 订阅主题：深浅色切换时重建页面
    Theme.of(context);
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: Column(
        children: [
          HeaderBand(
            // 顶栏底色（个性化里可单独设置）
            padding: const EdgeInsets.symmetric(horizontal: pagePad),
            child: PageHeader(
              title: '回收站',
              secondary: true,
              leading: IconTile(
                icon: Icons.arrow_back_ios_new,
                filled: false,
                compact: true,
                onTap: () => Navigator.pop(context),
              ),
              actions: [
                GestureDetector(
                  onTap: _items.isEmpty ? null : _emptyTrash,
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Text(
                      '清空',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: _items.isEmpty
                            ? AppColors.ink3
                            : AppColors.danger,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          // 第二行：列表头 + 排序（顶栏保持标题 + 清空，信息下沉）
          if (!_loading)
            Padding(
              padding: EdgeInsets.fromLTRB(pagePad, 0, pagePad, 6),
              child: SectionHeader(
                title: '全部文件',
                count: '${_items.length}',
                trailing: SortChip(
                  options: const [
                    SortOption('', '默认排序'),
                    SortOption('name', '按名称'),
                    SortOption('size', '按大小'),
                    SortOption('updated_at', '按删除时间'),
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
                    _saveSort();
                    _load(showLoading: false);
                  },
                ),
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _items.isEmpty
                    ? const EmptyState(
                        icon: Icons.delete_outline,
                        title: '回收站为空',
                        subtitle: '删除的文件会先进入这里，30 天后自动清除',
                      )
                    : RefreshIndicator(
                        onRefresh: _load,
                        child: NotificationListener<ScrollNotification>(
                          // 滚动到底部自动续拉下一页（游标分页）
                          onNotification: (n) {
                            if (n.metrics.extentAfter < 400) _loadMore();
                            return false;
                          },
                          child: ListView.builder(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: EdgeInsets.fromLTRB(pagePad, 6, pagePad,
                              MediaQuery.of(context).padding.bottom + 16),
                          // 末尾多一项：还有下一页时显示加载指示
                          itemCount: _items.length + (_hasMore ? 1 : 0),
                          itemBuilder: (context, index) {
                            if (index >= _items.length) {
                              return const Padding(
                                padding: EdgeInsets.symmetric(vertical: 16),
                                child: Center(
                                  child: SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2),
                                  ),
                                ),
                              );
                            }
                            final obj = _items[index];
                            return FileRow(
                              type: obj.type,
                              name: obj.name,
                              meta: '${formatBytes(obj.size)} · ${_dateOf(obj)}',
                              // 回收站里也画真实缩略图，删掉的文件一眼能认出来
                              leading: _leadingOf(obj),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    icon: Icon(Icons.restore,
                                        size: 20, color: AppColors.primary),
                                    onPressed: () => _restore(obj),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.delete_forever,
                                        size: 20, color: AppColors.danger),
                                    onPressed: () => _deleteForever(obj),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                        ),
                      ),
          ),
        ],
      ),
    );
  }

  String _dateOf(FileItemModel obj) {
    final t = obj.updatedAt ?? obj.createdAt;
    if (t == null || t.isEmpty) return '';
    final dt = DateTime.tryParse(t);
    if (dt == null) return '';
    final local = dt.toLocal();
    return '${local.month.toString().padLeft(2, '0')}/${local.day.toString().padLeft(2, '0')}';
  }
}
