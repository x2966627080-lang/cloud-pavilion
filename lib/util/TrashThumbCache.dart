import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';

import 'SpUtils.dart';

/// 「本机相册 → 备份并删除」留下的缩略图缓存。
///
/// 为什么需要它：照片被上传到云端「相册备份」后会以**软删除**方式进回收站，
/// 回收站里的 URI 不是普通文件 URI，`/api/v4/file/thumb` 取不到缩略图，
/// 回收站列表就只剩一个类型图标。所以趁手机上的原图还没删，先把
/// 系统相册的缩略图（图片 / 视频都支持）写到应用私有目录，回收站直接读这份。
///
/// 存储：`<appSupport>/trash_thumb/<base64url(文件名)>.jpg`
/// 名单：SpUtils `trashThumbNames`（JSON 数组），用于判断「这条是不是相册备份来的」，
///       即使缩略图文件被清掉，也能据此决定恢复时要写回手机相册。
class TrashThumbCache {
  static const String _prefKey = 'trashThumbNames';

  static Directory? _dir;
  static final Set<String> _names = {};
  static bool _loaded = false;
  static Future<void>? _loading;

  static Future<void> _ensureLoaded() async {
    if (_loaded) return;
    final inflight = _loading;
    if (inflight != null) return inflight;
    final f = _load();
    _loading = f;
    await f;
    _loading = null;
  }

  static Future<void> _load() async {
    _loaded = true;
    final raw = await SpUtils.getString(_prefKey);
    if (raw.isEmpty) return;
    try {
      final list = jsonDecode(raw);
      if (list is List) {
        _names.addAll(list.map((e) => e.toString()).where((e) => e.isNotEmpty));
      }
    } catch (_) {
      // 名单损坏：当作空，重新累积
    }
  }

  static Future<Directory> _ensureDir() async {
    final cached = _dir;
    if (cached != null && cached.existsSync()) return cached;
    final base = await getApplicationSupportDirectory();
    final d = Directory('${base.path}${Platform.pathSeparator}trash_thumb');
    if (!d.existsSync()) d.createSync(recursive: true);
    _dir = d;
    return d;
  }

  /// 文件名 → 安全的文件名（列名里可能有中文 / 斜杠 / 冒号）
  static String _key(String name) =>
      base64Url.encode(utf8.encode(name)).replaceAll('=', '');

  /// 启动预热：让 [isAlbumBackupName] / [thumbFile] 能同步判断
  static Future<void> warmUp() async {
    await _ensureLoaded();
    try {
      await _ensureDir();
    } catch (_) {}
  }

  /// 上传成功、删除本地之前调用：把系统相册里的缩略图存下来
  static Future<void> remember(AssetEntity asset, String cloudName) async {
    if (cloudName.isEmpty) return;
    await _ensureLoaded();
    try {
      final data = await asset.thumbnailDataWithSize(
        const ThumbnailSize(320, 320),
        quality: 85,
      );
      if (data == null || data.isEmpty) return;
      final dir = await _ensureDir();
      final f = File('${dir.path}${Platform.pathSeparator}${_key(cloudName)}.jpg');
      await f.writeAsBytes(data, flush: true);
      _names.add(cloudName);
      await _saveNames();
    } catch (_) {
      // 缩略图存不下来不影响备份删除主流程，回收站退化成图标
    }
  }

  static Future<void> _saveNames() async {
    // 名单只保留最近 500 条，避免无限增长
    if (_names.length > 500) {
      final keep = _names.toList()..sort();
      _names
        ..clear()
        ..addAll(keep.sublist(keep.length - 500));
    }
    await SpUtils.setString(_prefKey, jsonEncode(_names.toList()));
  }

  /// 这条回收站记录是不是「从手机相册备份删除」来的
  static bool isAlbumBackupName(String name) => _names.contains(name);

  /// 对应的本地缩略图文件（没有则 null，调用方回退成类型图标）
  static File? thumbFile(String name) {
    if (!_names.contains(name)) return null;
    final dir = _dir;
    if (dir == null) return null;
    final f = File('${dir.path}${Platform.pathSeparator}${_key(name)}.jpg');
    return f.existsSync() ? f : null;
  }

  /// 恢复成功、已经写回手机相册后清掉这条记录
  static Future<void> forget(String name) async {
    await _ensureLoaded();
    if (!_names.remove(name)) return;
    try {
      final dir = _dir;
      if (dir != null) {
        final f = File('${dir.path}${Platform.pathSeparator}${_key(name)}.jpg');
        if (f.existsSync()) await f.delete();
      }
    } catch (_) {}
    await _saveNames();
  }
}
