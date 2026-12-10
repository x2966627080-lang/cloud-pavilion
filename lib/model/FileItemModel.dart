/// V4 文件对象模型
/// type: 0=文件, 1=文件夹；path 为完整 URI（cloudreve://my/...）
class FileItemModel {
  final int type;
  final String id;
  final String name;
  final int size;

  /// 服务端**确实返回了** size 字段
  ///
  /// 有些接口（搜索 / 分享 / 部分第三方实现）不带 size，这时候 [size] 只是
  /// 兜底的 0，不能拿它当「空文件」处理 —— 否则整页文件都会被当成上传中的
  /// 占位记录隐藏掉。
  final bool sizeKnown;
  final String path;
  final String? createdAt;
  final String? updatedAt;
  /// 文件元数据（music:title / music:artist / stream:* 等）
  final Map<String, String>? metadata;

  bool get isDir => type == 1;

  const FileItemModel({
    required this.type,
    required this.id,
    required this.name,
    required this.size,
    this.sizeKnown = true,
    required this.path,
    this.createdAt,
    this.updatedAt,
    this.metadata,
  });

  factory FileItemModel.fromJson(Map<String, dynamic> json) {
    final raw = json['metadata'];
    final size = json['size'];
    return FileItemModel(
      type: json['type'] ?? 0,
      id: json['id'] ?? '',
      name: json['name'] ?? '',
      size: size is num ? size.toInt() : 0,
      sizeKnown: size is num,
      path: json['path'] ?? '',
      createdAt: json['created_at'],
      updatedAt: json['updated_at'],
      metadata: raw is Map
          ? raw.map((k, v) => MapEntry(k.toString(), v.toString()))
          : null,
    );
  }
}
