import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart' hide Text;
import 'package:cloudpavilion/config/AppText.dart';

import 'AppTheme.dart';
import 'Personalization.dart';
import 'SkinImage.dart';

/// 全局背景层：自定义背景图 + 模糊 + 遮罩，铺在所有页面之下。
///
/// 放在 `MaterialApp.builder` 里包住 Navigator，所以页面、弹窗、底部弹层
/// 都浮在这张图上面。配合 [AppColors]：有背景图时页面底色变透明、
/// 卡片变成半透明「毛玻璃」，图才透得出来。
///
/// 图由 [SkinImage] 预渲染成一张小位图（模糊已经烘进去），这里只做同步
/// 绘制：路由切换、Activity 重建、拖动滑块都不会出现「先空一帧再闪出来」，
/// 也没有每帧高斯模糊的开销。
class AppBackground extends StatefulWidget {
  final Widget child;

  const AppBackground({super.key, required this.child});

  @override
  State<AppBackground> createState() => _AppBackgroundState();
}

class _AppBackgroundState extends State<AppBackground> {
  ui.Image? _img;
  int _token = 0;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    Personalization.revision.addListener(_onSkinChanged);
    Personalization.imageFx.addListener(_onSkinChanged);
    // 启动时通常已经预热过（见 Personalization.prepareSkins），这里直接命中缓存
    final path = AppColors.customBgImage;
    if (path != null && path.isNotEmpty) {
      _img = SkinImage.cached(path, AppColors.bgImageBlur);
      if (_img == null) _load(path, AppColors.bgImageBlur);
    }
  }

  @override
  void dispose() {
    Personalization.revision.removeListener(_onSkinChanged);
    Personalization.imageFx.removeListener(_onSkinChanged);
    _debounce?.cancel();
    super.dispose();
  }

  void _onSkinChanged() {
    if (!mounted) return;
    final path = AppColors.customBgImage;
    if (path == null || path.isEmpty) {
      if (_img != null) setState(() => _img = null);
      return;
    }
    final hit = SkinImage.cached(path, AppColors.bgImageBlur);
    if (hit != null) {
      // 图没变但遮罩 / 浓度可能变了：必须重绘一帧。
      // 以前这里用 identical 判断后直接 return，于是「拖遮罩滑块画面不动」。
      setState(() {
        if (!identical(hit, _img)) _img = hit;
      });
      return;
    }
    // 拖模糊滑块时每帧都会通知：先按原图画着（图本身没变），
    // 等手稍微停一下再烘新档位，避免连续重解压
    if (_img != null) setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 45), () {
      if (!mounted) return;
      final p = AppColors.customBgImage;
      if (p != null && p.isNotEmpty) _load(p, AppColors.bgImageBlur);
    });
  }

  void _load(String path, double blur) {
    final token = ++_token;
    SkinImage.get(path, blur).then((im) {
      if (!mounted || token != _token || im == null) return;
      // 加载期间设置可能又变了，重新确认一次
      if (AppColors.customBgImage != path ||
          (AppColors.bgImageBlur - blur).abs() > 0.51) {
        return;
      }
      setState(() => _img = im);
    });
  }

  @override
  Widget build(BuildContext context) {
    final path = AppColors.customBgImage;
    if (path == null || path.isEmpty) return widget.child;

    final img = _img;
    // 图还没烘好 / 解码失败：先用纯色垫底。绝不返回「透明页 + 空底层」，
    // 否则页面底色透明会直接透出黑屏
    if (img == null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(
            color: AppColors.canvasDark ? AppColors.darkBg : AppColors.lightBg,
          ),
          widget.child,
        ],
      );
    }

    final scrim = AppColors.bgImageScrim;
    final dark = AppColors.canvasDark;

    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 预渲染好的位图：同步绘制，没有任何滤镜和解析
          Positioned.fill(
            child: RawImage(
              image: img,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.low,
            ),
          ),
          // 遮罩：浅色主题提亮、深色主题压暗，保证卡片与文字对比度
          Positioned.fill(
            child: ColoredBox(
              color:
                  (dark ? Colors.black : Colors.white).withValues(alpha: scrim),
            ),
          ),
          widget.child,
        ],
      ),
    );
  }
}
