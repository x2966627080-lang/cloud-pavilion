import 'dart:async';

import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/model/UploadTaskModel.dart';
import 'package:cloudpavilion/util/ErrorText.dart';
import 'package:cloudpavilion/util/MediaDeleteBridge.dart';
import 'package:cloudpavilion/util/TrashThumbCache.dart';
import 'package:cloudpavilion/util/UploadManager.dart';
import 'package:photo_manager/photo_manager.dart';

/// 本机相册「删除」的一项：已解析出真实文件路径的原始文件
class LocalDeleteItem {
  final AssetEntity asset;
  final String path;
  final String name;
  final int size;

  const LocalDeleteItem({
    required this.asset,
    required this.path,
    required this.name,
    required this.size,
  });
}

/// 单个文件的备份结果
class BackupResult {
  final bool ok;
  final String message;

  /// 实际写进云端的文件名（重名会加序号 / 时间戳）。
  /// 回收站里显示的就是这个名字，缩略图缓存也按它建索引。
  final String cloudName;

  const BackupResult.success([this.message = '', this.cloudName = ''])
      : ok = true;

  const BackupResult.failure(this.message)
      : ok = false,
        cloudName = '';
}

/// 批量「备份并删除」的最终结果
class BackupDeleteOutcome {
  /// 已上传并移入云端回收站的数量
  final int backedUp;

  /// 手机相册真正被删掉的数量
  final int deletedLocal;

  /// 已从手机相册删除的 asset id（用于同步页面列表）
  final List<String> deletedIds;

  /// 逐条失败原因（面向用户的中文文案）
  final List<String> failures;

  const BackupDeleteOutcome({
    required this.backedUp,
    required this.deletedLocal,
    required this.deletedIds,
    required this.failures,
  });

  bool get hasFailure => failures.isNotEmpty;
}

/// 备份目录里的一条（文件夹或文件）
class BackupFolderEntry {
  final String name;
  final String path;
  final bool isDir;

  const BackupFolderEntry(this.name, this.path, {this.isDir = false});
}

/// 备份目录的读写接口。
///
/// 抽出来只为一件事：让「不能重复建目录」这条逻辑能被单测覆盖
/// （真实实现走 [FileApi]）。
abstract class BackupFolderApi {
  Future<List<BackupFolderEntry>> list(String uri);

  Future<void> create(String parentUri, String name, {required bool errOnConflict});

  /// 移入回收站 / 删除
  Future<void> trash(List<String> uris);
}

/// 真实实现：[FileApi]
class FileApiBackupFolder implements BackupFolderApi {
  const FileApiBackupFolder();

  @override
  Future<List<BackupFolderEntry>> list(String uri) async {
    final data = await FileApi.listFiles(uri, useCache: false, pageSize: 200);
    final files = data['files'];
    if (files is! List) return const <BackupFolderEntry>[];
    final out = <BackupFolderEntry>[];
    for (final f in files) {
      if (f is! Map) continue;
      final n = f['name']?.toString() ?? '';
      final p = f['path']?.toString() ?? '';
      if (n.isEmpty || p.isEmpty) continue;
      out.add(BackupFolderEntry(
        n,
        p,
        isDir: (f['type'] is num) ? (f['type'] as num).toInt() == 1 : false,
      ));
    }
    return out;
  }

  @override
  Future<void> create(String parentUri, String name,
          {required bool errOnConflict}) =>
      FileApi.createFolder(parentUri, name, errOnConflict: errOnConflict);

  @override
  Future<void> trash(List<String> uris) => FileApi.deleteFiles(uris);
}

/// 云端备份会话：一次删除操作对应一个会话，负责目录准备与文件名去重。
///
/// 为什么要「先上传再软删除」：Cloudreve 的回收站在云盘侧，手机相册的照片
/// 必须先落到云端、再以**软删除**方式进回收站，才能做到「删了还能恢复」。
/// 因此顺序固定为 上传 → 软删除（进回收站）→ 删本地，任何一步失败都不删本地。
class MediaBackupSession {
  /// 备份目录名（在网盘根目录下）
  static const String dirName = '相册备份';

  /// 备份目录 URI 兜底值：cloudreve://my/相册备份
  /// 实际以服务端返回的 path 为准（中文路径的编码形式由服务端决定）
  static const String defaultDirUri = '${FileApi.myRootUri}/相册备份';

  MediaBackupSession({BackupFolderApi? api})
      : _api = api ?? const FileApiBackupFolder();

  final BackupFolderApi _api;

  String _dirUri = defaultDirUri;

  /// 当前实际使用的备份目录 URI
  String get dirUri => _dirUri;

  /// 目录内已占用的文件名（避免同名覆盖 / 冲突）
  final Set<String> _taken = {};

  bool _prepared = false;

  /// 本次会话清掉的「空重复目录」数量（历史遗留的 相册备份 (2) 之类）
  int cleanedDuplicates = 0;

  /// 当前正在上传的任务（供界面读取实时进度）
  UploadTaskModel? activeTask;

  /// 准备备份目录。
  ///
  /// **绝不无条件新建**：Cloudreve 在 `err_on_conflict=false` 时遇到同名会
  /// **自动改名**成「相册备份 (2)」。以前这里每次删除都建一次目录，于是
  /// 每删一次就多一个空文件夹。现在改成：先找已存在的 → 真的没有才建
  /// （且要求重名报错）→ 顺手清掉历史遗留的空「相册备份 (N)」。
  Future<void> prepare() async {
    if (_prepared) return;

    var root = <BackupFolderEntry>[];
    try {
      root = await _api.list(FileApi.myRootUri);
    } catch (_) {
      // 列不出根目录：走兜底 URI，仍然尝试创建一次，别让删除流程卡住
    }

    var target = pickBackupFolder(root);
    if (target == null) {
      try {
        await _api.create(FileApi.myRootUri, dirName, errOnConflict: true);
      } catch (_) {
        // 同名已存在（上一次已建好 / 并发建）：忽略，下面重新列一次找它
      }
      try {
        root = await _api.list(FileApi.myRootUri);
      } catch (_) {}
      target = pickBackupFolder(root);
    }
    if (target != null) _dirUri = target.path;

    // 清理历史遗留的空重复目录（非空的一律不动，删了会丢备份）
    try {
      for (final e in root.where((x) => x.isDir && isDuplicateBackupName(x.name))) {
        final inner = await _api.list(e.path);
        if (inner.isEmpty) {
          await _api.trash([e.path]);
          cleanedDuplicates++;
        }
      }
    } catch (_) {}

    // 目录内已占用的文件名
    try {
      for (final f in await _api.list(_dirUri)) {
        _taken.add(f.name);
      }
    } catch (_) {
      // 目录刚建好时可能还列不出内容；退化为「重名时换名重试」
    }
    _prepared = true;
  }

  /// 预留一个不重复的文件名（重名时追加序号）
  String _reserve(String name) {
    if (!_taken.contains(name)) {
      _taken.add(name);
      return name;
    }
    final dot = name.lastIndexOf('.');
    final base = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '';
    for (var i = 1;; i++) {
      final candidate = '$base ($i)$ext';
      if (!_taken.contains(candidate)) {
        _taken.add(candidate);
        return candidate;
      }
    }
  }

  /// 给文件名加时间戳后缀（首轮失败后的兜底重试）
  String _stamped(String name) {
    final now = DateTime.now();
    final stamp = '${now.year}'
        '${now.month.toString().padLeft(2, '0')}'
        '${now.day.toString().padLeft(2, '0')}_'
        '${now.hour.toString().padLeft(2, '0')}'
        '${now.minute.toString().padLeft(2, '0')}'
        '${now.second.toString().padLeft(2, '0')}';
    final dot = name.lastIndexOf('.');
    if (dot <= 0) return '${name}_$stamp';
    return '${name.substring(0, dot)}_$stamp${name.substring(dot)}';
  }

  /// 上传单个文件并立刻软删除（进回收站）。
  ///
  /// 返回 success 表示「云端已存在且已在回收站」，调用方才可以删手机本地。
  Future<BackupResult> backupAndTrash({
    required String name,
    required String path,
    required int size,
  }) async {
    if (!_prepared) await prepare();

    var lastError = '上传未完成';
    // 第一轮用原名，若因重名 / 抖动失败，换带时间戳的名字再试一次
    for (var attempt = 0; attempt < 2; attempt++) {
      final safeName = _reserve(attempt == 0 ? name : _stamped(name));
      final uri = '$_dirUri/${Uri.encodeComponent(safeName)}';

      final task = await UploadManager.instance.startUploadAndWait(
        name: safeName,
        uri: uri,
        sourcePath: path,
        size: size,
        onStarted: (t) => activeTask = t,
      );
      activeTask = null;

      if (task.status != UploadStatus.finished) {
        lastError = task.error ?? '上传未完成';
        if (attempt == 0 && _looksLikeConflict(lastError)) continue;
        return BackupResult.failure(lastError);
      }

      try {
        // skipSoftDelete 默认 false → 进回收站，30 天内可在「回收站」页恢复
        await FileApi.deleteFiles([uri]);
        return BackupResult.success('', safeName);
      } catch (e) {
        return BackupResult.failure(
            '已上传但移入回收站失败：${errorText(e, '未知错误')}');
      }
    }
    return BackupResult.failure(lastError);
  }

  /// 失败原因是否为「同名 / 目标已存在」类冲突
  bool _looksLikeConflict(String message) {
    return message.contains('同名') ||
        message.contains('已存在') ||
        message.contains('exists') ||
        message.contains('40004');
  }
}

/// 从根目录条目里挑出备份目录。
///
/// 优先精确同名；其次「名字里同时含 相册 和 备份」（用户可能手动改成了
/// 「手机相册备份」这种）；「相册备份 (2)」这类自动改名出来的不当作目标，
/// 它们是待清理的垃圾。找不到返回 null，由调用方去新建。
BackupFolderEntry? pickBackupFolder(
  List<BackupFolderEntry> entries, {
  String dirName = MediaBackupSession.dirName,
}) {
  BackupFolderEntry? exact;
  BackupFolderEntry? fuzzy;
  for (final e in entries) {
    if (!e.isDir) continue;
    if (e.name == dirName) {
      exact ??= e;
      continue;
    }
    if (isDuplicateBackupName(e.name, dirName: dirName)) continue;
    if (e.name.contains('相册') && e.name.contains('备份')) {
      fuzzy ??= e;
    }
  }
  return exact ?? fuzzy;
}

/// 是否是自动改名出来的重复目录：「相册备份 (2)」「相册备份(3)」「相册备份 4」
///
/// 全角 / 半角括号、有无空格都算；「相册备份」「我的相册备份」「相册备份 (2).jpg」
/// 都不算。
bool isDuplicateBackupName(
  String name, {
  String dirName = MediaBackupSession.dirName,
}) {
  if (!name.startsWith(dirName)) return false;
  final rest = name.substring(dirName.length);
  if (rest.isEmpty) return false;
  // 必须紧跟空格或括号：「相册备份2024」是用户自己起的名字，不能当成重复目录
  if (!rest.startsWith(' ') && !rest.startsWith('(') && !rest.startsWith('（')) {
    return false;
  }
  return RegExp(r'^\s*[\(（]?\s*\d+\s*[\)）]?$').hasMatch(rest);
}

/// 批量删除本机文件：先备份到云端回收站，再删手机相册。
///
/// 顺序保证：只有 [MediaBackupSession.backupAndTrash] 成功的项才会进入本地删除，
/// 因此中途网络失败 / 上传失败都不会造成手机上的原图丢失。
Future<BackupDeleteOutcome> backupAndDeleteLocal(
  List<LocalDeleteItem> items, {
  void Function(int index, String name, double ratio)? onProgress,
  void Function(String stage)? onStage,
}) async {
  final failures = <String>[];
  final backed = <LocalDeleteItem>[];

  onStage?.call('准备云端备份目录');
  final session = MediaBackupSession();
  try {
    await session.prepare();
  } catch (_) {
    // 准备失败不中止：逐条上传时会暴露具体原因
  }

  for (var i = 0; i < items.length; i++) {
    final it = items[i];
    onProgress?.call(i, it.name, 0);
    // UploadManager 的进度回调是内部节流通知，这里按 300ms 轮询任务快照
    final ticker = Timer.periodic(const Duration(milliseconds: 300), (_) {
      final t = session.activeTask;
      if (t != null) onProgress?.call(i, it.name, t.progress);
    });
    try {
      final r = await session.backupAndTrash(
          name: it.name, path: it.path, size: it.size);
      if (r.ok) {
        backed.add(it);
        // 回收站里的 URI 取不到云端缩略图，趁手机上的原图还在先存一份
        await TrashThumbCache.remember(it.asset, r.cloudName);
      } else {
        failures.add('「${it.name}」未删除（备份失败：${r.message}）');
      }
    } catch (e) {
      failures.add('「${it.name}」未删除（${errorText(e, '未知错误')}）');
    } finally {
      ticker.cancel();
    }
    onProgress?.call(i, it.name, 1);
  }

  onStage?.call('从手机相册删除');
  var deletedIds = <String>[];
  if (backed.isNotEmpty) {
    try {
      final r = await deleteLocalAssets(backed.map((e) => e.asset).toList());
      deletedIds = r.deletedIds;
      if (r.keptIds.isNotEmpty) {
        final names = backed
            .where((e) => r.keptIds.contains(e.asset.id))
            .map((e) => e.name)
            .join('、');
        failures.add('$names：云端已备份，但手机端没能删掉（可在回收站恢复）');
      }
      if (r.error != null && r.keptIds.isEmpty && r.deletedIds.isEmpty) {
        failures.add('手机相册删除失败：${r.error}（云端已备份，可在回收站恢复）');
      }
    } catch (e) {
      failures.add(
          '手机相册删除失败：${errorText(e, '未知错误')}（云端已备份，可在回收站恢复）');
    }
  }

  return BackupDeleteOutcome(
    backedUp: backed.length,
    deletedLocal: deletedIds.length,
    deletedIds: deletedIds,
    failures: failures,
  );
}

/// 手机相册删除的**真实**结果（以 MediaStore 复查为准）
class LocalDeleteResult {
  /// 确实已经从手机相册消失的 id
  final List<String> deletedIds;

  /// 仍然存在（没删掉）的 id
  final List<String> keptIds;

  /// 是否走了静默删除（没有系统确认弹窗）
  final bool silent;

  /// 删除过程中的异常文案
  final String? error;

  const LocalDeleteResult({
    required this.deletedIds,
    required this.keptIds,
    required this.silent,
    this.error,
  });
}

/// 从手机相册删除资产，并**以复查结果**为准返回真相。
///
/// 两条路径：
/// 1. 有「所有文件访问权限」→ 原生 `ContentResolver.delete`，静默无弹窗；
/// 2. 没有该权限 → 交给 photo_manager（Android 11+ 会弹系统确认，这是系统强制）。
///
/// 无论哪条路径，最终都用 `existsMedia` 复查 MediaStore，因为
/// photo_manager 的 `deleteWithIds` 在 Android 11+ 返回的是「请求的 id」，
/// 不是「真正删掉的 id」，拿它判断会误报「被系统阻止、并未删除」。
Future<LocalDeleteResult> deleteLocalAssets(List<AssetEntity> assets) async {
  final ids = assets.map((e) => e.id).toList();
  if (ids.isEmpty) {
    return const LocalDeleteResult(
      deletedIds: [],
      keptIds: [],
      silent: false,
    );
  }

  // 只有纯数字的 MediaStore id 才能走原生删除
  final numeric = ids.every((id) => int.tryParse(id) != null);
  var silent = false;
  String? error;

  if (numeric && await MediaDeleteBridge.hasAllFilesAccess()) {
    try {
      final done = await MediaDeleteBridge.deleteMedia(ids);
      // null = 通道不可用 / 权限失效，退回系统确认路径
      silent = done != null;
    } catch (e) {
      error = errorText(e, '删除失败');
    }
  }

  if (!silent) {
    try {
      // 返回值不可信，这里只当作「已发起删除」
      await PhotoManager.editor.deleteWithIds(ids);
    } catch (e) {
      error ??= errorText(e, '删除失败');
    }
  }

  final stillThere = await _queryStillExisting(ids);
  final keptIds = ids.where(stillThere.contains).toList();
  final deletedIds = ids.where((id) => !stillThere.contains(id)).toList();
  return LocalDeleteResult(
    deletedIds: deletedIds,
    keptIds: keptIds,
    silent: silent,
    error: error,
  );
}

/// 查这批 id 里现在仍然存在的部分。
///
/// MediaStore 的索引更新可能滞后一拍，所以对「仍然存在」的再多复查几次：
/// 只有始终查得到的才算「真的没删掉」，避免已经删成功却报失败的误报。
Future<Set<String>> _queryStillExisting(List<String> ids) async {
  final first = await MediaDeleteBridge.existingIds(ids);
  if (first == null) {
    // 原生查询不可用（非 Android 等）：退回 photo_manager 逐条查
    return _existingByPhotoManager(ids);
  }
  var alive = first;
  const delays = [
    Duration(milliseconds: 120),
    Duration(milliseconds: 220),
    Duration(milliseconds: 350),
  ];
  for (final d in delays) {
    if (alive.isEmpty) break;
    await Future.delayed(d);
    final again = await MediaDeleteBridge.existingIds(alive.toList());
    if (again == null) break;
    alive = again;
  }
  return alive;
}

Future<Set<String>> _existingByPhotoManager(List<String> ids) async {
  final out = <String>{};
  for (final id in ids) {
    try {
      final e = await AssetEntity.fromId(id);
      if (e != null) out.add(id);
    } catch (_) {
      // 查不到就当已删除，交给调用方的失败清单兜底
    }
  }
  return out;
}
