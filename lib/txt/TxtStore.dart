import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'package:cloudpavilion/util/SpUtils.dart';

/// 阅读器显示设置
class TxtSettings {
  double fontSize = 20;
  double lineHeight = 1.65;

  /// 0 纸白 / 1 米黄 / 2 夜间
  int theme = 1;

  /// 朗读语速（0.6~2.0，1.0 为原速）。这里影响合成时的 rate，不是播放器拉伸，
  /// 所以改变后音色不会发闷。
  double speed = 1.0;

  Map<String, dynamic> toJson() =>
      {'fontSize': fontSize, 'lineHeight': lineHeight, 'theme': theme, 'speed': speed};

  static TxtSettings fromJson(Map<String, dynamic> m) => TxtSettings()
    ..fontSize = (m['fontSize'] as num?)?.toDouble() ?? 20
    ..lineHeight = (m['lineHeight'] as num?)?.toDouble() ?? 1.65
    ..theme = (m['theme'] as num?)?.toInt() ?? 1
    ..speed = ((m['speed'] as num?)?.toDouble() ?? 1.0).clamp(0.5, 3.0);
}

/// 阅读进度
class TxtProgress {
  const TxtProgress(this.chapter, this.page, this.offset);

  final int chapter;
  final int page;

  /// 章内字符偏移（换字号后重新分页时用它兜底定位）
  final int offset;

  Map<String, dynamic> toJson() =>
      {'c': chapter, 'p': page, 'o': offset};

  static TxtProgress fromJson(Map<String, dynamic> m) => TxtProgress(
        (m['c'] as num?)?.toInt() ?? 0,
        (m['p'] as num?)?.toInt() ?? 0,
        (m['o'] as num?)?.toInt() ?? 0,
      );
}

/// TXT 相关的本地状态：阅读设置、每本书的阅读进度、上次用的打开方式
class TxtStore {
  TxtStore._();

  static TxtSettings settings = TxtSettings();
  static bool _loaded = false;

  static Future<void> loadSettings() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = await SpUtils.getString('txt.settings');
      if (raw.isNotEmpty) {
        settings = TxtSettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      }
    } catch (_) {}
  }

  static Future<void> saveSettings() async {
    try {
      await SpUtils.setString('txt.settings', jsonEncode(settings.toJson()));
    } catch (_) {}
  }

  static String hash(String s) {
    var h = 1469598103934665603;
    for (final c in s.codeUnits) {
      h ^= c;
      h = (h * 1099511628211) & 0x7FFFFFFFFFFFFFFF;
    }
    return h.toRadixString(16);
  }

  /// 测试用：绕过 SharedPreferences（widget 测试里没有平台通道）
  static Future<TxtProgress?> Function(String path)? progressOverride;

  static Future<TxtProgress?> progress(String path) async {
    final o = progressOverride;
    if (o != null) return o(path);
    try {
      final raw = await SpUtils.getString('txt.progress.${hash(path)}');
      if (raw.isEmpty) return null;
      return TxtProgress.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  static Future<void> setProgress(String path, TxtProgress p) async {
    if (progressOverride != null) return;
    try {
      await SpUtils.setString(
          'txt.progress.${hash(path)}', jsonEncode(p.toJson()));
    } catch (_) {}
  }

  /// 上次用哪种方式打开：edit / read
  static Future<String?> lastMode(String path) async {
    try {
      final v = await SpUtils.getString('txt.mode.${hash(path)}');
      return v.isEmpty ? null : v;
    } catch (_) {
      return null;
    }
  }

  static Future<void> setLastMode(String path, String mode) async {
    try {
      await SpUtils.setString('txt.mode.${hash(path)}', mode);
    } catch (_) {}
  }
}

/// 编辑草稿（自动保存用）
///
/// 为什么要单独存一份草稿：服务端保存是网络请求，可能失败、可能应用被杀。
/// 草稿写在本机磁盘上，**每次改动都立刻写**，所以哪怕手一滑把 App 划掉，
/// 下次打开还能把没上传的内容捞回来。
class TxtDraft {
  const TxtDraft(this.text, this.savedAt);

  final String text;
  final DateTime savedAt;
}

class TxtDraftStore {
  TxtDraftStore._();

  static Future<Directory>? _dirFuture;

  static Future<Directory> _dir() {
    return _dirFuture ??= () async {
      final base = await getApplicationSupportDirectory();
      final d = Directory('${base.path}${Platform.pathSeparator}txt_drafts');
      if (!await d.exists()) await d.create(recursive: true);
      return d;
    }();
  }

  static Future<File> _file(String path) async {
    final d = await _dir();
    return File('${d.path}${Platform.pathSeparator}${TxtStore.hash(path)}.txt');
  }

  static Future<void> write(String path, String text) async {
    final o = writeOverride;
    if (o != null) return o(path, text);
    final f = await _file(path);
    // 先写临时文件再改名：写到一半被杀也不会留下半截草稿
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(text, flush: true);
    await tmp.rename(f.path);
  }

  /// 测试用
  static Future<TxtDraft?> Function(String path)? readOverride;
  static Future<void> Function(String path, String text)? writeOverride;

  static Future<TxtDraft?> read(String path) async {
    final o = readOverride;
    if (o != null) return o(path);
    try {
      final f = await _file(path);
      if (!await f.exists()) return null;
      final text = await f.readAsString();
      final stat = await f.stat();
      return TxtDraft(text, stat.modified);
    } catch (_) {
      return null;
    }
  }

  static Future<void> clear(String path) async {
    try {
      final f = await _file(path);
      if (await f.exists()) await f.delete();
      final tmp = File('${f.path}.tmp');
      if (await tmp.exists()) await tmp.delete();
    } catch (_) {}
  }
}
