import 'package:cloudpavilion/model/FileItemModel.dart';

/// 一次播放请求解析出来的结果
class PlayQueue {
  const PlayQueue(this.items, this.index);

  final List<FileItemModel> items;
  final int index;

  FileItemModel? get track =>
      index >= 0 && index < items.length ? items[index] : null;
}

/// 决定「点这首歌」到底该播哪个列表、从第几首开始。
///
/// 之前这里的逻辑是：在全站音频库里找不到目标时**直接播第 0 首**，
/// 用户点了 A 却在放 B；库列表请求失败时还可能什么都不播。
/// 现在抽成纯函数，规则写死并可以单测：
///
/// 1. 目标在库里 → 就用这份库作为播放列表，定位到它；
/// 2. 目标不在库里（超过分页上限 / 刚上传 / 分类过滤）→
///    把目标放到列表最前面，**保证播的一定是它**；
/// 3. 库为空或请求失败 → 单曲播放。
PlayQueue resolvePlayQueue(
  List<FileItemModel> library,
  FileItemModel target,
) {
  final idx = library.indexWhere((e) => e.path == target.path);
  if (idx >= 0) return PlayQueue(List<FileItemModel>.of(library), idx);
  final rest = library.where((e) => e.path != target.path).toList();
  return PlayQueue(<FileItemModel>[target, ...rest], 0);
}
