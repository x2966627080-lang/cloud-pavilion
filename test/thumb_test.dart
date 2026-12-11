import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cloudpavilion/config/AppWidgets.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/thumb/FolderPreviewService.dart';
import 'package:cloudpavilion/thumb/ThumbService.dart';
import 'package:cloudpavilion/thumb/ThumbSource.dart';

/// 1×1 透明 PNG，用来验证「拿到字节就该画出 Image」
final Uint8List kPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFAAH/'
  'q842iQAAAABJRU5ErkJggg==',
);

/// 可控的假数据源：延迟、失败次数、并发峰值都能观测
class FakeSource implements ThumbSource {
  FakeSource({
    this.delay = Duration.zero,
    this.failures = 0,
    this.terminalFailures = 0,
    this.bytes,
  });

  Duration delay;
  int failures;
  int terminalFailures;
  Uint8List? bytes;

  int calls = 0;
  int active = 0;
  int maxActive = 0;
  final List<String> requested = <String>[];

  @override
  Future<Uint8List?> load(
    String uri, {
    void Function(int received, int? total)? onProgress,
  }) async {
    calls++;
    requested.add(uri);
    active++;
    maxActive = max(maxActive, active);
    try {
      if (delay > Duration.zero) await Future<void>.delayed(delay);
      if (terminalFailures > 0) {
        terminalFailures--;
        throw const ThumbError('服务端没有给出缩略图', terminal: true);
      }
      if (failures > 0) {
        failures--;
        throw const ThumbError('超时');
      }
      final b = bytes ?? kPng;
      onProgress?.call(b.length ~/ 2, b.length);
      await Future<void>.delayed(Duration.zero);
      onProgress?.call(b.length, b.length);
      return b;
    } finally {
      active--;
    }
  }

  @override
  Future<void> forget(String uri) async {}
}

FileItemModel file(String name, {int type = 0}) => FileItemModel(
      type: type,
      id: name,
      name: name,
      size: 1024,
      path: 'cloudreve://my/$name',
    );

/// 假装界面上有人订阅（ValueNotifier 只有被订阅时才算「在屏幕上」）
void watchIt(ValueListenable<ThumbState> l) => l.addListener(() {});

/// 轮询等待条件成立（最多 [ms] 毫秒）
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
  late FakeSource fake;

  setUp(() {
    fake = FakeSource();
    ThumbService.source = fake;
    ThumbService.retryDelays = const <Duration>[
      Duration(milliseconds: 15),
      Duration(milliseconds: 30),
    ];
    ThumbService.instance.reset();
    FolderPreviewService.instance.reset();
  });

  tearDown(() {
    ThumbService.instance.reset();
    FolderPreviewService.instance.reset();
    ThumbService.retryDelays = const <Duration>[
      Duration(milliseconds: 600),
      Duration(seconds: 2),
      Duration(seconds: 6),
      Duration(seconds: 15),
      Duration(seconds: 30),
      Duration(seconds: 60),
    ];
  });

  group('ThumbService', () {
    test('一屏 12 张全部能加载出来，且并发不超过闸门', () async {
      fake.delay = const Duration(milliseconds: 20);
      final uris = List<String>.generate(12, (i) => 'cloudreve://my/p$i.png');
      for (final u in uris) {
        ThumbService.instance.ensure(u);
      }
      await until(() => uris.every((u) => ThumbService.instance.peek(u) != null));
      for (final u in uris) {
        expect(ThumbService.instance.peek(u), isNotNull, reason: u);
      }
      expect(fake.maxActive, lessThanOrEqualTo(ThumbService.maxConcurrent));
      expect(fake.requested.length, uris.length, reason: '每张只请求一次');
    });

    test('服务端慢（300ms）时状态先是 loading，随后 ready', () async {
      fake.delay = const Duration(milliseconds: 300);
      const uri = 'cloudreve://my/slow.png';
      final states = <ThumbPhase>[];
      final listenable = ThumbService.instance.watch(uri);
      listenable.addListener(() => states.add(listenable.value.phase));
      ThumbService.instance.ensure(uri);

      await until(() => listenable.value.loading);
      expect(listenable.value.progress, -1, reason: '还没收到字节，进度未知');
      await until(() => listenable.value.ready, ms: 3000);

      expect(states.first, ThumbPhase.loading);
      expect(listenable.value.bytes, isNotNull);
      expect(listenable.value.progress, 1);
    });

    test('前两次失败会重试，最终成功，且成功后不再请求', () async {
      fake.failures = 2;
      const uri = 'cloudreve://my/retry.png';
      final l = ThumbService.instance.watch(uri);
      watchIt(l);
      ThumbService.instance.ensure(uri);

      await until(() => l.value.ready);
      expect(fake.calls, 3, reason: '两次失败 + 一次成功');

      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(fake.calls, 3, reason: '成功后不应再请求');
    });

    test('确定性失败（服务端说没有缩略图）只请求一次，不无限重试', () async {
      fake.terminalFailures = 1;
      const uri = 'cloudreve://my/none.png';
      final l = ThumbService.instance.watch(uri);
      watchIt(l);
      ThumbService.instance.ensure(uri);

      await until(() => l.value.failed);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(fake.calls, 1, reason: '确定性失败不重试');
      expect(l.value.error, contains('没有给出缩略图'));
    });

    test('全部重试不会重发「本来就没有缩略图」的请求', () async {
      fake.terminalFailures = 1;
      const uri = 'cloudreve://my/none-retry.png';
      final l = ThumbService.instance.watch(uri);
      watchIt(l);
      ThumbService.instance.ensure(uri);

      await until(() => l.value.failed);
      expect(fake.calls, 1);

      ThumbService.instance.retryAll();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(fake.calls, 1, reason: '确定没有缩略图的条目不该被「全部重试」拉起来');
    });

    test('被观察时失败会一直重试；无人观察时停手', () async {
      // 无人观察：失败一次后应停下
      fake.delay = const Duration(milliseconds: 5);
      fake.failures = 99;
      ThumbService.instance.ensure('cloudreve://my/a.png');
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(fake.calls, 1, reason: '屏幕上没人看就别耗流量');

      // 有人观察：会持续重试
      final before = fake.calls;
      const uri = 'cloudreve://my/b.png';
      final l = ThumbService.instance.watch(uri);
      watchIt(l);
      ThumbService.instance.ensure(uri);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(fake.calls, greaterThan(before + 3), reason: '失败后会一直重试');
      // 连失败几轮之后收起进度线（改画类型图标），但后台仍在重试 ——
      // 这是「没有封面的文件一直挂着蓝条」的修复
      expect(l.value.loading, isFalse);
      expect(l.value.failed, isTrue);
      final afterFail = fake.calls;
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(fake.calls, greaterThan(afterFail), reason: '收起进度线不等于放弃重试');
    });

    test('ensure 幂等：连续调用不会发出多次请求', () async {
      fake.delay = const Duration(milliseconds: 50);
      const uri = 'cloudreve://my/once.png';
      for (var i = 0; i < 10; i++) {
        ThumbService.instance.ensure(uri);
      }
      await until(() => ThumbService.instance.peek(uri) != null);
      expect(fake.calls, 1);
    });
  });

  group('FolderPreviewService 与 ThumbService 隔离', () {
    test('文件夹预览再慢也不会拖住格子的缩略图', () async {
      // 预览：每个文件要 200ms；格子：10ms
      FolderPreviewService.lister = (uri) async => <FileItemModel>[
            file('inside1.png'),
            file('inside2.png'),
            file('inside3.png'),
            file('inside4.png'),
          ];

      // 先让预览任务把队列占住（模拟上一屏几十个文件夹）
      for (var i = 0; i < 6; i++) {
        FolderPreviewService.instance.ensure('cloudreve://my/folder$i');
      }

      // 再把数据源调慢，模拟慢服务端
      ThumbService.source = FakeSource(delay: const Duration(milliseconds: 200));
      final gridSource = ThumbService.source;

      // 网格项开始加载（同一批 URI，正是之前互相踩的那几个）
      final watch = ThumbService.instance.watch('cloudreve://my/inside1.png');
      ThumbService.instance.ensure('cloudreve://my/inside1.png');

      await until(() => watch.value.ready, ms: 2000);
      expect(watch.value.bytes, isNotNull);
      expect((gridSource as FakeSource).maxActive,
          lessThanOrEqualTo(ThumbService.maxConcurrent));
    });

    test('换目录作废后不会卡在「加载中」，会按新代际重新取', () async {
      FolderPreviewService.lister = (uri) async => <FileItemModel>[
            file('x.png'),
          ];
      ThumbService.source = FakeSource(delay: const Duration(milliseconds: 400));
      const uri = 'cloudreve://my/f';
      final l = FolderPreviewService.instance.watch(uri);
      watchIt(l); // 这张格子还在屏幕上
      FolderPreviewService.instance.ensure(uri);
      await until(() => l.value.loading);

      FolderPreviewService.instance.bumpEpoch();
      // 这张格子还在屏幕上（有订阅），所以作废之后应该自己重取，
      // 而不是把「加载中」永远挂着、或者留一个空预览再也没人管。
      await until(() => l.value.ready, ms: 8000);
      expect(l.value.loading, isFalse, reason: '不能停在加载中');
      expect(l.value.kids, isNotEmpty, reason: '仍在屏幕上就该重新取到图');
    });
  });

  group('GridThumb 组件', () {
    testWidgets('拿到字节后真的画出 Image（避免「状态对了但界面没变」）',
        (tester) async {
      fake.delay = const Duration(milliseconds: 30);
      final f = file('grid.png');

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(child: GridThumb(file: f, size: 96, borderRadius: 14)),
        ),
      ));

      expect(find.byType(Image), findsNothing, reason: '一开始是类型图标');
      // 让 post-frame 回调与异步加载都跑起来
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        if (find.byType(Image).evaluate().isNotEmpty) break;
      }
      expect(find.byType(Image), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('纯文本不发请求，直接画图标', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(child: GridThumb(file: file('note.txt'), size: 96)),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 50));
      expect(fake.calls, 0);
      expect(find.byType(Image), findsNothing);
    });
  });
}
