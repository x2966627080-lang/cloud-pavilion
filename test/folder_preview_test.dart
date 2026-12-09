import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cloudpavilion/config/AppWidgets.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/thumb/FolderPreviewService.dart';
import 'package:cloudpavilion/thumb/FolderRevision.dart';
import 'package:cloudpavilion/thumb/ThumbService.dart';
import 'package:cloudpavilion/thumb/ThumbSource.dart';

/// 1×1 透明 PNG
final Uint8List kPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFAAH/'
  'q842iQAAAABJRU5ErkJggg==',
);

class FakeSource implements ThumbSource {
  int calls = 0;

  @override
  Future<Uint8List?> load(
    String uri, {
    void Function(int received, int? total)? onProgress,
  }) async {
    calls++;
    return kPng;
  }

  @override
  Future<void> forget(String uri) async {}
}

FileItemModel file(String name) => FileItemModel(
      type: 0,
      id: name,
      name: name,
      size: 1024,
      path: name, // 直接给完整 URI，便于构造子目录
    );

/// 假装界面上有人订阅（只有被订阅时才算「在屏幕上」）
void watchIt(ValueListenable<ThumbState> l) => l.addListener(() {});

Future<void> until(bool Function() cond, {int ms = 3000}) async {
  final deadline = DateTime.now().add(Duration(milliseconds: ms));
  while (!cond()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('等待条件超时');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  const folder = 'cloudreve://my/油画';
  late List<String> inside;
  late int listCalls;

  setUp(() {
    FolderRevision.reset();
    ThumbService.source = FakeSource();
    ThumbService.instance.reset();
    FolderPreviewService.instance.reset();
    inside = <String>['$folder/a.png', '$folder/b.png'];
    listCalls = 0;
    FolderPreviewService.lister = (uri) async {
      listCalls++;
      if (uri != folder) return const <FileItemModel>[];
      return inside.map(file).toList();
    };
  });

  tearDown(() {
    FolderPreviewService.instance.reset();
    ThumbService.instance.reset();
  });

  group('FolderRevision', () {
    test('父目录推导', () {
      expect(FolderRevision.parentOf('cloudreve://my/a.jpg'), 'cloudreve://my');
      expect(FolderRevision.parentOf('cloudreve://my/油画/a.jpg'),
          'cloudreve://my/油画');
      // 根目录本身不能再往上削成 cloudreve:/
      expect(FolderRevision.parentOf('cloudreve://my'), 'cloudreve://my');
    });

    test('删掉一个文件会把它所在目录的版本 +1', () {
      final before = FolderRevision.of(folder);
      FolderRevision.bumpForUris(['$folder/b.png']);
      expect(FolderRevision.of(folder), before + 1);
      expect(FolderRevision.of('cloudreve://my'), before);
    });
  });

  group('文件夹预览跟随目录内容变化', () {
    test('首次加载：取到里面的两张图', () async {
      final l = FolderPreviewService.instance.watch(folder);
      watchIt(l);
      FolderPreviewService.instance.ensure(folder);
      await until(() => l.value.ready);
      expect(l.value.kids.length, 2);
    });

    test('删掉里面的图之后，预览不再显示已删的图（本次要修的问题）', () async {
      final l = FolderPreviewService.instance.watch(folder);
      watchIt(l);
      FolderPreviewService.instance.ensure(folder);
      await until(() => l.value.ready);
      expect(l.value.kids.length, 2);

      // 用户在文件夹里删掉 b.png：服务端列表变了，版本号 +1
      inside = <String>['$folder/a.png'];
      FolderRevision.bumpForUris(['$folder/b.png']);

      // 返回父目录，格子重建 → ensure（真机上就是这一步之前什么都没做）
      FolderPreviewService.instance.ensure(folder);
      await until(() => l.value.ready && l.value.kids.length != 2);
      expect(l.value.kids.length, 1, reason: '不能还留着已删掉的那张');
    });

    test('重新进入目录（invalidate）也会重列，不等 10 分钟缓存过期', () async {
      final l = FolderPreviewService.instance.watch(folder);
      watchIt(l);
      FolderPreviewService.instance.ensure(folder);
      await until(() => l.value.ready);
      final firstCalls = listCalls;

      inside = <String>['$folder/a.png'];
      FolderPreviewService.instance.invalidate(folder);
      FolderPreviewService.instance.ensure(folder);

      await until(() => l.value.ready && l.value.kids.length == 1);
      expect(listCalls, greaterThan(firstCalls), reason: '必须重新列目录');
    });

    test('往目录里传了新图，预览会补上', () async {
      final l = FolderPreviewService.instance.watch(folder);
      watchIt(l);
      FolderPreviewService.instance.ensure(folder);
      await until(() => l.value.ready);

      inside = <String>[
        '$folder/a.png',
        '$folder/b.png',
        '$folder/c.png',
      ];
      FolderRevision.bump(FolderRevision.parentOf('$folder/c.png'));
      FolderPreviewService.instance.ensure(folder);

      await until(() => l.value.kids.length == 3);
      expect(l.value.kids.length, 3);
    });

    test('没人看的时候失效不会立刻发请求（滚出屏幕就别浪费流量）', () async {
      // 先让它加载好
      final l = FolderPreviewService.instance.watch(folder);
      watchIt(l);
      FolderPreviewService.instance.ensure(folder);
      await until(() => l.value.ready);

      // 换一个全新目录：没有任何人订阅
      FolderPreviewService.instance.invalidate('cloudreve://my/另一个');
      FolderPreviewService.instance.ensure('cloudreve://my/另一个');
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(l.value.kids.length, 2, reason: '别人的目录不该被动到');
    });

    testWidgets('界面层：回到父目录后，格子上不再显示已删的图', (tester) async {
      final folderItem = FileItemModel(
        type: 1,
        id: 'dir',
        name: '油画',
        size: 0,
        path: folder,
      );
      Widget tile() => MaterialApp(
            home: Scaffold(
              body: Center(
                child: GridThumb(file: folderItem, size: 96, borderRadius: 14),
              ),
            ),
          );

      await tester.pumpWidget(tile());
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        if (find.byType(Image).evaluate().length >= 2) break;
      }
      expect(find.byType(Image), findsNWidgets(2), reason: '两张图各占一格');

      // 在文件夹里删掉 b.png，然后回到父目录（整块重建）
      inside = <String>['$folder/a.png'];
      FolderRevision.bumpForUris(['$folder/b.png']);
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox())));
      await tester.pumpWidget(tile());
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        if (find.byType(Image).evaluate().length == 1) break;
      }
      expect(find.byType(Image), findsOneWidget, reason: '只该剩下一张');
    });

    test('bumpEpoch 之后不会卡在「加载中」', () async {
      final l = FolderPreviewService.instance.watch(folder);
      watchIt(l);
      FolderPreviewService.instance.ensure(folder);
      FolderPreviewService.instance.bumpEpoch();

      await until(() => l.value.ready, ms: 3000);
      expect(l.value.kids, isNotEmpty, reason: '仍然在屏幕上，就该重新取到图');
    });
  });
}
