import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/page/txt/TxtEditorPage.dart';
import 'package:cloudpavilion/page/txt/TxtReaderPage.dart';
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

FileItemModel item() => FileItemModel(
      type: 0,
      id: 'x',
      name: '测试小说.txt',
      size: kSample.length,
      path: 'cloudreve://my/测试小说.txt',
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
    expect(find.byType(PageView), findsOneWidget);
    expect(find.textContaining('第一章'), findsWidgets);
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
}
