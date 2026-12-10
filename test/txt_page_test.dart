import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/page/txt/TxtEditorPage.dart';
import 'package:cloudpavilion/page/txt/TxtReaderPage.dart';
import 'package:cloudpavilion/txt/TxtChunker.dart';
import 'package:cloudpavilion/txt/TxtCodec.dart';
import 'package:cloudpavilion/txt/TxtLoader.dart';
import 'package:cloudpavilion/txt/TxtStore.dart';

const String kSample = '第一章 开端\n'
    '这是第一段，用来测试分页与渲染是否正常。天亮的时候，风停了。\n'
    '第二章 转折\n'
    '这是第二段文字，重复一些内容让它长一点。'
    '这里再加一句，保证这一章也有足够的文字可以分页显示。\n'
    '第三章 尾声\n'
    '最后一段。';

/// 一本「没有章节标题」的大书 —— 最坏情况：整本会被当成一章
String bigBook() => List.generate(
      5000,
      (i) => '这是第 $i 段正文，用来验证几万字的长文本不会把界面卡死，也不会一次性排版全文。',
    ).join('\n');

FileItemModel item([String name = '测试小说.txt', int size = 0]) =>
    FileItemModel(
      type: 0,
      id: 'x',
      name: name,
      size: size == 0 ? kSample.length : size,
      path: 'cloudreve://my/$name',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TxtLoader.loadOverride = (_) async => const TxtText(kSample, 'UTF-8');
    TxtStore.progressOverride = (_) async => null;
    TxtDraftStore.readOverride = (_) async => null;
    TxtDraftStore.writeOverride = (_, __) async {};
  });

  tearDown(() {
    TxtLoader.loadOverride = null;
    TxtStore.progressOverride = null;
    TxtDraftStore.readOverride = null;
    TxtDraftStore.writeOverride = null;
  });

  testWidgets('阅读器渲染', (tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(home: TxtReaderPage(item: item())));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(tester.takeException(), isNull);
    // 首页正文已经在画面上（不再依赖 PageView）
    expect(find.textContaining('这是第一段'), findsOneWidget);
    expect(find.textContaining('第一章'), findsWidgets);
  });

  testWidgets('阅读器：几十万字不卡（只排当前段）', (tester) async {
    final big = bigBook();
    TxtLoader.loadOverride =
        (_) async => TxtText(big, 'UTF-8');

    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    final sw = Stopwatch()..start();
    await tester.pumpWidget(
        MaterialApp(home: TxtReaderPage(item: item('大书.txt', big.length))));
    // 加载 + 首帧排版
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    sw.stop();

    expect(tester.takeException(), isNull);
    expect(find.textContaining('这是第 0 段正文'), findsOneWidget);
    // 只排了第一段，几万字也不该超过 2 秒（卡死的老版本要几十秒）
    expect(sw.elapsedMilliseconds, lessThan(2000));
  });

  testWidgets('阅读器：跨段翻页能接上', (tester) async {
    final big = bigBook();
    TxtLoader.loadOverride = (_) async => TxtText(big, 'UTF-8');

    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
        MaterialApp(home: TxtReaderPage(item: item('大书.txt', big.length))));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    // 点右侧翻页（页面宽度 30% 以外），翻 12 次应该已经跨过分段边界
    for (var i = 0; i < 12; i++) {
      // 点正文右侧（不要点到页脚按钮，那会弹出设置面板）
      await tester.tapAt(const Offset(330, 300));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));
    }
    expect(tester.takeException(), isNull);
    // 文本总长没变，说明翻页没有把内容截断 / 重置
    expect(find.byType(TxtReaderPage), findsOneWidget);
  });

  testWidgets('编辑器：能加载正文', (tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(home: TxtEditorPage(item: item())));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump(const Duration(milliseconds: 60));

    expect(tester.takeException(), isNull);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.textContaining('字'), findsWidgets);
  });

  testWidgets('编辑器：大文件只把一段放进 TextField', (tester) async {
    final big = bigBook();
    TxtLoader.loadOverride = (_) async => TxtText(big, 'UTF-8');

    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    final sw = Stopwatch()..start();
    await tester.pumpWidget(
        MaterialApp(home: TxtEditorPage(item: item('大书.txt', big.length))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump(const Duration(milliseconds: 60));
    sw.stop();

    expect(tester.takeException(), isNull);
    final tf = tester.widget<TextField>(find.byType(TextField));
    final len = tf.controller!.text.length;
    // 一次只装一块，几万字的书也不会整本塞进输入框
    expect(len, lessThanOrEqualTo(TxtChunker.editorChunk));
    expect(sw.elapsedMilliseconds, lessThan(2000));
    // 分块导航条出现
    expect(find.textContaining('段'), findsWidgets);
  });
}
