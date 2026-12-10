import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart' hide Text;
import 'package:cloudpavilion/config/AppText.dart';
import 'package:path_provider/path_provider.dart';

import '../util/SpUtils.dart';
import 'AppTheme.dart';
import 'SkinImage.dart';

/// 一个可选色板项
class SkinSwatch {
  /// 展示名
  final String label;

  /// 颜色；null 表示「跟随默认 / 跟随主背景」
  final Color? color;

  const SkinSwatch(this.label, this.color);
}

/// 个性化配色（主背景 / 顶栏 / 底栏 / 主题色）+ 背景图 + 顶栏底栏皮肤
///
/// 颜色写进 [AppColors] 的 custom 字段后，把 [revision] 加一：main.dart 监听
/// 它重建 MaterialApp，ThemeData 变成新的实例，所有 `Theme.of(context)` 的
/// 页面跟着重建，静态令牌（AppColors.bg 等）也会读到新值。
class Personalization {
  static const _kBg = 'skinBg';
  static const _kHeader = 'skinHeader';
  static const _kNav = 'skinNav';
  static const _kAccent = 'skinAccent';
  static const _kBgImage = 'skinBgImage';
  static const _kBgImageBlur = 'skinBgImageBlur';
  static const _kBgImageScrim = 'skinBgImageScrim';

  // 顶栏 / 底栏独立皮肤
  static const _kHeaderImage = 'skinHeaderImage';
  static const _kHeaderBlur = 'skinHeaderBlur';
  static const _kHeaderImgAlpha = 'skinHeaderImgAlpha';
  static const _kHeaderFillAlpha = 'skinHeaderFillAlpha';
  static const _kNavImage = 'skinNavImage';
  static const _kNavBlur = 'skinNavBlur';
  static const _kNavImgAlpha = 'skinNavImgAlpha';
  static const _kNavFillAlpha = 'skinNavFillAlpha';

  /// 任一配色变化时自增，用于全局重建
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  /// 图片类调整（模糊 / 图片不透明度）变化时自增。
  ///
  /// 单独一条通道：这些值只影响图片层的绘制，不需要重建 MaterialApp
  /// 和整棵主题树——拖滑块时每帧重建 ThemeData 会明显掉帧。
  static final ValueNotifier<int> imageFx = ValueNotifier<int>(0);

  /// 拖滑块时每一帧都会调 setXxx：先把值写进内存 + 通知重绘，
  /// 落盘合并成一次（SharedPreferences 每次都序列化整个文件，
  /// 一秒钟写几十遍会明显拖慢拖动）。
  static Timer? _persistTimer;
  static final Map<String, double> _pendingDoubles = <String, double>{};

  static void _persistDouble(String key, double v) {
    _pendingDoubles[key] = v;
    _persistTimer?.cancel();
    _persistTimer = Timer(const Duration(milliseconds: 320), _flushDoubles);
  }

  static void _flushDoubles() {
    _persistTimer?.cancel();
    _persistTimer = null;
    if (_pendingDoubles.isEmpty) return;
    final pending = Map<String, double>.from(_pendingDoubles);
    _pendingDoubles.clear();
    pending.forEach((k, v) {
      SpUtils.setDouble(k, v);
    });
  }


  // ---------------------------------------------------------------------------
  // 色板（浅色主题给浅色系，深色主题给深色系，避免文字对比度崩掉）
  // ---------------------------------------------------------------------------

  static List<SkinSwatch> bgSwatches({required bool dark}) => dark
      ? const [
          SkinSwatch('默认', null),
          SkinSwatch('深夜', Color(0xFF10141B)),
          SkinSwatch('纯黑', Color(0xFF0B0D10)),
          SkinSwatch('石墨', Color(0xFF151A21)),
          SkinSwatch('深海', Color(0xFF0E1A2B)),
          SkinSwatch('松林', Color(0xFF101C18)),
          SkinSwatch('暗紫', Color(0xFF1A1326)),
          SkinSwatch('咖啡', Color(0xFF1E1712)),
        ]
      : const [
          SkinSwatch('默认', null),
          SkinSwatch('纯白', Color(0xFFFFFFFF)),
          SkinSwatch('雾白', Color(0xFFF4F6FA)),
          SkinSwatch('奶白', Color(0xFFFAF6EF)),
          SkinSwatch('浅蓝', Color(0xFFEDF3FF)),
          SkinSwatch('浅绿', Color(0xFFEDF7F0)),
          SkinSwatch('浅粉', Color(0xFFFDF1F5)),
          SkinSwatch('浅紫', Color(0xFFF4F0FB)),
          SkinSwatch('浅灰', Color(0xFFECEEF2)),
        ];

  static List<SkinSwatch> headerSwatches({required bool dark}) => dark
      ? const [
          SkinSwatch('跟随背景', null),
          SkinSwatch('深灰', Color(0xFF1A1F29)),
          SkinSwatch('深夜', Color(0xFF10141B)),
          SkinSwatch('深蓝', Color(0xFF15243A)),
          SkinSwatch('深绿', Color(0xFF14251F)),
          SkinSwatch('暗紫', Color(0xFF221931)),
        ]
      : const [
          SkinSwatch('跟随背景', null),
          SkinSwatch('纯白', Color(0xFFFFFFFF)),
          SkinSwatch('雾白', Color(0xFFF4F6FA)),
          SkinSwatch('浅蓝', Color(0xFFEDF3FF)),
          SkinSwatch('浅绿', Color(0xFFEDF7F0)),
          SkinSwatch('浅粉', Color(0xFFFDF1F5)),
          SkinSwatch('浅紫', Color(0xFFF4F0FB)),
        ];

  static List<SkinSwatch> navSwatches({required bool dark}) =>
      headerSwatches(dark: dark);

  static const List<SkinSwatch> accentSwatches = [
    SkinSwatch('默认', null),
    SkinSwatch('海青', Color(0xFF06B6D4)),
    SkinSwatch('翠绿', Color(0xFF10B981)),
    SkinSwatch('紫罗兰', Color(0xFF7C5CFF)),
    SkinSwatch('樱花粉', Color(0xFFEC4899)),
    SkinSwatch('琥珀', Color(0xFFF59E0B)),
    SkinSwatch('珊瑚红', Color(0xFFE5484D)),
    SkinSwatch('石墨蓝', Color(0xFF4B5A78)),
  ];

  // ---------------------------------------------------------------------------
  // 读写
  // ---------------------------------------------------------------------------

  static Future<void> load() async {
    final v = await Future.wait([
      SpUtils.getString(_kBg),
      SpUtils.getString(_kHeader),
      SpUtils.getString(_kNav),
      SpUtils.getString(_kAccent),
      SpUtils.getString(_kBgImage),
      SpUtils.getDouble(_kBgImageBlur, 0),
      SpUtils.getDouble(_kBgImageScrim, 0.42),
      SpUtils.getString(_kHeaderImage),
      SpUtils.getDouble(_kHeaderBlur, 0),
      SpUtils.getDouble(_kHeaderImgAlpha, 1),
      SpUtils.getDouble(_kHeaderFillAlpha, 1),
      SpUtils.getString(_kNavImage),
      SpUtils.getDouble(_kNavBlur, 0),
      SpUtils.getDouble(_kNavImgAlpha, 1),
      SpUtils.getDouble(_kNavFillAlpha, 1),
    ]);
    AppColors.customBg = _parse(v[0] as String);
    AppColors.customHeader = _parse(v[1] as String);
    AppColors.customNav = _parse(v[2] as String);
    AppColors.customAccent = _parse(v[3] as String);
    // 皮肤图文件可能被系统清理或用户手动删掉：不存在就当没设置，
    // 否则首帧会铺一张破图
    AppColors.customBgImage = _existing(v[4] as String);
    AppColors.bgImageBlur = (v[5] as double).clamp(0, 30).toDouble();
    AppColors.bgImageScrim = (v[6] as double).clamp(0, 0.85).toDouble();
    AppColors.headerImage = _existing(v[7] as String);
    AppColors.headerImageBlur = (v[8] as double).clamp(0, 30).toDouble();
    AppColors.headerImageAlpha = (v[9] as double).clamp(0, 1).toDouble();
    AppColors.headerFillAlpha = (v[10] as double).clamp(0, 1).toDouble();
    AppColors.navImage = _existing(v[11] as String);
    AppColors.navImageBlur = (v[12] as double).clamp(0, 30).toDouble();
    AppColors.navImageAlpha = (v[13] as double).clamp(0, 1).toDouble();
    AppColors.navFillAlpha = (v[14] as double).clamp(0, 1).toDouble();
    revision.value++;
  }

  /// 把当前所有皮肤图提前烘好（启动时调用，首帧就有图，不会闪一下）
  static Future<void> prepareSkins() async {
    await Future.wait([
      if (AppColors.customBgImage != null)
        SkinImage.get(AppColors.customBgImage!, AppColors.bgImageBlur),
      if (AppColors.headerImage != null)
        SkinImage.get(AppColors.headerImage!, AppColors.headerImageBlur),
      if (AppColors.navImage != null)
        SkinImage.get(AppColors.navImage!, AppColors.navImageBlur),
    ]);
  }

  static Future<void> setBg(Color? c) async {
    AppColors.customBg = c;
    revision.value++;
    await SpUtils.setString(_kBg, _hex(c));
  }

  static Future<void> setHeader(Color? c) async {
    AppColors.customHeader = c;
    revision.value++;
    await SpUtils.setString(_kHeader, _hex(c));
  }

  static Future<void> setNav(Color? c) async {
    AppColors.customNav = c;
    revision.value++;
    await SpUtils.setString(_kNav, _hex(c));
  }

  static Future<void> setAccent(Color? c) async {
    AppColors.customAccent = c;
    revision.value++;
    await SpUtils.setString(_kAccent, _hex(c));
  }

  // ---------------------------------------------------------------------------
  // 背景图
  // ---------------------------------------------------------------------------

  /// 把用户选的图复制进应用私有目录再启用。
  ///
  /// 不能直接用相册里的原路径：那是 MediaStore 的临时路径，重启或清理后
  /// 就失效了。复制一份（并删掉上一张）才能长期当皮肤用。
  static Future<String?> setBgImageFromFile(String srcPath) async {
    final dest = await _copyInto(srcPath, 'bg');
    if (dest == null) return null;
    final old = AppColors.customBgImage;
    AppColors.customBgImage = dest;
    // 默认给一点模糊和遮罩，直接铺原图会看不清字
    if (AppColors.bgImageBlur <= 0) AppColors.bgImageBlur = 8;
    revision.value++;
    await SpUtils.setString(_kBgImage, dest);
    _persistDouble(_kBgImageBlur, AppColors.bgImageBlur);
    _persistDouble(_kBgImageScrim, AppColors.bgImageScrim);
    _deleteQuietly(old, dest);
    return dest;
  }

  static Future<void> clearBgImage() async {
    final old = AppColors.customBgImage;
    AppColors.customBgImage = null;
    revision.value++;
    await SpUtils.setString(_kBgImage, '');
    _deleteQuietly(old, null);
  }

  static Future<void> setBgImageBlur(double v) async {
    AppColors.bgImageBlur = v.clamp(0, 30).toDouble();
    imageFx.value++;
    await SpUtils.setDouble(_kBgImageBlur, AppColors.bgImageBlur);
  }

  static Future<void> setBgImageScrim(double v) async {
    AppColors.bgImageScrim = v.clamp(0, 0.85).toDouble();
    imageFx.value++;
    await SpUtils.setDouble(_kBgImageScrim, AppColors.bgImageScrim);
  }

  // ---------------------------------------------------------------------------
  // 顶栏 / 底栏皮肤
  // ---------------------------------------------------------------------------

  static Future<String?> setHeaderImageFromFile(String srcPath) =>
      _setBarImage(header: true, srcPath: srcPath);

  static Future<String?> setNavImageFromFile(String srcPath) =>
      _setBarImage(header: false, srcPath: srcPath);

  static Future<void> clearHeaderImage() => _clearBarImage(true);

  static Future<void> clearNavImage() => _clearBarImage(false);

  static Future<void> setHeaderImageBlur(double v) async {
    AppColors.headerImageBlur = v.clamp(0, 30).toDouble();
    imageFx.value++;
    _persistDouble(_kHeaderBlur, AppColors.headerImageBlur);
  }

  static Future<void> setHeaderImageAlpha(double v) async {
    AppColors.headerImageAlpha = v.clamp(0, 1).toDouble();
    imageFx.value++;
    _persistDouble(_kHeaderImgAlpha, AppColors.headerImageAlpha);
  }

  static Future<void> setHeaderFillAlpha(double v) async {
    AppColors.headerFillAlpha = v.clamp(0, 1).toDouble();
    // 底色浓度进了 ThemeData（AppBar / 页面取色），必须走全局重建
    revision.value++;
    await SpUtils.setDouble(_kHeaderFillAlpha, AppColors.headerFillAlpha);
  }

  static Future<void> setNavImageBlur(double v) async {
    AppColors.navImageBlur = v.clamp(0, 30).toDouble();
    imageFx.value++;
    _persistDouble(_kNavBlur, AppColors.navImageBlur);
  }

  static Future<void> setNavImageAlpha(double v) async {
    AppColors.navImageAlpha = v.clamp(0, 1).toDouble();
    imageFx.value++;
    _persistDouble(_kNavImgAlpha, AppColors.navImageAlpha);
  }

  static Future<void> setNavFillAlpha(double v) async {
    AppColors.navFillAlpha = v.clamp(0, 1).toDouble();
    revision.value++;
    await SpUtils.setDouble(_kNavFillAlpha, AppColors.navFillAlpha);
  }

  static Future<String?> _setBarImage({
    required bool header,
    required String srcPath,
  }) async {
    final dest = await _copyInto(srcPath, header ? 'header' : 'nav');
    if (dest == null) return null;
    final old = header ? AppColors.headerImage : AppColors.navImage;
    if (header) {
      AppColors.headerImage = dest;
      // 第一次上图时把底色调淡，否则不透明的底色会把图整个盖住
      if (AppColors.headerFillAlpha > 0.9) AppColors.headerFillAlpha = 0.12;
    } else {
      AppColors.navImage = dest;
      if (AppColors.navFillAlpha > 0.9) AppColors.navFillAlpha = 0.35;
    }
    revision.value++;
    await Future.wait([
      SpUtils.setString(header ? _kHeaderImage : _kNavImage, dest),
      SpUtils.setDouble(
          header ? _kHeaderFillAlpha : _kNavFillAlpha,
          header ? AppColors.headerFillAlpha : AppColors.navFillAlpha),
    ]);
    _deleteQuietly(old, dest);
    return dest;
  }

  static Future<void> _clearBarImage(bool header) async {
    final old = header ? AppColors.headerImage : AppColors.navImage;
    if (header) {
      AppColors.headerImage = null;
      AppColors.headerFillAlpha = 1;
    } else {
      AppColors.navImage = null;
      AppColors.navFillAlpha = 1;
    }
    revision.value++;
    await Future.wait([
      SpUtils.setString(header ? _kHeaderImage : _kNavImage, ''),
      SpUtils.setDouble(
          header ? _kHeaderFillAlpha : _kNavFillAlpha, 1),
    ]);
    _deleteQuietly(old, null);
  }

  /// 复制进 `<appSupport>/skin/`，失败或格式不支持返回 null
  static Future<String?> _copyInto(String srcPath, String prefix) async {
    try {
      // 只接受 Flutter 能稳定解码的位图格式。
      // HEIC/DNG 这类靠系统缩略图才能显示的格式，交给解码器会解不出来
      final lower = srcPath.toLowerCase();
      const okExt = ['.jpg', '.jpeg', '.png', '.webp', '.bmp', '.gif'];
      if (!okExt.any(lower.endsWith)) return null;

      final dir = await getApplicationSupportDirectory();
      final skinDir = Directory('${dir.path}/skin');
      if (!skinDir.existsSync()) skinDir.createSync(recursive: true);
      final dot = srcPath.lastIndexOf('.');
      final ext =
          (dot > 0 && dot > srcPath.length - 6) ? srcPath.substring(dot) : '.jpg';
      final dest =
          '${skinDir.path}/${prefix}_${DateTime.now().millisecondsSinceEpoch}$ext';
      await File(srcPath).copy(dest);
      // 校验复制结果，避免启用一张 0 字节的图
      if (!File(dest).existsSync() || await File(dest).length() < 1024) {
        try {
          File(dest).deleteSync();
        } catch (_) {}
        return null;
      }
      return dest;
    } catch (_) {
      return null;
    }
  }

  /// 删旧图：只在确实换了文件时删，失败静默（皮肤图不值得抛错打断用户）
  static void _deleteQuietly(String? old, String? keep) {
    if (old == null || old.isEmpty || old == keep) return;
    try {
      final f = File(old);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }

  static Future<void> reset() async {
    _persistTimer?.cancel();
    _persistTimer = null;
    _pendingDoubles.clear();
    final olds = [
      AppColors.customBgImage,
      AppColors.headerImage,
      AppColors.navImage,
    ];
    AppColors.customBg = null;
    AppColors.customHeader = null;
    AppColors.customNav = null;
    AppColors.customAccent = null;
    AppColors.customBgImage = null;
    AppColors.bgImageBlur = 0;
    AppColors.bgImageScrim = 0.42;
    AppColors.headerImage = null;
    AppColors.headerImageBlur = 0;
    AppColors.headerImageAlpha = 1;
    AppColors.headerFillAlpha = 1;
    AppColors.navImage = null;
    AppColors.navImageBlur = 0;
    AppColors.navImageAlpha = 1;
    AppColors.navFillAlpha = 1;
    revision.value++;
    for (final o in olds) {
      _deleteQuietly(o, null);
    }
    await Future.wait([
      SpUtils.setString(_kBg, ''),
      SpUtils.setString(_kHeader, ''),
      SpUtils.setString(_kNav, ''),
      SpUtils.setString(_kAccent, ''),
      SpUtils.setString(_kBgImage, ''),
      SpUtils.setDouble(_kBgImageBlur, 0),
      SpUtils.setDouble(_kBgImageScrim, 0.42),
      SpUtils.setString(_kHeaderImage, ''),
      SpUtils.setDouble(_kHeaderBlur, 0),
      SpUtils.setDouble(_kHeaderImgAlpha, 1),
      SpUtils.setDouble(_kHeaderFillAlpha, 1),
      SpUtils.setString(_kNavImage, ''),
      SpUtils.setDouble(_kNavBlur, 0),
      SpUtils.setDouble(_kNavImgAlpha, 1),
      SpUtils.setDouble(_kNavFillAlpha, 1),
    ]);
  }

  static String _existing(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return '';
    return File(s).existsSync() ? s : '';
  }

  static String _hex(Color? c) {
    if (c == null) return '';
    final v = c.toARGB32() & 0xFFFFFF;
    return '#${v.toRadixString(16).padLeft(6, '0')}';
  }

  static Color? _parse(String raw) {
    final s = raw.trim();
    if (s.length != 7 || !s.startsWith('#')) return null;
    final v = int.tryParse(s.substring(1), radix: 16);
    if (v == null) return null;
    return Color(0xFF000000 | v);
  }
}
