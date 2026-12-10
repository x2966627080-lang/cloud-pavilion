import 'dart:async';
import 'package:flutter/material.dart' hide Text;
import 'package:cloudpavilion/config/AppText.dart';

import 'AppTheme.dart';
import 'Personalization.dart';
import 'SkinImage.dart';

/// 顶栏 / 底栏的皮肤层。
///
/// 自下而上三层：
/// 1. 背景图（可选，模糊已预渲染，按 `imageAlpha` 调浓淡）
/// 2. 底色（`AppColors.header` / `AppColors.navBg`，已含不透明度）
/// 3. 页面内容
///
/// 它自己监听个性化变化，所以「只换顶栏图」这种没改 ThemeData 的操作也会
/// 立刻生效，不需要各页面各自接线。
class BarSkin extends StatefulWidget {
  final Widget child;

  /// true = 顶栏（读 header 那套字段），false = 底栏（读 nav 那套）
  final bool header;

  /// 底栏是圆角胶囊，需要把图裁进圆角里
  final BorderRadius? radius;

  /// 内容撑不起尺寸时（AppBar 的 flexibleSpace）强制铺满可用区域
  final bool expand;

  const BarSkin({
    super.key,
    required this.child,
    required this.header,
    this.radius,
    this.expand = false,
  });

  @override
  State<BarSkin> createState() => _BarSkinState();
}

class _BarSkinState extends State<BarSkin> {
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    Personalization.revision.addListener(_onChanged);
    Personalization.imageFx.addListener(_onChanged);
    // 首次挂载时如果缓存里没有（比如刚选了图就跳页），主动烘一次
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _kick(load: true);
    });
  }

  @override
  void dispose() {
    Personalization.revision.removeListener(_onChanged);
    Personalization.imageFx.removeListener(_onChanged);
    _debounce?.cancel();
    super.dispose();
  }

  String? get _path =>
      widget.header ? AppColors.headerImage : AppColors.navImage;

  double get _blur =>
      widget.header ? AppColors.headerImageBlur : AppColors.navImageBlur;

  void _onChanged() {
    if (!mounted) return;
    _kick(load: false);
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 45), () {
      if (mounted) _kick(load: true);
    });
  }

  void _kick({required bool load}) {
    final p = _path;
    if (p == null || p.isEmpty) {
      setState(() {});
      return;
    }
    if (SkinImage.cached(p, _blur) != null) {
      setState(() {});
      return;
    }
    if (!load) return;
    final blur = _blur;
    SkinImage.get(p, blur).then((im) {
      if (!mounted || im == null) return;
      if (_path != p || (_blur - blur).abs() > 0.51) return;
      setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final path = _path;
    // 拖动模糊时精确档位还没烘好：用最接近的一档顶着，不会闪成空
    final img = SkinImage.cached(path, _blur) ?? SkinImage.nearest(path, _blur);
    final imgAlpha =
        (widget.header ? AppColors.headerImageAlpha : AppColors.navImageAlpha)
            .clamp(0.0, 1.0);
    final fill = widget.header ? AppColors.header : AppColors.navBg;

    Widget content = Stack(
      // passthrough：尺寸交给 child（顶栏内容 / 底栏胶囊），图铺满即可
      fit: widget.expand ? StackFit.expand : StackFit.passthrough,
      children: [
        if (img != null && imgAlpha > 0.01)
          Positioned.fill(
            child: Opacity(
              opacity: imgAlpha,
              child: RawImage(
                image: img,
                fit: BoxFit.cover,
                filterQuality: FilterQuality.low,
              ),
            ),
          ),
        Positioned.fill(child: ColoredBox(color: fill)),
        widget.child,
      ],
    );

    final radius = widget.radius;
    if (radius != null) {
      content = ClipRRect(borderRadius: radius, child: content);
    }
    return content;
  }
}
