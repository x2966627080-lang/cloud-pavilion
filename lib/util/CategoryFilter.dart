import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'SpUtils.dart';

/// 「分类里不显示」清单。
///
/// 分类页（图片 / 视频 / 音乐 / 文档）是服务端按 category 直接列出来的，
/// 用户在存储页里想「这几张杂图别出现在分类里」时，服务端没有对应开关，
/// 只能本地记住 URI，在分类页加载后过滤掉。
///
/// 规则：命中所在的**文件夹**被隐藏时，它下面所有文件也一并隐藏
/// （按 URI 前缀 `隐藏路径/` 判断），这样隐藏一个文件夹就够了。
class CategoryFilter extends ChangeNotifier {
  CategoryFilter._();
  static final CategoryFilter instance = CategoryFilter._();

  static const String _prefKey = 'categoryHiddenUris';

  final Set<String> _hidden = {};
  bool _loaded = false;

  /// 读一次本地清单（分类页进入前调用；重复调用无副作用）
  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = await SpUtils.getString(_prefKey);
      if (raw.isNotEmpty) {
        final list = jsonDecode(raw) as List;
        _hidden
          ..clear()
          ..addAll(list.map((e) => e.toString()).where((e) => e.isNotEmpty));
      }
    } catch (_) {
      // 清单损坏时当作空，不影响正常浏览
    }
    notifyListeners();
  }

  Set<String> get hidden => Set<String>.unmodifiable(_hidden);

  bool get hasAny => _hidden.isNotEmpty;

  /// 这个 URI 是否被排除在分类之外（自身被隐藏，或位于被隐藏的文件夹内）
  bool isHiddenUri(String uri) {
    if (uri.isEmpty) return false;
    if (_hidden.contains(uri)) return true;
    for (final h in _hidden) {
      if (uri.startsWith('$h/')) return true;
    }
    return false;
  }

  /// 过滤一批条目，返回「分类里应该显示」的那些
  List<T> filterItems<T extends Object>(List<T> items, String Function(T) uriOf) =>
      items.where((e) => !isHiddenUri(uriOf(e))).toList();

  Future<void> hide(Iterable<String> uris) async {
    _hidden.addAll(uris.where((e) => e.isNotEmpty));
    await _save();
  }

  Future<void> show(Iterable<String> uris) async {
    for (final u in uris) {
      _hidden.remove(u);
    }
    await _save();
  }

  Future<void> clear() async {
    _hidden.clear();
    await _save();
  }

  Future<void> _save() async {
    notifyListeners();
    try {
      await SpUtils.setString(_prefKey, jsonEncode(_hidden.toList()));
    } catch (_) {}
  }
}
