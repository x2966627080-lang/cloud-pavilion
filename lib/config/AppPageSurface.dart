import 'dart:ui' as ui;

import 'package:flutter/material.dart' hide Text;
import 'package:cloudpavilion/config/AppText.dart';

import 'AppTheme.dart';
import 'SkinImage.dart';

/// 推入路由（分类下钻、设置页等）自己的背景层。
///
/// 为什么需要它：`AppColors.bg` 在设置了自定义背景图时是**透明**的，
/// 图为 `AppBackground` 在最底层统一铺。推入新路由时，新页面全透明，
/// 转场过程中底下那层背景图会被系统默认转场（zoom / fade）反复重绘，
/// 看上去就是「点进分类，背景图闪一下」。
///
/// 所以让每个推入的页面自己画一份背景（与 [AppBackground] 完全同一张
/// 预渲染位图，同步绘制，零解码），转场期间新页面始终是不透明的，
/// 背景就不会跳。
class AppPageSurface extends StatelessWidget {
  final Widget child;

  const AppPageSurface({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final path = AppColors.customBgImage;
    if (path == null || path.isEmpty) {
      // 没有背景图：给一层不透明底色，避免转场时透出下层
      return ColoredBox(color: AppColors.solidBg, child: child);
    }

    final ui.Image? img = SkinImage.cached(path, AppColors.bgImageBlur);
    final scrim = AppColors.bgImageScrim;
    final dark = AppColors.canvasDark;

    return Stack(
      fit: StackFit.expand,
      children: [
        if (img != null)
          Positioned.fill(
            child: RawImage(
              image: img,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.low,
            ),
          )
        else
          // 预渲染还没就绪：先用不透明底色垫着，绝不留下透明空洞
          Positioned.fill(child: ColoredBox(color: AppColors.solidBg)),
        if (img != null)
          Positioned.fill(
            child: ColoredBox(
              color:
                  (dark ? Colors.black : Colors.white).withValues(alpha: scrim),
            ),
          ),
        child,
      ],
    );
  }
}
