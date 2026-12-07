import 'package:flutter/material.dart';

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
