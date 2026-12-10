import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart' hide Text;
import 'package:cloudpavilion/config/AppText.dart';

import 'AppTheme.dart';
import 'Personalization.dart';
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
///
/// 因为这份背景是**画在页面自己身上**的，在「个性化」里拖模糊 / 遮罩滑块时
/// 必须由它自己跟着重绘 —— 以前是纯 StatelessWidget，只读一次值，于是
/// 调完要退出页面（重新 build）才看得到效果。
class AppPageSurface extends StatefulWidget {
  final Widget child;

  const AppPageSurface({super.key, required this.child});

  @override
  State<AppPageSurface> createState() => _AppPageSurfaceState();
}

class _AppPageSurfaceState extends State<AppPageSurface> {
  /// 正在烘焙中的 (路径|档位)，避免每次重建都重复发起
  String? _pending;

  /// 拖滑块时「先重绘、后烘图」：连续拖动不会把一串档位同时丢去解码
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    Personalization.revision.addListener(_onChanged);
    Personalization.imageFx.addListener(_onChanged);
    // 首帧：缓存里没有就烘一张（比如刚选完图就跳过来）
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _kick();
    });
  }

  @override
  void dispose() {
    Personalization.revision.removeListener(_onChanged);
    Personalization.imageFx.removeListener(_onChanged);
    _debounce?.cancel();
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    // 值已经变了，先重绘一帧（模糊还没烘好时会退到「最接近的档位」或
    // 上一张，不会闪成纯色底），手稍停再把新档位丢去烘焙。
    setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 45), () {
      if (mounted) _kick();
    });
  }

  /// 目标档位不在缓存里就烘一张（异步，完成后自己 setState）
  void _kick() {
    final path = AppColors.customBgImage;
    if (path == null || path.isEmpty) return;
    final blur = AppColors.bgImageBlur;
    if (SkinImage.cached(path, blur) != null) {
      // 别处（AppBackground / BarSkin）已经烘好了：直接换成那一张
      if (mounted) setState(() {});
      return;
    }
    final key = '$path|${blur.round()}';
    if (_pending == key) return;
    _pending = key;
    SkinImage.get(path, blur).then((im) {
      if (!mounted) return;
      _pending = null;
      if (im == null) return;
      // 期间可能又拖了：值对不上就不管，等更晚那次的结果
      if (AppColors.customBgImage != path ||
          (AppColors.bgImageBlur - blur).abs() > 0.51) {
        return;
      }
      setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final path = AppColors.customBgImage;
    if (path == null || path.isEmpty) {
      // 没有背景图：给一层不透明底色，避免转场时透出下层
      return ColoredBox(color: AppColors.solidBg, child: widget.child);
    }

    final double blur = AppColors.bgImageBlur;
    // 精确档位 → 最接近的档位（拖动时先顶住）→ 纯色垫底
    final ui.Image? img =
        SkinImage.cached(path, blur) ?? SkinImage.nearest(path, blur);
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
        widget.child,
      ],
    );
  }
}
