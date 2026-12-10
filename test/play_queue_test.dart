import 'package:flutter_test/flutter_test.dart';

import 'package:cloudpavilion/audio/PlayQueue.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';

FileItemModel song(String name) => FileItemModel(
      type: 0,
      id: name,
      name: name,
      size: 1024,
      path: 'cloudreve://my/音乐/$name',
    );

void main() {
  group('点哪首就播哪首', () {
    final library = <FileItemModel>[
      song('a.mp3'),
      song('b.mp3'),
      song('c.mp3'),
    ];

    test('目标在库里：定位到它的下标，顺序不变', () {
      final q = resolvePlayQueue(library, song('b.mp3'));
      expect(q.index, 1);
      expect(q.track!.name, 'b.mp3');
      expect(q.items.length, 3);
      expect(q.items[2].name, 'c.mp3');
    });

    test('目标不在库里（分页截断 / 刚上传 / 分类过滤）：也要播它自己', () {
      final q = resolvePlayQueue(library, song('new.mp3'));
      expect(q.index, 0);
      expect(q.track!.name, 'new.mp3', reason: '不能退化成播列表第一首');
      expect(q.items.length, 4);
      // 其余歌曲仍在，下一首还能继续放
      expect(q.items[1].name, 'a.mp3');
    });

    test('库为空：单曲播放', () {
      final q = resolvePlayQueue(const <FileItemModel>[], song('only.mp3'));
      expect(q.items.length, 1);
      expect(q.index, 0);
      expect(q.track!.name, 'only.mp3');
    });

    test('库里已有同名项时不会重复插入', () {
      final q = resolvePlayQueue(library, song('a.mp3'));
      expect(q.items.where((e) => e.name == 'a.mp3').length, 1);
    });
  });
}
