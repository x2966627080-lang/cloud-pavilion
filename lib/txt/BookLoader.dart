import 'package:cloudpavilion/model/FileItemModel.dart';

import 'EpubLoader.dart';
import 'TxtBook.dart';
import 'TxtLoader.dart';

/// 统一的「拿到一本可读的书」入口
///
/// 阅读器只管调这里：TXT 走编码识别 + 正则分章，EPUB 走 zip 解包 + spine
/// 顺序，最后都变成同一种 [TxtBook]，分页 / 朗读 / 目录都不用分两套。
class BookLoader {
  BookLoader._();

  static bool isEpub(FileItemModel f) =>
      !f.isDir && EpubLoader.isEpub(f.name);

  static bool isReadable(FileItemModel f) =>
      !f.isDir &&
      (f.name.toLowerCase().endsWith('.txt') || isEpub(f));

  static Future<TxtBook> load(FileItemModel item) async {
    if (isEpub(item)) {
      final o = EpubLoader.bytesOverride;
      final bytes = o != null ? await o(item.path) : await TxtLoader.loadBytes(item);
      final doc = await EpubLoader.parseAsync(bytes);
      return TxtBook.fromChapters(item.name, doc.text, doc.chapters);
    }
    final doc = await TxtLoader.load(item);
    return TxtBook.parseAsync(item.name, doc.text);
  }
}
