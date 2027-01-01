import 'dart:convert';

enum DriveItemType { folder, file }

enum DriveSortField {
  name,
  updatedAt,
  size,
  type;

  String get label => switch (this) {
    DriveSortField.name => 'Name',
    DriveSortField.updatedAt => 'Date modified',
    DriveSortField.size => 'Size',
    DriveSortField.type => 'Type',
  };

  static DriveSortField fromName(String? raw) {
    for (final value in DriveSortField.values) {
      if (value.name == raw) return value;
    }
    return DriveSortField.name;
  }
}

enum DriveFilter {
  all,
  images,
  videos,
  audio,
  documents,
  archives,
  encrypted,
  offline;

  String get label => switch (this) {
    DriveFilter.all => 'All',
    DriveFilter.images => 'Images',
    DriveFilter.videos => 'Videos',
    DriveFilter.audio => 'Audio',
    DriveFilter.documents => 'Documents',
    DriveFilter.archives => 'Archives',
    DriveFilter.encrypted => 'Encrypted',
    DriveFilter.offline => 'Offline',
  };
}

enum DriveView { myDrive, recent, starred, offline, trash }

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

/// Saved snapshot of a previous version of a [DriveItem]'s file content.
class FileRevision {
  const FileRevision({
    required this.id,
    required this.name,
    required this.size,
    required this.chunks,
    required this.savedAt,
    this.sha256,
    this.encrypted = false,
  });

  final String id;
  final String name;
  final int size;
  final String? sha256;
  final bool encrypted;
  final List<FileChunk> chunks;
  final DateTime savedAt;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'size': size,
    'sha256': sha256,
    'encrypted': encrypted,
    'chunks': chunks.map((c) => c.toJson()).toList(),
    'savedAt': savedAt.toUtc().toIso8601String(),
  };

  factory FileRevision.fromJson(Map<String, dynamic> json) {
    final rawChunks = (json['chunks'] as List<dynamic>?) ?? const [];
    final parsedChunks = rawChunks
        .whereType<Map<String, dynamic>>()
        .map(FileChunk.fromJson)
        .toList();
    if (parsedChunks.length > 1) {
      parsedChunks.sort((a, b) => a.index.compareTo(b.index));
    }
    final savedRaw = json['savedAt'] as String?;
    return FileRevision(
      id: (json['id'] as String?) ?? '',
      name: (json['name'] as String?) ?? '',
      size: (json['size'] as num?)?.toInt() ?? 0,
      sha256: json['sha256'] as String?,
      encrypted: (json['encrypted'] as bool?) ?? false,
      chunks: parsedChunks,
      savedAt:
          (savedRaw == null ? null : DateTime.tryParse(savedRaw))?.toUtc() ??
          DateTime.now().toUtc(),
    );
  }
}

/// Records permanent deletion of a [DriveItem] so offline devices do not
/// resurrect it during multi-device index merges.
class IndexTombstone {
  const IndexTombstone({required this.id, required this.deletedAt});

  final String id;
  final DateTime deletedAt;

  Map<String, dynamic> toJson() => {
    'id': id,
    'deletedAt': deletedAt.toUtc().toIso8601String(),
  };

  factory IndexTombstone.fromJson(Map<String, dynamic> json) {
    final raw = json['deletedAt'] as String?;
    return IndexTombstone(
      id: (json['id'] as String?) ?? '',
      deletedAt:
          (raw == null ? null : DateTime.tryParse(raw))?.toUtc() ??
          DateTime.now().toUtc(),
    );
  }

  Map<String, Object?> toDbMap() => {
    'id': id,
    'deleted_at': deletedAt.toUtc().millisecondsSinceEpoch,
  };

  factory IndexTombstone.fromDbMap(Map<String, Object?> map) => IndexTombstone(
    id: (map['id'] as String?) ?? '',
    deletedAt: DateTime.fromMillisecondsSinceEpoch(
      (map['deleted_at'] as num?)?.toInt() ?? 0,
      isUtc: true,
    ),
  );
}

enum SyncConflictResolution { keepLocal, useRemote, keepBoth }

class SyncConflict {
  const SyncConflict({
    required this.localItem,
    required this.remoteItem,
    required this.detectedAt,
  });

  final DriveItem localItem;
  final DriveItem remoteItem;
  final DateTime detectedAt;

  String get itemId => localItem.id;

  Map<String, Object?> toDbMap() => {
    'item_id': itemId,
    'local_json': jsonEncode(localItem.toJson()),
    'remote_json': jsonEncode(remoteItem.toJson()),
    'detected_at': detectedAt.toUtc().millisecondsSinceEpoch,
  };

  factory SyncConflict.fromDbMap(Map<String, Object?> map) => SyncConflict(
    localItem: DriveItem.fromJson(
      jsonDecode(map['local_json']! as String) as Map<String, dynamic>,
    ),
    remoteItem: DriveItem.fromJson(
      jsonDecode(map['remote_json']! as String) as Map<String, dynamic>,
    ),
    detectedAt: DateTime.fromMillisecondsSinceEpoch(
      (map['detected_at'] as num?)?.toInt() ?? 0,
      isUtc: true,
    ),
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
    this.starred = false,
    this.pinnedOffline = false,
    this.tags = const [],
    this.colorHex,
    this.chunks = const [],
    this.revisions = const [],
    this.deletedAt,
    this.playbackPositionMs = 0,
    this.playbackDurationMs = 0,
    this.lastWatchedAtMs = 0,
  });

  static const int maxRevisions = 10;
  static const int maxTags = 20;

  final String id;
  final String? parentId;
  final String name;
  final DriveItemType type;
  final int size;
  final String? mimeType;
  final String? sha256;
  final bool encrypted;
  final bool starred;

  /// Device-local flag indicating this file is stored persistently for offline access.
  final bool pinnedOffline;
  final List<String> tags;

  /// Optional hex color override for folders (e.g. `#3FB950`).
  final String? colorHex;
  final List<FileChunk> chunks;
  final List<FileRevision> revisions;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;
  final int playbackPositionMs;
  final int playbackDurationMs;
  final int lastWatchedAtMs;

  bool get isFolder => type == DriveItemType.folder;
  bool get isFile => type == DriveItemType.file;
  bool get isTrashed => deletedAt != null;

  static List<String> normalizeTags(Iterable<String> raw) {
    final seen = <String>{};
    final out = <String>[];
    for (final entry in raw) {
      final clean = entry.trim().replaceAll(RegExp(r'\s+'), ' ');
      if (clean.isEmpty) continue;
      final limited = clean.length > 32 ? clean.substring(0, 32) : clean;
      if (seen.add(limited.toLowerCase())) {
        out.add(limited);
        if (out.length >= maxTags) break;
      }
    }
    return out;
  }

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
    bool? starred,
    bool? pinnedOffline,
    List<String>? tags,
    String? colorHex,
    bool clearColorHex = false,
    List<FileChunk>? chunks,
    List<FileRevision>? revisions,
    DateTime? createdAt,
    DateTime? updatedAt,
    DateTime? deletedAt,
    bool clearDeletedAt = false,
    int? playbackPositionMs,
    int? playbackDurationMs,
    int? lastWatchedAtMs,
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
      starred: starred ?? this.starred,
      pinnedOffline: pinnedOffline ?? this.pinnedOffline,
      tags: tags ?? this.tags,
      colorHex: clearColorHex ? null : (colorHex ?? this.colorHex),
      chunks: chunks ?? this.chunks,
      revisions: revisions ?? this.revisions,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: clearDeletedAt ? null : (deletedAt ?? this.deletedAt),
      playbackPositionMs: playbackPositionMs ?? this.playbackPositionMs,
      playbackDurationMs: playbackDurationMs ?? this.playbackDurationMs,
      lastWatchedAtMs: lastWatchedAtMs ?? this.lastWatchedAtMs,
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
    'starred': starred ? 1 : 0,
    'pinned_offline': pinnedOffline ? 1 : 0,
    'tags_json': jsonEncode(tags),
    'color_hex': colorHex,
    'chunks_json': jsonEncode(chunks.map((c) => c.toJson()).toList()),
    'revisions_json': jsonEncode(revisions.map((r) => r.toJson()).toList()),
    'created_at': createdAt.toUtc().millisecondsSinceEpoch,
    'updated_at': updatedAt.toUtc().millisecondsSinceEpoch,
    'deleted_at': deletedAt?.toUtc().millisecondsSinceEpoch,
    'playback_position_ms': playbackPositionMs,
    'playback_duration_ms': playbackDurationMs,
    'last_watched_at_ms': lastWatchedAtMs,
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

    final rawRevisions = map['revisions_json'] as String?;
    List<FileRevision> parsedRevisions = const <FileRevision>[];
    if (rawRevisions != null && rawRevisions.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawRevisions);
        if (decoded is List) {
          parsedRevisions = decoded
              .whereType<Map<String, dynamic>>()
              .map(FileRevision.fromJson)
              .toList();
          if (parsedRevisions.length > 1) {
            parsedRevisions.sort((a, b) => b.savedAt.compareTo(a.savedAt));
          }
        }
      } catch (_) {
        parsedRevisions = const <FileRevision>[];
      }
    }

    final rawTags = map['tags_json'] as String?;
    List<String> parsedTags = const <String>[];
    if (rawTags != null && rawTags.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawTags);
        if (decoded is List) {
          parsedTags = normalizeTags(decoded.whereType<String>());
        }
      } catch (_) {}
    }
    final rawColor = map['color_hex'] as String?;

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
      starred: ((map['starred'] as num?)?.toInt() ?? 0) == 1,
      pinnedOffline: ((map['pinned_offline'] as num?)?.toInt() ?? 0) == 1,
      tags: parsedTags,
      colorHex: (rawColor != null && rawColor.isNotEmpty) ? rawColor : null,
      chunks: parsedChunks,
      revisions: parsedRevisions,
      createdAt: DateTime.fromMillisecondsSinceEpoch(createdMs, isUtc: true),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(updatedMs, isUtc: true),
      deletedAt: deletedMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(deletedMs, isUtc: true),
      playbackPositionMs: (map['playback_position_ms'] as num?)?.toInt() ?? 0,
      playbackDurationMs: (map['playback_duration_ms'] as num?)?.toInt() ?? 0,
      lastWatchedAtMs: (map['last_watched_at_ms'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    if (parentId != null) 'parentId': parentId,
    'name': name,
    'type': type.name,
    if (size != 0) 'size': size,
    if (mimeType != null) 'mimeType': mimeType,
    if (sha256 != null) 'sha256': sha256,
    if (encrypted) 'encrypted': encrypted,
    if (starred) 'starred': starred,
    if (tags.isNotEmpty) 'tags': tags,
    if (colorHex != null) 'colorHex': colorHex,
    if (chunks.isNotEmpty) 'chunks': chunks.map((c) => c.toJson()).toList(),
    if (revisions.isNotEmpty)
      'revisions': revisions.map((r) => r.toJson()).toList(),
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    if (deletedAt != null) 'deletedAt': deletedAt!.toUtc().toIso8601String(),
    if (playbackPositionMs > 0) 'playbackPositionMs': playbackPositionMs,
    if (playbackDurationMs > 0) 'playbackDurationMs': playbackDurationMs,
    if (lastWatchedAtMs > 0) 'lastWatchedAtMs': lastWatchedAtMs,
  };

  factory DriveItem.fromJson(Map<String, dynamic> json) {
    final chunksJson = (json['chunks'] as List<dynamic>?) ?? const [];
    final revisionsJson = (json['revisions'] as List<dynamic>?) ?? const [];
    final tagsJson = (json['tags'] as List<dynamic>?) ?? const [];
    final deletedRaw = json['deletedAt'] as String?;
    final createdRaw = json['createdAt'] as String?;
    final updatedRaw = json['updatedAt'] as String?;
    final colorRaw = json['colorHex'] as String?;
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

    final parsedRevisions = revisionsJson
        .whereType<Map<String, dynamic>>()
        .map(FileRevision.fromJson)
        .toList();
    if (parsedRevisions.length > 1) {
      parsedRevisions.sort((a, b) => b.savedAt.compareTo(a.savedAt));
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
      starred: (json['starred'] as bool?) ?? false,
      tags: normalizeTags(tagsJson.whereType<String>()),
      colorHex: (colorRaw != null && colorRaw.isNotEmpty) ? colorRaw : null,
      chunks: parsedChunks,
      revisions: parsedRevisions,
      createdAt: createdAt,
      updatedAt: updatedAt,
      deletedAt: deletedAt,
      playbackPositionMs: (json['playbackPositionMs'] as num?)?.toInt() ?? 0,
      playbackDurationMs: (json['playbackDurationMs'] as num?)?.toInt() ?? 0,
      lastWatchedAtMs: (json['lastWatchedAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}
