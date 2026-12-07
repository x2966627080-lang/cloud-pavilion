import 'package:flutter/foundation.dart';

/// 全局返回键分发。
///
/// 每个 Tab 页面可以登记一个「页面内返回处理器」：能处理的（退出多选 /
/// 回到目录根部）就地处理；处理不了的交回根页面（Bottom）——
/// 非「存储」Tab 一律切回存储页的「全部文件」根目录，而不是直接退出 App；
/// 已经在存储根目录时，两次返回才真正退出（防误触）。
///
/// 注意按 Tab 下标登记：五个 Tab 都是常驻的（KeepAlive），
/// 如果用「谁先注册」的顺序分发，当前在相册页按返回会被后台的存储页抢走。
class AppBack {
  static final Map<int, bool Function()> _tabs = {};

  /// 登记某个 Tab 的返回处理器（index 与底部导航一致）
  static void registerTab(int index, bool Function() handler) {
    _tabs[index] = handler;
  }

  static void unregisterTab(int index) => _tabs.remove(index);

  /// 交给指定 Tab 处理；返回 true 表示这次返回已被消化
  static bool handleTab(int index) => _tabs[index]?.call() ?? false;

  /// 请求存储页回到根目录（切 Tab / 关闭二级页面时触发）
  static final ValueNotifier<int> goStorageRoot = ValueNotifier<int>(0);

  /// 请求「切到存储 Tab 并回到根目录」（Bottom 监听）
  static final ValueNotifier<int> backToStorage = ValueNotifier<int>(0);
}
