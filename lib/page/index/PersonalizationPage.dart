import 'dart:io';

import 'package:flutter/material.dart' hide Text;
import 'package:cloudpavilion/config/AppText.dart';

import 'package:cloudpavilion/util/AppRoute.dart';
import 'package:cloudpavilion/config/AppPageSurface.dart';
import 'package:cloudpavilion/config/AppTheme.dart';
import 'package:cloudpavilion/config/AppWidgets.dart';
import 'package:cloudpavilion/config/Personalization.dart';
import 'package:cloudpavilion/page/index/localMedia.dart';

/// 个性化：主题色 / 主背景 / 顶栏 / 底栏 可分别设置（颜色、透明度、图片、模糊）
class PersonalizationPage extends StatelessWidget {
  const PersonalizationPage({super.key});

  @override
  Widget build(BuildContext context) {
    // 订阅主题：颜色一改 ThemeData 就是新实例，这里跟着重建
    Theme.of(context);
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: Column(
        children: [
          HeaderBand(
            padding: const EdgeInsets.symmetric(horizontal: pagePad),
            child: PageHeader(
              title: '个性化',
              secondary: true,
              leading: IconTile(
                icon: Icons.arrow_back_ios_new,
                filled: false,
                compact: true,
                onTap: () => Navigator.pop(context),
              ),
            ),
          ),
          Expanded(
            child: ValueListenableBuilder<int>(
              valueListenable: Personalization.revision,
              builder: (context, _, __) {
                final dark = AppColors.canvasDark;
                return ListView(
                  padding: const EdgeInsets.fromLTRB(pagePad, 8, pagePad, 28),
                  children: [
                    _SectionTitle(
                      title: '主背景',
                      hint: '页面底色，也可换成自己的图片',
                    ),
                    _Card(
                      children: [
                        _swatches(
                          context,
                          swatches: Personalization.bgSwatches(dark: dark),
                          current: AppColors.customBg,
                          fallback: _solid(AppColors.bg),
                          pickerTitle: '主背景颜色',
                          onPick: Personalization.setBg,
                        ),
                        _Divider(),
                        _ImageRow(
                          thumbPath: AppColors.customBgImage,
                          thumbWidth: 74,
                          thumbHeight: 48,
                          emptyLabel: '还没有背景图',
                          filledLabel: '已铺满整个页面',
                          onPick: () async {
                            final p = await _pickLocalImage(context);
                            if (p == null) return;
                            final ok =
                                await Personalization.setBgImageFromFile(p);
                            if (ok == null && context.mounted) {
                              _toast(context, '这张图读不出来，换一张试试');
                            }
                          },
                          onClear: Personalization.clearBgImage,
                        ),
                        if (AppColors.hasBgImage) ...[
                          _Slider(
                            label: '模糊',
                            value: AppColors.bgImageBlur,
                            max: 30,
                            suffix: 'px',
                            icon: Icons.blur_on,
                            onChanged: Personalization.setBgImageBlur,
                          ),
                          _Slider(
                            label: '遮罩',
                            value: AppColors.bgImageScrim * 100,
                            max: 85,
                            suffix: '%',
                            icon: Icons.contrast,
                            onChanged: (v) =>
                                Personalization.setBgImageScrim(v / 100),
                          ),
                        ],
                      ],
                    ),
                    _SectionTitle(
                      title: '顶栏',
                      hint: '标题所在的那一条，可单独配色 / 换图',
                    ),
                    _Card(
                      children: [
                        _swatches(
                          context,
                          swatches: Personalization.headerSwatches(dark: dark),
                          current: AppColors.customHeader,
                          fallback: _solid(AppColors.header),
                          pickerTitle: '顶栏颜色',
                          onPick: Personalization.setHeader,
                        ),
                        _Slider(
                          label: '不透明',
                          value: AppColors.headerFillAlpha * 100,
                          max: 100,
                          suffix: '%',
                          icon: Icons.opacity,
                          onChanged: (v) =>
                              Personalization.setHeaderFillAlpha(v / 100),
                        ),
                        _Divider(),
                        _ImageRow(
                          thumbPath: AppColors.headerImage,
                          thumbWidth: 74,
                          thumbHeight: 48,
                          emptyLabel: '顶栏用纯色',
                          filledLabel: '顶栏使用自定义图片',
                          onPick: () async {
                            final p = await _pickLocalImage(context);
                            if (p == null) return;
                            final ok =
                                await Personalization.setHeaderImageFromFile(p);
                            if (ok == null && context.mounted) {
                              _toast(context, '这张图读不出来，换一张试试');
                            }
                          },
                          onClear: Personalization.clearHeaderImage,
                        ),
                        if (AppColors.hasHeaderImage) ...[
                          _Slider(
                            label: '图浓度',
                            value: AppColors.headerImageAlpha * 100,
                            max: 100,
                            suffix: '%',
                            icon: Icons.water_drop_outlined,
                            onChanged: (v) =>
                                Personalization.setHeaderImageAlpha(v / 100),
                          ),
                          _Slider(
                            label: '模糊',
                            value: AppColors.headerImageBlur,
                            max: 30,
                            suffix: 'px',
                            icon: Icons.blur_on,
                            onChanged: Personalization.setHeaderImageBlur,
                          ),
                        ],
                      ],
                    ),
                    _SectionTitle(
                      title: '底栏',
                      hint: '底部五个模块的导航条，可单独配色 / 换图',
                    ),
                    _Card(
                      children: [
                        _swatches(
                          context,
                          swatches: Personalization.navSwatches(dark: dark),
                          current: AppColors.customNav,
                          fallback: _solid(AppColors.navBg),
                          pickerTitle: '底栏颜色',
                          onPick: Personalization.setNav,
                        ),
                        _Slider(
                          label: '不透明',
                          value: AppColors.navFillAlpha * 100,
                          max: 100,
                          suffix: '%',
                          icon: Icons.opacity,
                          onChanged: (v) =>
                              Personalization.setNavFillAlpha(v / 100),
                        ),
                        _Divider(),
                        _ImageRow(
                          thumbPath: AppColors.navImage,
                          thumbWidth: 74,
                          thumbHeight: 48,
                          emptyLabel: '底栏用纯色',
                          filledLabel: '底栏使用自定义图片',
                          onPick: () async {
                            final p = await _pickLocalImage(context);
                            if (p == null) return;
                            final ok =
                                await Personalization.setNavImageFromFile(p);
                            if (ok == null && context.mounted) {
                              _toast(context, '这张图读不出来，换一张试试');
                            }
                          },
                          onClear: Personalization.clearNavImage,
                        ),
                        if (AppColors.hasNavImage) ...[
                          _Slider(
                            label: '图浓度',
                            value: AppColors.navImageAlpha * 100,
                            max: 100,
                            suffix: '%',
                            icon: Icons.water_drop_outlined,
                            onChanged: (v) =>
                                Personalization.setNavImageAlpha(v / 100),
                          ),
                          _Slider(
                            label: '模糊',
                            value: AppColors.navImageBlur,
                            max: 30,
                            suffix: 'px',
                            icon: Icons.blur_on,
                            onChanged: Personalization.setNavImageBlur,
                          ),
                        ],
                      ],
                    ),
                    _SectionTitle(
                      title: '主题色',
                      hint: '按钮、选中态、进度条的品牌色',
                    ),
                    _Card(
                      children: [
                        _swatches(
                          context,
                          swatches: Personalization.accentSwatches,
                          current: AppColors.customAccent,
                          fallback: AppColors.primary,
                          pickerTitle: '主题色',
                          onPick: Personalization.setAccent,
                          customFallback: AppColors.primary,
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '提示：不透明度调低能透出下面的页背景；想让图片更明显，就把底色不透明度调低、图浓度调高。'
                      '深色 / 浅色模式在「外观偏好」里切换，色板会跟着换成对应的一档。',
                      style: TextStyle(
                          fontSize: 11.5, height: 1.5, color: AppColors.ink3),
                    ),
                    const SizedBox(height: 14),
                    OutlinedButton.icon(
                      onPressed: () => Personalization.reset(),
                      icon: const Icon(Icons.restart_alt, size: 18),
                      label: const Text('恢复默认配色'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(44),
                        foregroundColor: AppColors.ink2,
                        side: BorderSide(color: AppColors.line),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// 色板 + 「自定义」取色入口（RGB 拖动条）
  Widget _swatches(
    BuildContext context, {
    required List<SkinSwatch> swatches,
    required Color? current,
    required Color fallback,
    required String pickerTitle,
    required Future<void> Function(Color?) onPick,
    Color? customFallback,
  }) {
    final isCustom =
        current != null && !swatches.any((s) => s.color == current);
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (final s in swatches)
          _SwatchDot(
            label: s.label,
            color: s.color ?? fallback,
            selected: current == s.color,
            isDefault: s.color == null,
            onTap: () => onPick(s.color),
          ),
        _CustomDot(
          color: isCustom ? current : null,
          selected: isCustom,
          onTap: () async {
            final base = current ?? customFallback ?? fallback;
            final c = await showRgbPicker(
              context,
              title: pickerTitle,
              initial: base,
            );
            if (c != null) onPick(c);
          },
        ),
      ],
    );
  }
}

/// 小节标题
class _SectionTitle extends StatelessWidget {
  final String title;
  final String hint;

  const _SectionTitle({required this.title, required this.hint});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 8),
      child: Row(
        children: [
          Text(title,
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              hint,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: AppColors.ink3),
            ),
          ),
        ],
      ),
    );
  }
}

/// 一张设置卡片
class _Card extends StatelessWidget {
  final List<Widget> children;

  const _Card({required this.children});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }
}

class _Divider extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Divider(height: 1, thickness: 1, color: AppColors.line),
    );
  }
}

/// 圆形色块（选中带描边 + 勾）
class _SwatchDot extends StatelessWidget {
  final String label;
  final Color color;
  final bool selected;
  final bool isDefault;
  final VoidCallback onTap;

  const _SwatchDot({
    required this.label,
    required this.color,
    required this.selected,
    required this.isDefault,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: SizedBox(
        width: 56,
        child: Column(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? AppColors.primary : AppColors.line,
                  width: selected ? 2.5 : 1,
                ),
                boxShadow: const [
                  BoxShadow(
                    color: AppColors.shadow,
                    blurRadius: 8,
                    offset: Offset(0, 2),
                  ),
                ],
              ),
              child: selected
                  ? Icon(Icons.check,
                      size: 18,
                      color: color.computeLuminance() > 0.6
                          ? AppColors.primary
                          : Colors.white)
                  : (isDefault
                      ? Icon(Icons.auto_awesome,
                          size: 15,
                          color: color.computeLuminance() > 0.6
                              ? AppColors.ink3
                              : Colors.white70)
                      : null),
            ),
            const SizedBox(height: 4),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 9.5,
                color: selected ? AppColors.primary : AppColors.ink3,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 「自定义」色块：未选中时显示调色盘，选中后显示当前自定义颜色
class _CustomDot extends StatelessWidget {
  final Color? color;
  final bool selected;
  final VoidCallback onTap;

  const _CustomDot({
    required this.color,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = color;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: SizedBox(
        width: 56,
        child: Column(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: c,
                shape: BoxShape.circle,
                gradient: c == null
                    ? const SweepGradient(colors: [
                        Color(0xFFEF5350),
                        Color(0xFFFFCA28),
                        Color(0xFF66BB6A),
                        Color(0xFF29B6F6),
                        Color(0xFF7E57C2),
                        Color(0xFFEF5350),
                      ])
                    : null,
                border: Border.all(
                  color: selected ? AppColors.primary : AppColors.line,
                  width: selected ? 2.5 : 1,
                ),
                boxShadow: const [
                  BoxShadow(
                    color: AppColors.shadow,
                    blurRadius: 8,
                    offset: Offset(0, 2),
                  ),
                ],
              ),
              child: selected
                  ? Icon(Icons.check,
                      size: 18,
                      color: (c ?? Colors.white).computeLuminance() > 0.6
                          ? AppColors.primary
                          : Colors.white)
                  : const Icon(Icons.palette_outlined,
                      size: 17, color: Colors.white),
            ),
            const SizedBox(height: 4),
            Text(
              '自定义',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 9.5,
                color: selected ? AppColors.primary : AppColors.ink3,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 背景图设置行：缩略图 + 说明 + 选择/移除
class _ImageRow extends StatelessWidget {
  final String? thumbPath;
  final double thumbWidth;
  final double thumbHeight;
  final String emptyLabel;
  final String filledLabel;
  final Future<void> Function() onPick;
  final Future<void> Function() onClear;

  const _ImageRow({
    required this.thumbPath,
    required this.thumbWidth,
    required this.thumbHeight,
    required this.emptyLabel,
    required this.filledLabel,
    required this.onPick,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final p = thumbPath;
    final has = p != null && p.isNotEmpty;
    return Row(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            width: thumbWidth,
            height: thumbHeight,
            child: has
                ? Image.file(
                    File(p),
                    fit: BoxFit.cover,
                    cacheWidth: 240,
                    gaplessPlayback: true,
                    errorBuilder: (_, __, ___) => _placeholder(),
                  )
                : _placeholder(),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                has ? filledLabel : emptyLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink,
                ),
              ),
              const SizedBox(height: 2),
              Row(
                children: [
                  TextButton.icon(
                    onPressed: () => onPick(),
                    icon: const Icon(Icons.image_outlined, size: 15),
                    label: Text(has ? '换一张' : '选择图片'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 30),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      visualDensity: VisualDensity.compact,
                      textStyle: const TextStyle(fontSize: 12),
                    ),
                  ),
                  if (has)
                    TextButton.icon(
                      onPressed: () => onClear(),
                      icon: const Icon(Icons.close, size: 15),
                      label: const Text('移除'),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 30),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        visualDensity: VisualDensity.compact,
                        foregroundColor: AppColors.danger,
                        textStyle: const TextStyle(fontSize: 12),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _placeholder() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF8FB4FF), Color(0xFFB9A6FF)],
        ),
      ),
      alignment: Alignment.center,
      child: const Icon(Icons.image_outlined, size: 18, color: Colors.white),
    );
  }
}

/// 数值滑块。
///
/// 值自己在本地记一份（`_local`），松手后不清空——否则父级还没把新值传回来，
/// Slider 会瞬间跳回旧值（用户看到的「一松手就弹回去」就是这个）。
/// 只有外部真的改了值（恢复默认等）时才让本地值失效。
class _Slider extends StatefulWidget {
  final String label;
  final double value;
  final double max;
  final String suffix;
  final IconData icon;
  final Future<void> Function(double) onChanged;

  const _Slider({
    required this.label,
    required this.value,
    required this.max,
    required this.suffix,
    required this.icon,
    required this.onChanged,
  });

  @override
  State<_Slider> createState() => _SliderState();
}

class _SliderState extends State<_Slider> {
  double? _local;

  @override
  void didUpdateWidget(covariant _Slider oldWidget) {
    super.didUpdateWidget(oldWidget);
    final local = _local;
    // 外部值变了，而且和我们手里这个不一致 → 跟随外部（比如恢复默认）
    if (local != null && (widget.value - local).abs() > 0.51) {
      _local = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = (_local ?? widget.value).clamp(0.0, widget.max);
    return Row(
      children: [
        Icon(widget.icon, size: 16, color: AppColors.ink3),
        const SizedBox(width: 6),
        SizedBox(
          width: 42,
          child: Text(widget.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: AppColors.ink2)),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderThemeData(
              trackHeight: 3,
              activeTrackColor: AppColors.primary,
              inactiveTrackColor: AppColors.line,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
              overlayShape: SliderComponentShape.noOverlay,
            ),
            child: Slider(
              value: v,
              min: 0,
              max: widget.max,
              onChanged: (x) {
                setState(() => _local = x);
                widget.onChanged(x);
              },
            ),
          ),
        ),
        SizedBox(
          width: 40,
          child: Text(
            '${v.round()}${widget.suffix}',
            textAlign: TextAlign.right,
            style: TextStyle(fontSize: 11.5, color: AppColors.ink3),
          ),
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// RGB 取色
// -----------------------------------------------------------------------------

/// 打开 RGB 取色面板；返回 null 表示取消
Future<Color?> showRgbPicker(
  BuildContext context, {
  required String title,
  required Color initial,
}) {
  return showModalBottomSheet<Color>(
    context: context,
    backgroundColor: AppColors.surface,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (ctx) => _RgbPickerSheet(title: title, initial: initial),
  );
}

class _RgbPickerSheet extends StatefulWidget {
  final String title;
  final Color initial;

  const _RgbPickerSheet({required this.title, required this.initial});

  @override
  State<_RgbPickerSheet> createState() => _RgbPickerSheetState();
}

class _RgbPickerSheetState extends State<_RgbPickerSheet> {
  /// 统一用 HSV 当唯一真源：RGB 三条轨改的是 R/G/B，
  /// 「明度」改的是 V、「灰度」改的是 S，三者互不打架。
  /// （只存 RGB 的话，调完明度再读 RGB 会把 V 丢掉，滑块就会跳。）
  late double _hue =
      HSVColor.fromColor(widget.initial).hue;
  late double _sat =
      HSVColor.fromColor(widget.initial).saturation;
  late double _val =
      HSVColor.fromColor(widget.initial).value;

  HSVColor get _hsv => HSVColor.fromAHSV(1, _hue, _sat, _val);

  Color get _color => _hsv.toColor();

  int get _r => (_color.r * 255).round().clamp(0, 255);
  int get _g => (_color.g * 255).round().clamp(0, 255);
  int get _b => (_color.b * 255).round().clamp(0, 255);

  /// 灰度：0 = 保持本色，100 = 完全灰
  double get _gray => 1 - _sat;

  /// 当前色相、满饱和、当前明度的纯色（"灰度" 条的右端）
  Color get _full => HSVColor.fromAHSV(1, _hue, 1, _val).toColor();

  /// 当前色相满饱和、满明度（"明度" 条的亮端）
  Color get _bright =>
      HSVColor.fromAHSV(1, _hue, _sat, 1).toColor();

  /// 当前明度下的纯灰（"灰度" 条的左端）
  Color get _grayEnd => HSVColor.fromAHSV(1, _hue, 0, _val).toColor();

  String get _hex =>
      '#${(_color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

  void _setRgb(int r, int g, int b) {
    final h = HSVColor.fromColor(Color.fromARGB(255, r, g, b));
    setState(() {
      // 纯灰（白 / 黑 / 灰）没有色相：保留上一次的，否则拖「灰度」条
      // 会把颜色拉成红色
      if (h.saturation > 0.005) _hue = h.hue;
      _sat = h.saturation;
      _val = h.value;
    });
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(pagePad, 8, pagePad, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 6),
            const SheetHandle(),
            const SizedBox(height: 14),
            Text(widget.title,
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink)),
            const SizedBox(height: 12),
            Row(
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: _color,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.line),
                    boxShadow: const [
                      BoxShadow(
                        color: AppColors.shadow,
                        blurRadius: 10,
                        offset: Offset(0, 2),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _hex,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.5,
                          color: AppColors.ink,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'R$_r  G$_g  B$_b',
                        style: TextStyle(
                          fontSize: 11,
                          color: AppColors.ink3,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            // 三条色轨：轨道本身就是「这个通道从 0 到 255」的渐变色
            _bar(
              label: 'R',
              labelColor: const Color(0xFFE5484D),
              value: _r / 255,
              divisions: 255,
              display: '$_r',
              gradient: [
                Color.fromARGB(255, 0, _g, _b),
                Color.fromARGB(255, 255, _g, _b),
              ],
              onChanged: (v) => _setRgb((v * 255).round(), _g, _b),
            ),
            _bar(
              label: 'G',
              labelColor: const Color(0xFF12B76A),
              value: _g / 255,
              divisions: 255,
              display: '$_g',
              gradient: [
                Color.fromARGB(255, _r, 0, _b),
                Color.fromARGB(255, _r, 255, _b),
              ],
              onChanged: (v) => _setRgb(_r, (v * 255).round(), _b),
            ),
            _bar(
              label: 'B',
              labelColor: const Color(0xFF2F6BFF),
              value: _b / 255,
              divisions: 255,
              display: '$_b',
              gradient: [
                Color.fromARGB(255, _r, _g, 0),
                Color.fromARGB(255, _r, _g, 255),
              ],
              onChanged: (v) => _setRgb(_r, _g, (v * 255).round()),
            ),
            _chainDivider(),
            // 明度：黑 → 当前色相最亮 → 白（滑块自己不会越过满明度，
            // 想要更亮就把灰度拉起来，这就是两条轨的分工）
            _bar(
              label: '明度',
              value: _val,
              divisions: 100,
              display: '${(_val * 100).round()}',
              gradient: [Colors.black, _bright],
              onChanged: (v) => setState(() => _val = v),
            ),
            // 灰度：满色 → 同明度的灰
            _bar(
              label: '灰度',
              value: _gray,
              divisions: 100,
              display: '${(_gray * 100).round()}',
              gradient: [_full, _grayEnd],
              onChanged: (v) => setState(() => _sat = 1 - v),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('取消'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton(
                    onPressed: () => Navigator.pop(context, _color),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(44),
                      shape: const StadiumBorder(),
                    ),
                    child: const Text('使用这个颜色'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// RGB 与「明度 / 灰度」之间的细分隔线
  Widget _chainDivider() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Container(height: 1, color: AppColors.line),
    );
  }

  /// 一条带渐变底的滑轨：渐变本身画在底下，Slider 只负责拇指和交互，
  /// 这样一眼就能看到「往左 / 往右会变成什么颜色」
  Widget _bar({
    required String label,
    required double value,
    required List<Color> gradient,
    required ValueChanged<double> onChanged,
    required String display,
    int? divisions,
    Color? labelColor,
  }) {
    return SizedBox(
      height: 38,
      child: Row(
        children: [
          SizedBox(
            width: 30,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: labelColor ?? AppColors.ink2,
              ),
            ),
          ),
          Expanded(
            child: Stack(
              alignment: Alignment.center,
              children: [
                // 渐变轨（留出拇指半径的余量，拇指两端不会跑出轨道）
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 9),
                  child: Container(
                    height: 12,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(7),
                      gradient: LinearGradient(colors: gradient),
                      border: Border.all(
                        color: AppColors.line.withValues(alpha: 0.9),
                      ),
                    ),
                  ),
                ),
                SliderTheme(
                  data: SliderThemeData(
                    trackHeight: 12,
                    activeTrackColor: Colors.transparent,
                    inactiveTrackColor: Colors.transparent,
                    // 拇指用白色 + 阴影，深浅色底上都能看见
                    thumbColor: Colors.white,
                    thumbShape: const RoundSliderThumbShape(
                      enabledThumbRadius: 9,
                      elevation: 3,
                    ),
                    overlayShape: SliderComponentShape.noOverlay,
                  ),
                  child: Slider(
                    value: value.clamp(0.0, 1.0),
                    divisions: divisions,
                    onChanged: onChanged,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            width: 32,
            child: Text(
              display,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 11.5,
                color: AppColors.ink2,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 选图 / 提示
// -----------------------------------------------------------------------------

/// 从本机相册挑一张图，返回真实文件路径（取消返回 null）
Future<String?> _pickLocalImage(BuildContext context) async {
  final picks = await Navigator.push<List<LocalMediaPick>>(
    context,
    AppRoute(
      builder: (_) => const AppPageSurface(
          child: LocalMediaPage(embedded: false, pickMode: true)),
    ),
  );
  if (picks == null || picks.isEmpty) return null;
  return picks.first.path;
}

void _toast(BuildContext context, String msg) {
  ScaffoldMessenger.of(context).showSnackBar(appSnack(msg));
}

/// 把可能带透明度的栏底色调成实色，用于色块展示
/// （否则「默认」色块会是个透明圆，看着像缺了一块）
Color _solid(Color c) {
  if (c.a >= 0.999) return c;
  final canvas = AppColors.canvasDark ? AppColors.darkBg : AppColors.lightBg;
  return Color.alphaBlend(c, canvas);
}
