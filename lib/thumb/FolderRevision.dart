/// 目录内容的「版本号」。
///
/// 文件夹图标上的四宫格预览，本质是「这个目录里前几张图」的快照。快照必须
/// 知道目录内容变过，否则删掉里面的图片之后，图标还在显示已经不存在的图
/// —— 用户看到的就是「文件夹预览不更新，还是那几张删掉的图」。
///
/// 以前只在「按返回键退出目录」时手动失效一次，面包屑跳转、预览页删除、
/// 音频页删除、上传完成这些路径全都漏了。这里做成一个和任何 UI 都无关的
/// 小账本：凡是有改动的地方（[FileApi] 的增删改、上传完成）就给「该文件所在
/// 的目录」+1；预览层把它当缓存键的一部分，版本不一致就重取。
///
/// 纯内存、无依赖，方便单测。
class FolderRevision {
  FolderRevision._();

  static final Map<String, int> _rev = <String, int>{};

  /// 某个目录当前的版本号（0 表示从未变动过）
  static int of(String folderUri) => _rev[folderUri] ?? 0;

  /// 目录内容变了
  static void bump(String folderUri) {
    if (folderUri.isEmpty) return;
    _rev[folderUri] = of(folderUri) + 1;
  }

  /// 一批文件的改动（删除 / 移动 / 复制 / 恢复）：给它们所在的每个目录 +1
  static void bumpForUris(Iterable<String> uris) {
    final dirs = <String>{};
    for (final u in uris) {
      dirs.add(parentOf(u));
    }
    for (final d in dirs) {
      bump(d);
    }
  }

  /// 文件 URI 所在目录：`cloudreve://my/a/b.jpg` → `cloudreve://my/a`
  ///
  /// 根目录本身（`cloudreve://my`）不会退化成 `cloudreve:/`：只削掉
  /// `://` 之后那一层以上的斜杠。
  static String parentOf(String uri) {
    if (uri.isEmpty) return uri;
    final scheme = uri.indexOf('://');
    final start = scheme >= 0 ? scheme + 3 : 0;
    final i = uri.lastIndexOf('/');
    if (i <= start) return uri; // 已经在根上
    return uri.substring(0, i);
  }

  /// 换账号 / 清缓存时重置
  static void reset() => _rev.clear();
}
