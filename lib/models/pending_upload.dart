import 'dart:convert';

import 'drive_item.dart';

/// Persisted checkpoint for an in-progress or interrupted chunked upload so
/// subsequent retries resume from the last committed Telegram chunk instead of
/// re-uploading the entire file.
class PendingUpload {
  const PendingUpload({
    required this.uploadKey,
    required this.filePath,
    required this.effectiveName,
    required this.channelId,
    required this.fileSize,
    required this.chunkSize,
    required this.totalChunks,
    required this.encrypted,
    required this.chunks,
    required this.updatedAt,
    this.parentId,
    this.sha256,
    this.itemToReplaceId,
    this.mimeType,
  });

  final String uploadKey;
  final String filePath;
  final String effectiveName;
  final String? parentId;
  final int channelId;
  final int fileSize;
  final int chunkSize;
  final int totalChunks;
  final bool encrypted;
  final String? sha256;
  final String? itemToReplaceId;
  final String? mimeType;
  final List<FileChunk> chunks;
  final DateTime updatedAt;

  int get completedChunks => chunks.length;

  /// Approximate raw source bytes represented by all committed chunks.
  int get uploadedRawBytes {
    var total = 0;
    for (final chunk in chunks) {
      final start = chunk.index * chunkSize;
      if (start >= fileSize) continue;
      final remaining = fileSize - start;
      total += remaining < chunkSize ? remaining : chunkSize;
    }
    return total > fileSize ? fileSize : total;
  }

  double get progress =>
      fileSize <= 0 ? 0.0 : (uploadedRawBytes / fileSize).clamp(0.0, 1.0);

  /// Deterministic checkpoint key scoped to the content identity (when SHA-256
  /// is known), target channel, encryption mode, and chunk layout.
  static String buildKey({
    required int channelId,
    required String filePath,
    required int fileSize,
    required int chunkSize,
    required bool encrypted,
    String? sha256,
  }) {
    final identity = (sha256 != null && sha256.isNotEmpty)
        ? 'sha:$sha256'
        : 'path:$filePath';
    return '$channelId|${encrypted ? 'enc' : 'raw'}|$chunkSize|$fileSize|$identity';
  }

  PendingUpload copyWith({
    String? filePath,
    String? effectiveName,
    String? parentId,
    List<FileChunk>? chunks,
    DateTime? updatedAt,
  }) {
    return PendingUpload(
      uploadKey: uploadKey,
      filePath: filePath ?? this.filePath,
      effectiveName: effectiveName ?? this.effectiveName,
      parentId: parentId ?? this.parentId,
      channelId: channelId,
      fileSize: fileSize,
      chunkSize: chunkSize,
      totalChunks: totalChunks,
      encrypted: encrypted,
      sha256: sha256,
      itemToReplaceId: itemToReplaceId,
      mimeType: mimeType,
      chunks: chunks ?? this.chunks,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, Object?> toDbMap() => {
    'upload_key': uploadKey,
    'file_path': filePath,
    'effective_name': effectiveName,
    'parent_id': parentId,
    'channel_id': channelId,
    'file_size': fileSize,
    'chunk_size': chunkSize,
    'total_chunks': totalChunks,
    'encrypted': encrypted ? 1 : 0,
    'sha256': sha256,
    'item_to_replace_id': itemToReplaceId,
    'mime_type': mimeType,
    'chunks_json': jsonEncode(chunks.map((c) => c.toJson()).toList()),
    'updated_at': updatedAt.toUtc().millisecondsSinceEpoch,
  };

  factory PendingUpload.fromDbMap(Map<String, Object?> map) {
    final rawChunks = map['chunks_json'] as String?;
    List<FileChunk> parsedChunks = const <FileChunk>[];
    if (rawChunks != null && rawChunks.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawChunks);
        if (decoded is List) {
          parsedChunks = decoded
              .whereType<Map<String, dynamic>>()
              .map(FileChunk.fromJson)
              .toList()
            ..sort((a, b) => a.index.compareTo(b.index));
        }
      } catch (_) {
        parsedChunks = const <FileChunk>[];
      }
    }
    return PendingUpload(
      uploadKey: (map['upload_key'] as String?) ?? '',
      filePath: (map['file_path'] as String?) ?? '',
      effectiveName: (map['effective_name'] as String?) ?? '',
      parentId: map['parent_id'] as String?,
      channelId: (map['channel_id'] as num?)?.toInt() ?? 0,
      fileSize: (map['file_size'] as num?)?.toInt() ?? 0,
      chunkSize: (map['chunk_size'] as num?)?.toInt() ?? 0,
      totalChunks: (map['total_chunks'] as num?)?.toInt() ?? 1,
      encrypted: ((map['encrypted'] as num?)?.toInt() ?? 0) == 1,
      sha256: map['sha256'] as String?,
      itemToReplaceId: map['item_to_replace_id'] as String?,
      mimeType: map['mime_type'] as String?,
      chunks: parsedChunks,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
        (map['updated_at'] as num?)?.toInt() ?? 0,
        isUtc: true,
      ),
    );
  }
}
