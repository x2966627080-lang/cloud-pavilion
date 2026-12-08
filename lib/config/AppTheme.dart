import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart' hide Text;
import 'package:cloudpavilion/config/AppText.dart';

/// CloudReve 设计令牌 —— 简约现代风 v1（支持浅色 / 深色 + 个性化配色）
///
/// `dark` 标志由 ThemeController 在主题解析后同步，各组件通过 getter 读取
/// 当前模式的配色。
///
/// [customBg] / [customHeader] / [customNav] / [customAccent] 由「个性化」
/// 页面写入（null = 跟随主题默认值）。为了让所有静态取值仍能拿到正确颜色，
/// 每个令牌都提供了 `xxxOf(darkMode)` 形式，供 [AppTheme] 构造 ThemeData 时
/// 使用（此时 `dark` 还没同步）。
class AppColors {
  /// 当前是否为深色模式（由 [ThemeController] 在 MaterialApp builder 中同步）
  static bool dark = false;

  // ---- 个性化覆盖（null = 默认） ----
  static Color? customBg;
  static Color? customHeader;
  static Color? customNav;
  static Color? customAccent;

  // ---- 个性化背景图 ----
  /// 自定义背景图（本地文件绝对路径，null = 不用图）
  static String? customBgImage;

  /// 背景图模糊程度（0~30 sigma）
  static double bgImageBlur = 0;

  /// 背景图上的遮罩强度（0~0.85）：保证图和卡片的对比度都够
  static double bgImageScrim = 0.42;

  // ---- 顶栏 / 底栏独立皮肤（图片 + 底色透明度 + 模糊） ----
  //
  // 每一栏都是两层：底下铺图（可模糊、可调不透明度），上面盖一层底色
  // （`headerFillAlpha` / `navFillAlpha` 控制它的浓淡）。想让图透出来，
  // 把底色不透明度调低即可；想纯色，就不设图。
  static String? headerImage;
  static double headerImageBlur = 0;
  static double headerImageAlpha = 1;
  static double headerFillAlpha = 1;

  static String? navImage;
  static double navImageBlur = 0;
  static double navImageAlpha = 1;
  static double navFillAlpha = 1;

  /// 是否正在使用背景图。为 true 时页面底色改为透明，
  /// 由 [AppBackground] 在最底层铺图，卡片则转成半透明「毛玻璃」。
  static bool get hasBgImage =>
      customBgImage != null && customBgImage!.isNotEmpty;

  /// 卡片/弹窗的半透明程度：有背景图时略微透出底层，形成玻璃质感，
  /// 但仍保持足够的实底，正文对比度不受影响
  static const int _glassAlpha = 0xE6; // ≈ 90%

  /// 品牌色种子
  static const seed = Color(0xFF2F6BFF);

  // ---- 浅色调色板 ----
  static const lightBg = Color(0xFFF4F6FA);
  static const lightSurface = Color(0xFFFFFFFF);
  static const lightInk = Color(0xFF0B1220);
  static const lightInk2 = Color(0xFF5B6478);
  static const lightInk3 = Color(0xFF9AA3B5);
  static const lightLine = Color(0xFFE8EBF1);
  static const lightPrimary = Color(0xFF2F6BFF);
  static const lightPrimarySoft = Color(0xFFEDF3FF);
  static const lightPrimaryLight = Color(0xFF5B8DEF);

  // ---- 信息蓝（详情等「查看」类操作）----
  static const lightInfo = Color(0xFF0EA5E9);
  static const lightInfoBg = Color(0xFFE0F2FE);

  // ---- 深色调色板 ----
  static const darkBg = Color(0xFF10141B);
  static const darkSurface = Color(0xFF1A1F29);
  static const darkInk = Color(0xFFEDF1F7);
  static const darkInk2 = Color(0xFFA7AFBF);
  static const darkInk3 = Color(0xFF6C7484);
  static const darkLine = Color(0xFF2A303C);
  static const darkPrimary = Color(0xFF6C8CFF);
  static const darkPrimarySoft = Color(0xFF1D2A4A);
  static const darkPrimaryLight = Color(0xFF8AA8FF);

  // ---- 信息蓝（详情等「查看」类操作）----
  static const darkInfo = Color(0xFF38BDF8);
  static const darkInfoBg = Color(0xFF17334A);

  // ---- 语义色（两种模式共用） ----
  static const success = Color(0xFF12B76A);
  static const danger = Color(0xFFE5484D);
  static const lightDangerBg = Color(0xFFFFEEF0);
  static const darkDangerBg = Color(0xFF3A2226);
  static const warning = Color(0xFFF5A623);
  static const lightWarningBg = Color(0xFFFFF3E6);
  static const darkWarningBg = Color(0xFF3A2E1E);

  /// 通用柔和投影色（浅色 4% 深色墨色）
  static const shadow = Color(0x0A0B1220);

  // ---------------------------------------------------------------------------
  // 按「是否深色」解析令牌（AppTheme 构造 ThemeData 用，不依赖已同步的 dark）
  // ---------------------------------------------------------------------------

  /// 画布是否为深色：自定义主背景的亮度说了算，没自定义时跟随主题。
  /// 用背景图时按「图上的遮罩色」判断，避免正文色跟遮罩撞色。
  static bool canvasDarkOf(bool darkMode) {
    final c = customBg;
    if (c == null) return darkMode;
    return c.computeLuminance() < 0.4;
  }

  static Color bgOf(bool darkMode) {
    // 背景图模式下页面底色必须透明，否则图片会被盖住
    if (hasBgImage) return Colors.transparent;
    return customBg ?? (darkMode ? darkBg : lightBg);
  }

  static Color surfaceOf(bool darkMode) {
    if (hasBgImage) {
      // 玻璃卡片：深色模式用深色半透明，浅色用白色半透明
      final base = canvasDarkOf(darkMode) ? darkSurface : lightSurface;
      return base.withValues(alpha: _glassAlpha / 255);
    }
    final c = customBg;
    if (c == null) return darkMode ? darkSurface : lightSurface;
    return canvasDarkOf(darkMode)
        ? Color.lerp(c, Colors.white, 0.08)!
        : Color.lerp(c, Colors.white, 0.66)!;
  }

  static Color headerOf(bool darkMode) {
    final c = customHeader;
    final hasImg = headerImage != null && headerImage!.isNotEmpty;
    final Color base;
    if (c != null) {
      base = c;
    } else if (hasImg) {
      // 有顶栏图时默认底色取卡片色，再按不透明度压上去当「染色」层
      base = canvasDarkOf(darkMode) ? darkSurface : lightSurface;
    } else if (hasBgImage) {
      // 有背景图时顶栏也透出图片（AppBackground 已整屏铺图）
      base = Colors.transparent;
    } else {
      base = bgOf(darkMode);
    }
    // 底色透明度：连自身 alpha 一起压，transparent 仍是 transparent
    return base.withValues(alpha: base.a * headerFillAlpha);
  }

  static Color navOf(bool darkMode) {
    final c = customNav;
    final hasImg = navImage != null && navImage!.isNotEmpty;
    final Color base;
    if (c != null) {
      base = c;
    } else if (hasImg) {
      base = canvasDarkOf(darkMode) ? darkSurface : lightSurface;
    } else if (!hasBgImage) {
      base = surfaceOf(darkMode);
    } else {
      // 玻璃底栏：半透明，透出下面的图
      base = (canvasDarkOf(darkMode) ? darkSurface : lightSurface)
          .withValues(alpha: 0.78);
    }
    return base.withValues(alpha: base.a * navFillAlpha);
  }

  static Color primaryOf(bool darkMode) =>
      customAccent ?? (darkMode ? darkPrimary : lightPrimary);

  // ---------------------------------------------------------------------------
  // 当前模式取值
  // ---------------------------------------------------------------------------

  /// 当前画布是否深色（正文 / 卡片的明暗由它决定）
  static bool get canvasDark => canvasDarkOf(dark);

  /// 页面主背景
  static Color get bg => bgOf(dark);

  /// **不透明**的画布底色。
  ///
  /// 页面主背景 [bg] 在设置了背景图时是透明的（真正铺图的是最底层的
  /// [AppBackground]），但「全屏查看」类页面（图片 / 视频预览）必须自己
  /// 垫一层不透明底：否则图片解码完成之前那几帧会直接露出底下的背景图，
  /// 看上去就是「打开图片时背景闪一下」。
  static Color get solidBg {
    final c = customBg;
    if (c != null && c.a >= 0.999) return c;
    final base = canvasDark ? darkBg : lightBg;
    return c == null ? base : Color.alphaBlend(c, base);
  }

  /// 卡片 / 弹窗 / 输入框底色
  static Color get surface => surfaceOf(dark);

  /// 顶栏底色（默认跟随主背景，可在个性化里单独设置）
  static Color get header => headerOf(dark);

  /// 底部导航底色（默认跟随卡片色，可在个性化里单独设置）
  static Color get navBg => navOf(dark);

  /// 顶栏 / 底栏是否各自挂了自定义背景图
  static bool get hasHeaderImage => headerImage != null && headerImage!.isNotEmpty;
  static bool get hasNavImage => navImage != null && navImage!.isNotEmpty;

  /// 顶栏实际观感是否偏暗：状态栏图标亮度由它决定。
  /// 半透明底色先跟画布合成再算亮度，否则「深色半透明顶栏」会被误判成亮色。
  static bool get headerIsDark {
    final c = headerOf(dark);
    if (c.a >= 0.999) return c.computeLuminance() < 0.55;
    final canvas = canvasDark ? darkBg : lightBg;
    return Color.alphaBlend(c, canvas).computeLuminance() < 0.55;
  }

  static Color get ink => canvasDark ? darkInk : lightInk;
  static Color get ink2 => canvasDark ? darkInk2 : lightInk2;
  static Color get ink3 => canvasDark ? darkInk3 : lightInk3;
  static Color get line => canvasDark ? darkLine : lightLine;

  static Color get primary => primaryOf(canvasDark);

  /// 品牌渐变的高亮端（FAB / 播放按钮等主操作）
  static Color get primaryLight => customAccent != null
      ? Color.lerp(primary, Colors.white, 0.3)!
      : (canvasDark ? darkPrimaryLight : lightPrimaryLight);

  /// 主色浅底（选中胶囊 / 图标底）
  static Color get primarySoft {
    if (customAccent != null) {
      return Color.alphaBlend(
          primary.withValues(alpha: canvasDark ? 0.22 : 0.10), surface);
    }
    return canvasDark ? darkPrimarySoft : lightPrimarySoft;
  }

  /// 信息蓝（详情等「查看」类操作），前景色
  static Color get info => canvasDark ? darkInfo : lightInfo;

  /// 信息蓝浅底
  static Color get infoBg => canvasDark ? darkInfoBg : lightInfoBg;

  /// 警示（分享密码等）浅底
  static Color get warningBg => canvasDark ? darkWarningBg : lightWarningBg;

  /// 危险（删除等）浅底
  static Color get dangerBg => canvasDark ? darkDangerBg : lightDangerBg;

  /// 品牌渐变（对角主操作渐变）
  static List<Color> get brandGradient => [primary, primaryLight];
}

class AppTheme {
  static ThemeData get light => _build(Brightness.light);
  static ThemeData get dark => _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    // 个性化覆盖后的实际配色（不依赖 AppColors.dark 的同步时机）
    final darkCanvas = AppColors.canvasDarkOf(isDark);
    final bgC = AppColors.bgOf(isDark);
    final surfaceC = AppColors.surfaceOf(isDark);
    final headerC = AppColors.headerOf(isDark);
    final navC = AppColors.navOf(isDark);
    final primaryC = AppColors.primaryOf(isDark);
    final inkC = darkCanvas ? AppColors.darkInk : AppColors.lightInk;
    final ink2C = darkCanvas ? AppColors.darkInk2 : AppColors.lightInk2;
    final lineC = darkCanvas ? AppColors.darkLine : AppColors.lightLine;

    final scheme = ColorScheme.fromSeed(
      seedColor: AppColors.customAccent ?? AppColors.seed,
      brightness: brightness,
    ).copyWith(
      primary: primaryC,
      surface: surfaceC,
      error: AppColors.danger,
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: bgC,
      // 全局路由转场：只做位移，不做透明度淡入/缩放。
      // 有自定义背景图时页面底色是透明的，淡入/缩放会把底层背景图透出来再收掉，
      // 视觉上就是「进页面时背景闪一下」。
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: <TargetPlatform, PageTransitionsBuilder>{
          TargetPlatform.android: _SlidePageTransitionsBuilder(),
          TargetPlatform.fuchsia: _SlidePageTransitionsBuilder(),
          TargetPlatform.linux: _SlidePageTransitionsBuilder(),
          TargetPlatform.windows: _SlidePageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
        },
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: headerC,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        foregroundColor: inkC,
        titleTextStyle: TextStyle(
          color: inkC,
          fontSize: 18,
          fontWeight: FontWeight.bold,
        ),
      ),
      dividerTheme: DividerThemeData(
        color: lineC,
        thickness: 1,
        space: 1,
      ),
      // 底栏配色也写进 ThemeData：个性化只改底栏时，
      // 这个对象跟着变，订阅 Theme 的页面才会重建
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: navC,
        elevation: 0,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        // 浅蓝底 + 深色文字，与整体浅色风格统一（深色模式用深蓝底 + 浅色文字）
        backgroundColor:
            darkCanvas ? AppColors.darkPrimarySoft : AppColors.lightPrimarySoft,
        contentTextStyle: TextStyle(
          color: inkC,
          fontSize: 13.5,
          fontWeight: FontWeight.w500,
        ),
        // 整体上移，避免贴底展示
        insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 28),
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surfaceC,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        titleTextStyle: TextStyle(
          color: inkC,
          fontSize: 17,
          fontWeight: FontWeight.w600,
        ),
        contentTextStyle: TextStyle(
          color: ink2C,
          fontSize: 14,
          height: 1.6,
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: primaryC,
          foregroundColor: Colors.white,
          elevation: 0,
          shape: const StadiumBorder(),
          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: primaryC,
        selectionColor: primaryC.withValues(alpha: .25),
        selectionHandleColor: primaryC,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: primaryC,
        linearTrackColor: lineC,
      ),
    );
  }
}

/// 纯位移的页面转场：新页面从右侧轻推入，全程不做透明度变化。
///
/// 默认的 Android 转场（ZoomPageTransitionsBuilder / FadeForwards）会对页面做
/// 淡入与缩放；本应用在设置了自定义背景图时页面底色是透明的，淡入期间底层
/// 背景图会先露出来再被压住，表现为「进页面背景闪一下」。
class _SlidePageTransitionsBuilder extends PageTransitionsBuilder {
  const _SlidePageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    return SlideTransition(
      position: Tween<Offset>(
        begin: const Offset(0.055, 0),
        end: Offset.zero,
      ).animate(curved),
      child: child,
    );
  }
}
