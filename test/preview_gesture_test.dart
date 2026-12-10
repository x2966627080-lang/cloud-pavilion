import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

import 'package:cloudpavilion/page/preview/PreviewGesture.dart';

void main() {
  group('横向翻页判定（不能太灵敏）', () {
    test('屏幕宽 400 时，走 120px 就算数', () {
      expect(
        PreviewSwipe.turnDirection(dx: -120, dy: 10, width: 400),
        1,
      );
      expect(
        PreviewSwipe.turnDirection(dx: 120, dy: 10, width: 400),
        -1,
      );
    });

    test('轻微横向漂移（捕捉手指抖动）不翻页', () {
      for (final dx in [4.0, 20.0, 60.0, 80.0]) {
        expect(PreviewSwipe.turnDirection(dx: -dx, dy: 2, width: 400), isNull,
            reason: 'dx=$dx 不该触发翻页');
      }
    });

    test('斜着划（想上下挪）不翻页', () {
      // 够长，但纵向位移更大
      expect(PreviewSwipe.turnDirection(dx: -150, dy: 120, width: 400), isNull);
      // 横向刚好是纵向的 1.5 倍，低于 1.6 的要求
      expect(PreviewSwipe.turnDirection(dx: -150, dy: 100, width: 400), isNull);
    });

    test('双指出现过（缩放）一律不翻页', () {
      expect(
        PreviewSwipe.turnDirection(
            dx: -300, dy: 0, width: 400, multiTouch: true),
        isNull,
      );
    });

    test('图片处于放大状态不翻页（交给图片自己往边缘拖）', () {
      expect(
        PreviewSwipe.turnDirection(dx: -300, dy: 0, width: 400, zoomed: true),
        isNull,
      );
    });

    test('窄屏走最小像素兜底：宽度 300 时阈值是 90 而不是 66', () {
      expect(PreviewSwipe.needDistance(300), 90);
      expect(PreviewSwipe.turnDirection(dx: -80, dy: 3, width: 300), isNull);
      expect(PreviewSwipe.turnDirection(dx: -95, dy: 3, width: 300), 1);
    });

    test('宽平板按比例：宽度 1600 时阈值 352', () {
      expect(PreviewSwipe.needDistance(1600), closeTo(352, 0.001));
      expect(PreviewSwipe.turnDirection(dx: -300, dy: 5, width: 1600), isNull);
      expect(PreviewSwipe.turnDirection(dx: -400, dy: 5, width: 1600), 1);
    });

    test('宽度未知时不动', () {
      expect(PreviewSwipe.turnDirection(dx: -500, dy: 0, width: 0), isNull);
    });
  });

  group('超高清图：解码宽度', () {
    test('7952px 的原图解到 4096（以前固定 2400，放大就糊）', () {
      expect(
        PreviewZoom.decodeWidth(const ui.Size(7952, 5304), 3240),
        4096,
      );
    });

    test('小图按原尺寸解，不做无意义的放大', () {
      expect(PreviewZoom.decodeWidth(const ui.Size(1000, 750), 3240), 1000);
    });

    test('不知道真实尺寸时退回屏幕物理宽（上限 2400）', () {
      expect(PreviewZoom.decodeWidth(null, 3240), 2400);
      expect(PreviewZoom.decodeWidth(null, 1080), 1080);
      // 极低分屏也不至于解得太狠
      expect(PreviewZoom.decodeWidth(null, 200), 640);
    });
  });

  group('超高清图：最大放大倍数', () {
    test('7952×5304 在 1080×2280 的屏上可以放到 7.36 倍', () {
      final s = PreviewZoom.maxScale(
          const ui.Size(7952, 5304), 1080, 2280);
      expect(s, closeTo(7952 / 1080, 0.01));
      expect(s, greaterThan(5)); // 旧版本固定 5 倍，放不到原生像素
    });

    test('小图最多给到 3 倍，别把马赛克放大', () {
      final s = PreviewZoom.maxScale(const ui.Size(800, 600), 1080, 2280);
      expect(s, 3.0);
    });

    test('极大图不会无限放大（封顶 10 倍）', () {
      final s = PreviewZoom.maxScale(
          const ui.Size(20000, 15000), 1080, 2280);
      expect(s, 10.0);
    });

    test('不知道真实尺寸时用兜底 5 倍', () {
      expect(PreviewZoom.maxScale(null, 1080, 2280), 5.0);
      expect(PreviewZoom.maxScale(null, 0, 0), 5.0);
    });

    test('竖图按「贴合宽度」算；算出来不到 3 倍就用 3 倍', () {
      // 3000×6000 竖图：fittedW = min(1080, 2280 × 0.5) = 1080 → 3000/1080 ≈ 2.78
      // 不到 3 倍：允许 3 倍（多出的一点分辨率靠插值补，别限制得太紧）
      final s = PreviewZoom.maxScale(const ui.Size(3000, 6000), 1080, 2280);
      expect(s, 3.0);

      // 6000×12000 的竖图才能真正用到 5.5 倍
      final big = PreviewZoom.maxScale(const ui.Size(6000, 12000), 1080, 2280);
      expect(big, closeTo(6000 / 1080, 0.01));
    });
  });
}
