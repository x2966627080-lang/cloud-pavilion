import 'package:flutter/foundation.dart';

import '../util/SpUtils.dart';

/// 列表 / 显示相关的全局偏好
///
/// 只放「会影响每个列表怎么解析」的开关，所以做成静态可读：列表页不
/// 需要 await 就能在解析数据时判断，避免每页都去读一次 SharedPreferences。
class AppPrefs {
  AppPrefs._();

  static const _kShowEmpty = 'list.showEmptyFiles';

  /// 是否显示 0 字节文件
  ///
  /// 默认 **不显示**：别人正在上传、还没写完的文件在目录里就是一条
  /// `size = 0` 的记录，显示出来就是个没大小的空文件，点下载得到 0B。
  static bool showEmptyFiles = false;

  /// 偏好变化时自增，列表页可以监听它重新加载
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  static Future<void> load() async {
    try {
      showEmptyFiles = await SpUtils.getBool(_kShowEmpty, false);
    } catch (_) {}
  }

  static Future<void> setShowEmptyFiles(bool v) async {
    showEmptyFiles = v;
    revision.value++;
    try {
      await SpUtils.setBool(_kShowEmpty, v);
    } catch (_) {}
  }
}
