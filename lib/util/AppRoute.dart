import 'package:flutter/material.dart' hide Text;
import 'package:cloudpavilion/config/AppText.dart';

/// 应用内推入页的统一转场：只做短距离滑动，**不做透明度淡入**。
///
/// 默认的 MaterialPageRoute 在 Android 上是 zoom/fade 系转场，会对页面做
/// 透明度动画；而本应用在设置了自定义背景图时页面底色是透明的（图由
/// 最底层 [AppBackground] 铺），淡入过程等于「先把底层图露出来再收掉」，
/// 视觉上就是背景闪一下。换成纯位移后，配合页面自己铺的
/// `AppPageSurface`，转场全程都是不透明画面，不会跳。
class AppRoute<T> extends PageRouteBuilder<T> {
  AppRoute({
    required WidgetBuilder builder,
    super.settings,
    super.fullscreenDialog,
  }) : super(
          opaque: true,
          transitionDuration: const Duration(milliseconds: 220),
          reverseTransitionDuration: const Duration(milliseconds: 190),
          pageBuilder: (context, animation, secondaryAnimation) =>
              builder(context),
          transitionsBuilder: (context, animation, secondaryAnimation, child) {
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
          },
        );
}

/// 整页从右侧推入 / 收回右侧的转场（音乐播放器这类「独立大页」用）。
///
/// 和 [AppRoute] 的区别：位移是整页宽（1.0），时长更长、曲线更缓，
/// 视觉上是「一张新页面从右边滑过来盖住旧页」，关闭时原路滑回去；
/// 旧页同时被轻微左推（secondaryAnimation），形成层次而不是硬切。
///
/// 必须配合 `AppPageSurface` 使用：页面底色在自定义背景图时是透明的，
/// 不垫一层就会看到下面的页面透出来（也就是「播放器和存储页重叠」）。
class AppSlideRoute<T> extends PageRouteBuilder<T> {
  AppSlideRoute({
    required WidgetBuilder builder,
    super.settings,
    super.fullscreenDialog,
  }) : super(
          opaque: true,
          transitionDuration: const Duration(milliseconds: 300),
          reverseTransitionDuration: const Duration(milliseconds: 260),
          pageBuilder: (context, animation, secondaryAnimation) =>
              builder(context),
          transitionsBuilder: (context, animation, secondaryAnimation, child) {
            final curved = CurvedAnimation(
              parent: animation,
              curve: Curves.easeOutCubic,
              reverseCurve: Curves.easeInCubic,
            );
            // 新页面：从右侧整页滑入
            final slideIn = Tween<Offset>(
              begin: const Offset(1, 0),
              end: Offset.zero,
            ).animate(curved);
            // 旧页面：向左让出 22%，有推压感但不撕裂
            final pushOut = Tween<Offset>(
              begin: Offset.zero,
              end: const Offset(-0.22, 0),
            ).animate(CurvedAnimation(
              parent: secondaryAnimation,
              curve: Curves.easeOutCubic,
              reverseCurve: Curves.easeInCubic,
            ));
            return SlideTransition(
              position: pushOut,
              child: SlideTransition(position: slideIn, child: child),
            );
          },
        );
}
