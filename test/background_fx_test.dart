import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cloudpavilion/config/AppBackground.dart';
import 'package:cloudpavilion/config/AppPageSurface.dart';
import 'package:cloudpavilion/config/AppTheme.dart';
import 'package:cloudpavilion/config/Personalization.dart';
import 'package:cloudpavilion/config/SkinImage.dart';

/// 8×8 的不透明 PNG（够解码，也不占内存）
const List<int> _kPng = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x08,
  0x08, 0x02, 0x00, 0x00, 0x00, 0x4B, 0x6D, 0x29,
  0xDC, 0x00, 0x00, 0x00, 0x88, 0x49, 0x44, 0x41,
  0x54, 0x78, 0xDA, 0x63, 0x60, 0x90, 0xB3, 0x89,
  0xAA, 0x98, 0xB6, 0xE5, 0xD2, 0x07, 0x3E, 0x1D,
  0xAF, 0x8C, 0xB6, 0x25, 0x87, 0x1E, 0xFC, 0x93,
  0xB1, 0x8A, 0x28, 0x9B, 0xB2, 0x89, 0x81, 0x5D,
  0xD5, 0x39, 0xB1, 0x7E, 0xEE, 0xEE, 0x9B, 0xDF,
  0x45, 0x8D, 0x03, 0xF3, 0x7B, 0x57, 0x9F, 0x7C,
  0xCE, 0xAA, 0xEC, 0x18, 0x5F, 0x3B, 0x7B, 0x27,
  0x03, 0x9A, 0xC2, 0x0B, 0xEF, 0x78, 0xB4, 0x3C,
  0xD2, 0x5A, 0x16, 0x1D, 0x60, 0x40, 0x53, 0x78,
  0xFD, 0xAB, 0xB0, 0xA1, 0x7F, 0x6E, 0xF7, 0xCA,
  0xE3, 0x0C, 0x68, 0x0A, 0xEF, 0xFD, 0x91, 0xB2,
  0x08, 0x2B, 0x99, 0xB4, 0xE1, 0x1C, 0x03, 0x9A,
  0xC2, 0xA7, 0xCC, 0x8A, 0xF6, 0xB1, 0xD5, 0x33,
  0xB7, 0x5F, 0x65, 0x40, 0x53, 0xF8, 0x86, 0x4B,
  0xC3, 0x2D, 0xA5, 0x69, 0xC1, 0xBE, 0x3B, 0x0C,
  0x68, 0x0A, 0x3F, 0x0B, 0xEA, 0xFB, 0x66, 0x77,
  0x2E, 0x3F, 0xFA, 0x18, 0x00, 0x8C, 0x25, 0x5D,
  0x21, 0x6B, 0x01, 0x4B, 0x50, 0x00, 0x00, 0x00,
  0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60,
  0x82,
];

Color? _scrimColor(WidgetTester tester) {
  for (final e in find.byType(ColoredBox).evaluate()) {
    final c = (e.widget as ColoredBox).color;
    // 遮罩是「白 / 黑 + 非满 alpha」，据此从一堆 ColoredBox 里认出来
    if (c.a > 0.01 && c.a < 0.99) return c;
  }
  return null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late String path;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    SkinImage.reset();
    tmp = Directory.systemTemp.createTempSync('skin_test_');
    path = '${tmp.path}/bg.png';
    File(path).writeAsBytesSync(Uint8List.fromList(_kPng));

    AppColors.customBgImage = path;
    AppColors.bgImageBlur = 0;
    AppColors.bgImageScrim = 0.2;
  });

  /// 解码 / 光栅化要用真实异步（widget 测试默认是假时钟，engine 的回调
  /// 不跑），所以烘图必须走 runAsync
  Future<void> bake(WidgetTester tester, double blur) async {
    await tester.runAsync(() => SkinImage.get(path, blur));
  }

  tearDown(() {
    AppColors.customBgImage = null;
    SkinImage.reset();
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('个性化里拖滑块，背景应该立刻跟着变', () {
    testWidgets('拖遮罩：页面自己铺的背景层当场重绘', (tester) async {
      await bake(tester, 0);
      await tester.pumpWidget(const MaterialApp(
        home: AppPageSurface(child: SizedBox.expand()),
      ));
      await tester.pump();

      final before = _scrimColor(tester);
      expect(before, isNotNull);
      expect(before!.a, closeTo(0.2, 0.02));

      // 等价于拖动「遮罩」滑块
      await Personalization.setBgImageScrim(0.75);
      await tester.pump();

      final after = _scrimColor(tester);
      expect(after, isNotNull);
      expect(after!.a, closeTo(0.75, 0.02));

      // 让合并写盘的定时器跑完，避免留下 pending timer
      await tester.pump(const Duration(milliseconds: 400));
    });

    testWidgets('拖模糊：新档位还没烘好时用最接近的一档顶着，不闪成纯色',
        (tester) async {
      await bake(tester, 0);
      await tester.pumpWidget(const MaterialApp(
        home: AppPageSurface(child: SizedBox.expand()),
      ));
      await tester.pump();
      expect(find.byType(RawImage), findsOneWidget);

      // 20px 这一档缓存里没有：立刻重建时不能退成纯色底
      await Personalization.setBgImageBlur(20);
      await tester.pump();

      final raw = tester.widget<RawImage>(find.byType(RawImage));
      expect(raw.image, isNotNull);

      // 等烘焙完成，换成真正 20px 的那张
      await bake(tester, 20);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(SkinImage.cached(path, 20), isNotNull);
      final raw2 = tester.widget<RawImage>(find.byType(RawImage));
      expect(identical(raw2.image, SkinImage.cached(path, 20)), isTrue);
    });

    testWidgets('拖模糊后再拖遮罩，遮罩也要立刻生效（不是被 identical 短路掉）',
        (tester) async {
      await bake(tester, 0);
      await tester.pumpWidget(const MaterialApp(
        home: AppBackground(child: SizedBox.expand()),
      ));
      await tester.pump();

      expect(_scrimColor(tester)?.a, closeTo(0.2, 0.02));

      // 只有遮罩变化：位图还是同一张，以前这里会直接 return 不重绘
      await Personalization.setBgImageScrim(0.6);
      await tester.pump();
      expect(_scrimColor(tester)?.a, closeTo(0.6, 0.02));

      await tester.pump(const Duration(milliseconds: 400));
    });
  });
}
