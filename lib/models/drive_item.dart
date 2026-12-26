import 'dart:convert';

enum DriveItemType { folder, file }

/// Metadata for a single uploaded Telegram chunk belonging to a [DriveItem].
class FileChunk {
  const FileChunk({
    required this.index,
    required this.messageId,
    required this.size,
    this.encrypted = false,
  });

  final int index;
  final int messageId;
  final int size;
  final bool encrypted;

  Map<String, dynamic> toJson() => {
        'index': index,
        'messageId': messageId,
        'size': size,
        'encrypted': encrypted,
      };

  factory FileChunk.fromJson(Map<String, dynamic> json) => FileChunk(
        index: (json['index'] as num?)?.toInt() ?? 0,
        messageId: (json['messageId'] as num?)?.toInt() ?? 0,
        size: (json['size'] as num?)?.toInt() ?? 0,
        encrypted: (json['encrypted'] as bool?) ?? false,
      );
}

/// Virtual filesystem node (folder or file) stored in the local SQLite index
/// and optionally synced as a pinned snapshot inside the Telegram storage channel.
class DriveItem {
  const DriveItem({
    required this.id,
    required this.name,
    required this.type,
    required this.createdAt,
    required this.updatedAt,
    this.parentId,
    this.size = 0,
    this.mimeType,
    this.sha256,
    this.encrypted = false,
    this.chunks = const [],
    this.deletedAt,
  });

  final String id;
  final String? parentId;
  final String name;
  final DriveItemType type;
  final int size;
  final String? mimeType;
  final String? sha256;
  final bool encrypted;
  final List<FileChunk> chunks;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;

  bool get isFolder => type == DriveItemType.folder;
  bool get isFile => type == DriveItemType.file;
  bool get isTrashed => deletedAt != null;

  DriveItem copyWith({
    String? id,
    String? parentId,
    bool clearParentId = false,
    String? name,
    DriveItemType? type,
    int? size,
    String? mimeType,
    String? sha256,
    bool? encrypted,
    List<FileChunk>? chunks,
    DateTime? createdAt,
    DateTime? updatedAt,
    DateTime? deletedAt,
    bool clearDeletedAt = false,
  }) {
    return DriveItem(
      id: id ?? this.id,
      parentId: clearParentId ? null : (parentId ?? this.parentId),
      name: name ?? this.name,
      type: type ?? this.type,
      size: size ?? this.size,
      mimeType: mimeType ?? this.mimeType,
      sha256: sha256 ?? this.sha256,
      encrypted: encrypted ?? this.encrypted,
      chunks: chunks ?? this.chunks,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: clearDeletedAt ? null : (deletedAt ?? this.deletedAt),
    );
  }

  Map<String, Object?> toDbMap() => {
        'id': id,
        'parent_id': parentId,
        'name': name,
        'type': type.name,
        'size': size,
        'mime_type': mimeType,
        'sha256': sha256,
        'encrypted': encrypted ? 1 : 0,
        'chunks_json': jsonEncode(chunks.map((c) => c.toJson()).toList()),
        'created_at': createdAt.toUtc().millisecondsSinceEpoch,
        'updated_at': updatedAt.toUtc().millisecondsSinceEpoch,
        'deleted_at': deletedAt?.toUtc().millisecondsSinceEpoch,
      };

  factory DriveItem.fromDbMap(Map<String, Object?> map) {
    final rawChunks = map['chunks_json'] as String?;
    List<FileChunk> parsedChunks = const <FileChunk>[];
    if (rawChunks != null && rawChunks.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawChunks);
        if (decoded is List) {
          parsedChunks = decoded
              .whereType<Map<String, dynamic>>()
              .map(FileChunk.fromJson)
              .toList();
          if (parsedChunks.length > 1) {
            parsedChunks.sort((a, b) => a.index.compareTo(b.index));
          }
        }
      } catch (_) {
        parsedChunks = const <FileChunk>[];
      }
    }

    final deletedMs = (map['deleted_at'] as num?)?.toInt();
    final createdMs = (map['created_at'] as num?)?.toInt() ?? 0;
    final updatedMs = (map['updated_at'] as num?)?.toInt() ?? createdMs;

    return DriveItem(
      id: (map['id'] as String?) ?? '',
      parentId: map['parent_id'] as String?,
      name: (map['name'] as String?) ?? '',
      type: (map['type'] as String?) == DriveItemType.folder.name
          ? DriveItemType.folder
          : DriveItemType.file,
      size: (map['size'] as num?)?.toInt() ?? 0,
      mimeType: map['mime_type'] as String?,
      sha256: map['sha256'] as String?,
      encrypted: ((map['encrypted'] as num?)?.toInt() ?? 0) == 1,
      chunks: parsedChunks,
      createdAt: DateTime.fromMillisecondsSinceEpoch(createdMs, isUtc: true),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(updatedMs, isUtc: true),
      deletedAt: deletedMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(deletedMs, isUtc: true),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'parentId': parentId,
        'name': name,
        'type': type.name,
        'size': size,
        'mimeType': mimeType,
        'sha256': sha256,
        'encrypted': encrypted,
        'chunks': chunks.map((c) => c.toJson()).toList(),
        'createdAt': createdAt.toUtc().toIso8601String(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
        'deletedAt': deletedAt?.toUtc().toIso8601String(),
      };

  factory DriveItem.fromJson(Map<String, dynamic> json) {
    final chunksJson = (json['chunks'] as List<dynamic>?) ?? const [];
    final deletedRaw = json['deletedAt'] as String?;
    final createdRaw = json['createdAt'] as String?;
    final updatedRaw = json['updatedAt'] as String?;
    final nowUtc = DateTime.now().toUtc();
    final createdAt =
        (createdRaw == null ? null : DateTime.tryParse(createdRaw))?.toUtc() ??
            nowUtc;
    final updatedAt =
        (updatedRaw == null ? null : DateTime.tryParse(updatedRaw))?.toUtc() ??
            createdAt;
    final deletedAt =
        (deletedRaw == null ? null : DateTime.tryParse(deletedRaw))?.toUtc();

    final parsedChunks = chunksJson
        .whereType<Map<String, dynamic>>()
        .map(FileChunk.fromJson)
        .toList();
    if (parsedChunks.length > 1) {
      parsedChunks.sort((a, b) => a.index.compareTo(b.index));
    }

    return DriveItem(
      id: (json['id'] as String?) ?? '',
      parentId: json['parentId'] as String?,
      name: (json['name'] as String?) ?? '',
      type: (json['type'] as String?) == DriveItemType.folder.name
          ? DriveItemType.folder
          : DriveItemType.file,
      size: (json['size'] as num?)?.toInt() ?? 0,
      mimeType: json['mimeType'] as String?,
      sha256: json['sha256'] as String?,
      encrypted: (json['encrypted'] as bool?) ?? false,
      chunks: parsedChunks,
      createdAt: createdAt,
      updatedAt: updatedAt,
      deletedAt: deletedAt,
    );
  }
}
