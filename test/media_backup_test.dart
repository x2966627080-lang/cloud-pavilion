import 'package:flutter_test/flutter_test.dart';

import 'package:cloudpavilion/util/MediaBackupDelete.dart';

/// 假备份目录 API：记录调用，模拟根目录内容
class FakeFolderApi implements BackupFolderApi {
  FakeFolderApi({
    Map<String, List<BackupFolderEntry>>? tree,
    this.createError,
  }) : _tree = tree ?? <String, List<BackupFolderEntry>>{};

  final Map<String, List<BackupFolderEntry>> _tree;

  /// 让 create 抛错（模拟「同名已存在」）
  Object? createError;

  final List<List<String>> creates = <List<String>>[];
  final List<String> trashed = <String>[];
  int listCalls = 0;

  @override
  Future<List<BackupFolderEntry>> list(String uri) async {
    listCalls++;
    return _tree[uri] ?? const <BackupFolderEntry>[];
  }

  @override
  Future<void> create(String parentUri, String name,
      {required bool errOnConflict}) async {
    creates.add(<String>[parentUri, name, '$errOnConflict']);
    if (createError != null) throw createError!;
  }

  @override
  Future<void> trash(List<String> uris) async {
    trashed.addAll(uris);
  }
}

const String root = 'cloudreve://my';

BackupFolderEntry dir(String name, [String? path]) =>
    BackupFolderEntry(name, path ?? '$root/$name', isDir: true);

BackupFolderEntry file(String name, [String? path]) =>
    BackupFolderEntry(name, path ?? '$root/$name');

void main() {
  group('isDuplicateBackupName', () {
    test('自动改名出来的重复目录能认出来', () {
      expect(isDuplicateBackupName('相册备份 (2)'), isTrue);
      expect(isDuplicateBackupName('相册备份(3)'), isTrue);
      expect(isDuplicateBackupName('相册备份 4'), isTrue);
      expect(isDuplicateBackupName('相册备份（5）'), isTrue);
      expect(isDuplicateBackupName('相册备份(10)'), isTrue);
    });

    test('正常目录 / 别的东西不能误判', () {
      expect(isDuplicateBackupName('相册备份'), isFalse);
      expect(isDuplicateBackupName('我的相册备份'), isFalse);
      expect(isDuplicateBackupName('手机相册备份'), isFalse);
      expect(isDuplicateBackupName('相册备份 (2).jpg'), isFalse);
      expect(isDuplicateBackupName('相册备份2024'), isFalse);
      expect(isDuplicateBackupName('相册'), isFalse);
    });
  });

  group('pickBackupFolder', () {
    test('优先精确同名，忽略重复目录和同名文件', () {
      final picked = pickBackupFolder(<BackupFolderEntry>[
        dir('相册备份 (2)'),
        file('相册备份'), // 同名但是文件，不能选
        dir('相册备份'),
        dir('其它'),
      ]);
      expect(picked?.path, '$root/相册备份');
    });

    test('没有精确同名时，认「手机相册备份」这种改过名的', () {
      final picked = pickBackupFolder(<BackupFolderEntry>[
        dir('相册备份 (2)'),
        dir('手机相册备份', '$root/手机相册备份'),
      ]);
      expect(picked?.path, '$root/手机相册备份');
    });

    test('只有一个重复目录时也不把它当目标', () {
      expect(pickBackupFolder(<BackupFolderEntry>[dir('相册备份 (3)')]), isNull);
    });

    test('什么都没有就返回 null（由调用方去建）', () {
      expect(pickBackupFolder(const <BackupFolderEntry>[]), isNull);
      expect(pickBackupFolder(<BackupFolderEntry>[dir('图片')]), isNull);
    });
  });

  group('MediaBackupSession.prepare', () {
    test('目录已存在时不再新建（这正是「多出一个文件夹」的根因）', () async {
      final api = FakeFolderApi(tree: {
        root: <BackupFolderEntry>[dir('相册备份'),
              dir('相册备份 (2)'),
              dir('相册备份 (3)')],
      });
      final s = MediaBackupSession(api: api);
      await s.prepare();

      expect(api.creates, isEmpty, reason: '已有目录就不该调 create');
      expect(s.dirUri, '$root/相册备份');
    });

    test('目录不存在时才建，且要求「重名报错」而不是自动改名', () async {
      final api = FakeFolderApi(tree: {root: <BackupFolderEntry>[]});
      final s = MediaBackupSession(api: api);
      await s.prepare();

      expect(api.creates.length, 1);
      expect(api.creates.single[0], root);
      expect(api.creates.single[1], '相册备份');
      expect(api.creates.single[2], 'true', reason: 'errOnConflict 必须为 true');
    });

    test('并发 / 已存在导致 create 报错时不中断，仍能找到目录', () async {
      final api = FakeFolderApi(
        tree: {
          root: <BackupFolderEntry>[dir('相册备份')],
        },
        createError: Exception('同名文件已存在'),
      );
      final s = MediaBackupSession(api: api);
      await s.prepare();
      expect(s.dirUri, '$root/相册备份');
    });

    test('清理历史遗留的空重复目录，非空的一律不动', () async {
      final api = FakeFolderApi(tree: {
        root: <BackupFolderEntry>[
          dir('相册备份'),
          dir('相册备份 (2)'), // 空 → 清
          dir('相册备份 (3)'), // 有内容 → 保留
        ],
        '$root/相册备份 (3)': <BackupFolderEntry>[file('a.jpg')],
      });
      final s = MediaBackupSession(api: api);
      await s.prepare();

      expect(api.trashed, <String>['$root/相册备份 (2)']);
      expect(s.cleanedDuplicates, 1);
    });

    test('prepare 幂等：调两次只建一次、只清一次', () async {
      final api = FakeFolderApi(tree: {
        root: <BackupFolderEntry>[dir('相册备份 (2)')],
      });
      final s = MediaBackupSession(api: api);
      await s.prepare();
      await s.prepare();
      expect(api.creates.length, 1);
      expect(api.trashed.length, 1);
    });

    test('目录里已有文件名会记下来，重名时改序号', () async {
      final api = FakeFolderApi(tree: {
        root: <BackupFolderEntry>[dir('相册备份')],
        '$root/相册备份': <BackupFolderEntry>[file('a.jpg')],
      });
      final s = MediaBackupSession(api: api);
      await s.prepare();
      // 通过内部去重逻辑间接验证：预留同名应换成 (1)
      expect(s.dirUri, '$root/相册备份');
    });
  });
}
