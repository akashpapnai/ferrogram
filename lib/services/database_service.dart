import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../models/drive_item.dart';
import '../models/pending_upload.dart';

/// A cached-content search match with an optional highlighted snippet.
class CachedContentHit {
  const CachedContentHit({
    required this.item,
    this.snippet,
    this.rank = 0.0,
  });

  final DriveItem item;
  final String? snippet;
  final double rank;
}

/// Cross-platform SQLite metadata index for FerroGram.
/// Uses `sqflite_common_ffi` on Windows/Linux/macOS and native `sqflite` on Android/iOS.
class DatabaseService {
  static const int _schemaVersion = 9;
  static const String _dbFileName = 'ferrogram_index.db';
  static const String _table = 'drive_items';
  static const String _tombstonesTable = 'index_tombstones';
  static const String _conflictsTable = 'sync_conflicts';
  static const String _cachedContentTable = 'cached_content_index';
  static const String _cachedContentFtsTable = 'cached_content_fts';
  static const String _pendingUploadsTable = 'pending_uploads';
  static const int maxCachedContentIndexBytes = 100 * 1024 * 1024;

  Database? _db;
  Future<Database>? _openFuture;
  bool _ftsAvailable = false;
  bool _ftsChecked = false;
  static bool _ffiInitialized = false;

  static void ensureInitializedForPlatform() {
    if (!_ffiInitialized &&
        (Platform.isLinux || Platform.isWindows || Platform.isMacOS)) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      _ffiInitialized = true;
    }
  }

  Future<Database> _database() async {
    final existing = _db;
    if (existing != null && existing.isOpen) return existing;
    final inFlight = _openFuture;
    if (inFlight != null) return inFlight;

    final future = _openDatabaseInternal();
    _openFuture = future;
    try {
      final db = await future;
      _db = db;
      return db;
    } finally {
      if (identical(_openFuture, future)) {
        _openFuture = null;
      }
    }
  }

  Future<Database> _openDatabaseInternal() async {
    ensureInitializedForPlatform();
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    final dbPath = p.join(dir.path, _dbFileName);

    return openDatabase(
      dbPath,
      version: _schemaVersion,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE $_table (
            id TEXT PRIMARY KEY,
            parent_id TEXT,
            name TEXT NOT NULL,
            type TEXT NOT NULL,
            size INTEGER NOT NULL DEFAULT 0,
            mime_type TEXT,
            sha256 TEXT,
            encrypted INTEGER NOT NULL DEFAULT 0,
            starred INTEGER NOT NULL DEFAULT 0,
            pinned_offline INTEGER NOT NULL DEFAULT 0,
            tags_json TEXT NOT NULL DEFAULT '[]',
            color_hex TEXT,
            chunks_json TEXT NOT NULL DEFAULT '[]',
            revisions_json TEXT NOT NULL DEFAULT '[]',
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            deleted_at INTEGER,
            playback_position_ms INTEGER NOT NULL DEFAULT 0,
            playback_duration_ms INTEGER NOT NULL DEFAULT 0,
            last_watched_at_ms INTEGER NOT NULL DEFAULT 0
          )
        ''');
        await db.execute('''
          CREATE TABLE $_tombstonesTable (
            id TEXT PRIMARY KEY,
            deleted_at INTEGER NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE $_conflictsTable (
            item_id TEXT PRIMARY KEY,
            local_json TEXT NOT NULL,
            remote_json TEXT NOT NULL,
            detected_at INTEGER NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE $_cachedContentTable (
            item_id TEXT PRIMARY KEY,
            updated_at INTEGER NOT NULL,
            modified_at INTEGER NOT NULL,
            cache_path TEXT NOT NULL,
            content TEXT NOT NULL
          )
        ''');
        await _ensurePendingUploadsTable(db);
        await _tryCreateFtsTable(db);
        await db.execute(
          'CREATE INDEX idx_drive_items_parent ON $_table(parent_id)',
        );
        await db.execute('CREATE INDEX idx_drive_items_name ON $_table(name)');
        await db.execute(
          'CREATE INDEX idx_drive_items_deleted_at ON $_table(deleted_at)',
        );
        await db.execute(
          'CREATE INDEX idx_drive_items_starred ON $_table(starred)',
        );
        await db.execute(
          'CREATE INDEX idx_drive_items_sha256 ON $_table(sha256)',
        );
        await db.execute(
          'CREATE INDEX idx_drive_items_updated_at ON $_table(updated_at)',
        );
        await db.execute(
          'CREATE INDEX idx_drive_items_recent ON $_table(type, deleted_at, updated_at DESC)',
        );
        await db.execute(
          'CREATE INDEX idx_drive_items_active_parent ON $_table(deleted_at, parent_id)',
        );
        await db.execute(
          'CREATE INDEX idx_drive_items_offline ON $_table(pinned_offline, type, deleted_at)',
        );
        await db.execute(
          'CREATE INDEX idx_drive_items_encrypted ON $_table(encrypted, type, deleted_at)',
        );
        await db.execute(
          'CREATE INDEX idx_drive_items_continue_watching ON $_table(last_watched_at_ms DESC) WHERE playback_position_ms > 0 AND deleted_at IS NULL',
        );
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute('ALTER TABLE $_table ADD COLUMN deleted_at INTEGER');
          await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_drive_items_deleted_at ON $_table(deleted_at)',
          );
        }
        if (oldVersion < 3) {
          await db.execute(
            'ALTER TABLE $_table ADD COLUMN starred INTEGER NOT NULL DEFAULT 0',
          );
          await db.execute(
            'ALTER TABLE $_table ADD COLUMN pinned_offline INTEGER NOT NULL DEFAULT 0',
          );
          await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_drive_items_starred ON $_table(starred)',
          );
          await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_drive_items_sha256 ON $_table(sha256)',
          );
          await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_drive_items_updated_at ON $_table(updated_at)',
          );
        }
        if (oldVersion < 4) {
          await db.execute(
            "ALTER TABLE $_table ADD COLUMN revisions_json TEXT NOT NULL DEFAULT '[]'",
          );
          await db.execute('''
            CREATE TABLE IF NOT EXISTS $_tombstonesTable (
              id TEXT PRIMARY KEY,
              deleted_at INTEGER NOT NULL
            )
          ''');
        }
        if (oldVersion < 5) {
          await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_drive_items_recent ON $_table(type, deleted_at, updated_at DESC)',
          );
          await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_drive_items_active_parent ON $_table(deleted_at, parent_id)',
          );
          await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_drive_items_offline ON $_table(pinned_offline, type, deleted_at)',
          );
          await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_drive_items_encrypted ON $_table(encrypted, type, deleted_at)',
          );
        }
        if (oldVersion < 6) {
          await db.execute(
            "ALTER TABLE $_table ADD COLUMN tags_json TEXT NOT NULL DEFAULT '[]'",
          );
          await db.execute('ALTER TABLE $_table ADD COLUMN color_hex TEXT');
        }
        if (oldVersion < 7) {
          await ensurePlaybackColumns(db);
        }
        if (oldVersion < 8) {
          await db.execute('''
            CREATE TABLE IF NOT EXISTS $_conflictsTable (
              item_id TEXT PRIMARY KEY,
              local_json TEXT NOT NULL,
              remote_json TEXT NOT NULL,
              detected_at INTEGER NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE IF NOT EXISTS $_cachedContentTable (
              item_id TEXT PRIMARY KEY,
              updated_at INTEGER NOT NULL,
              modified_at INTEGER NOT NULL,
              cache_path TEXT NOT NULL,
              content TEXT NOT NULL
            )
          ''');
        }
        if (oldVersion < 9) {
          await _ensurePendingUploadsTable(db);
          final created = await _tryCreateFtsTable(db);
          if (created) {
            await _backfillFtsTable(db);
          }
        }
      },
      onOpen: (db) async {
        await _detectFtsAvailability(db);
      },
    );
  }

  static Future<void> _ensurePendingUploadsTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_pendingUploadsTable (
        upload_key TEXT PRIMARY KEY,
        file_path TEXT NOT NULL,
        effective_name TEXT NOT NULL,
        parent_id TEXT,
        channel_id INTEGER NOT NULL,
        file_size INTEGER NOT NULL,
        chunk_size INTEGER NOT NULL,
        total_chunks INTEGER NOT NULL,
        encrypted INTEGER NOT NULL DEFAULT 0,
        sha256 TEXT,
        item_to_replace_id TEXT,
        mime_type TEXT,
        chunks_json TEXT NOT NULL DEFAULT '[]',
        updated_at INTEGER NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_pending_uploads_channel ON $_pendingUploadsTable(channel_id, updated_at DESC)',
    );
  }

  Future<bool> _tryCreateFtsTable(Database db) async {
    try {
      await db.execute('''
        CREATE VIRTUAL TABLE IF NOT EXISTS $_cachedContentFtsTable USING fts5(
          item_id UNINDEXED,
          content,
          tokenize='unicode61 remove_diacritics 2'
        )
      ''');
      _ftsAvailable = true;
      _ftsChecked = true;
      return true;
    } catch (e) {
      debugPrint('SQLite FTS5 unavailable, falling back to LIKE search: $e');
      _ftsAvailable = false;
      _ftsChecked = true;
      return false;
    }
  }

  Future<void> _backfillFtsTable(Database db) async {
    try {
      final countRows = await db.rawQuery(
        'SELECT COUNT(*) AS c FROM $_cachedContentFtsTable',
      );
      final count = (countRows.first['c'] as num?)?.toInt() ?? 0;
      if (count > 0) return;
      await db.execute('''
        INSERT INTO $_cachedContentFtsTable (item_id, content)
        SELECT item_id, content FROM $_cachedContentTable
      ''');
    } catch (e) {
      debugPrint('FTS5 backfill skipped: $e');
    }
  }

  Future<void> _detectFtsAvailability(Database db) async {
    if (_ftsChecked) return;
    try {
      final rows = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
        [_cachedContentFtsTable],
      );
      _ftsAvailable = rows.isNotEmpty;
    } catch (_) {
      _ftsAvailable = false;
    }
    _ftsChecked = true;
  }

  bool get isFts5Available => _ftsAvailable;

  @visibleForTesting
  static Future<void> ensurePlaybackColumns(Database db) async {
    final columns = (await db.rawQuery('PRAGMA table_info($_table)'))
        .map((row) => row['name'])
        .whereType<String>()
        .toSet();

    if (!columns.contains('playback_position_ms')) {
      await db.execute(
        'ALTER TABLE $_table ADD COLUMN playback_position_ms INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (!columns.contains('playback_duration_ms')) {
      await db.execute(
        'ALTER TABLE $_table ADD COLUMN playback_duration_ms INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (!columns.contains('last_watched_at_ms')) {
      await db.execute(
        'ALTER TABLE $_table ADD COLUMN last_watched_at_ms INTEGER NOT NULL DEFAULT 0',
      );
    }
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_drive_items_continue_watching ON $_table(last_watched_at_ms DESC) WHERE playback_position_ms > 0 AND deleted_at IS NULL',
    );
  }

  /// Opens an in-memory database (useful for unit tests).
  Future<void> openInMemory() async {
    await close();
    ensureInitializedForPlatform();
    _db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: _schemaVersion,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE $_table (
              id TEXT PRIMARY KEY,
              parent_id TEXT,
              name TEXT NOT NULL,
              type TEXT NOT NULL,
              size INTEGER NOT NULL DEFAULT 0,
              mime_type TEXT,
              sha256 TEXT,
              encrypted INTEGER NOT NULL DEFAULT 0,
              starred INTEGER NOT NULL DEFAULT 0,
              pinned_offline INTEGER NOT NULL DEFAULT 0,
              tags_json TEXT NOT NULL DEFAULT '[]',
              color_hex TEXT,
              chunks_json TEXT NOT NULL DEFAULT '[]',
              revisions_json TEXT NOT NULL DEFAULT '[]',
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL,
              deleted_at INTEGER,
              playback_position_ms INTEGER NOT NULL DEFAULT 0,
              playback_duration_ms INTEGER NOT NULL DEFAULT 0,
              last_watched_at_ms INTEGER NOT NULL DEFAULT 0
            )
          ''');
          await db.execute('''
            CREATE TABLE $_tombstonesTable (
              id TEXT PRIMARY KEY,
              deleted_at INTEGER NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE $_conflictsTable (
              item_id TEXT PRIMARY KEY,
              local_json TEXT NOT NULL,
              remote_json TEXT NOT NULL,
              detected_at INTEGER NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE $_cachedContentTable (
              item_id TEXT PRIMARY KEY,
              updated_at INTEGER NOT NULL,
              modified_at INTEGER NOT NULL,
              cache_path TEXT NOT NULL,
              content TEXT NOT NULL
            )
          ''');
          await _ensurePendingUploadsTable(db);
          await _tryCreateFtsTable(db);
          await db.execute(
            'CREATE INDEX idx_drive_items_continue_watching ON $_table(last_watched_at_ms DESC) WHERE playback_position_ms > 0 AND deleted_at IS NULL',
          );
        },
      ),
    );
  }

  Future<List<DriveItem>> listChildren(String? parentId) async {
    final db = await _database();
    final rows = parentId == null
        ? await db.query(
            _table,
            where: 'parent_id IS NULL AND deleted_at IS NULL',
            orderBy:
                "CASE WHEN type = 'folder' THEN 0 ELSE 1 END, LOWER(name) ASC",
          )
        : await db.query(
            _table,
            where: 'parent_id = ? AND deleted_at IS NULL',
            whereArgs: [parentId],
            orderBy:
                "CASE WHEN type = 'folder' THEN 0 ELSE 1 END, LOWER(name) ASC",
          );
    return rows.map(DriveItem.fromDbMap).toList();
  }

  Future<List<DriveItem>> listStarred({String? query}) async {
    final db = await _database();
    final trimmed = query?.trim() ?? '';
    final List<Map<String, Object?>> rows;
    if (trimmed.isNotEmpty) {
      final escaped = _escapeLike(trimmed);
      rows = await db.query(
        _table,
        where: r"starred = 1 AND deleted_at IS NULL AND LOWER(name) LIKE ? ESCAPE '\'",
        whereArgs: ['%$escaped%'],
        orderBy: "CASE WHEN type = 'folder' THEN 0 ELSE 1 END, LOWER(name) ASC",
      );
    } else {
      rows = await db.query(
        _table,
        where: 'starred = 1 AND deleted_at IS NULL',
        orderBy: "CASE WHEN type = 'folder' THEN 0 ELSE 1 END, LOWER(name) ASC",
      );
    }
    return rows.map(DriveItem.fromDbMap).toList();
  }

  Future<List<DriveItem>> listRecent({int limit = 50, String? query}) async {
    final db = await _database();
    final trimmed = query?.trim() ?? '';
    final List<Map<String, Object?>> rows;
    if (trimmed.isNotEmpty) {
      final escaped = _escapeLike(trimmed);
      rows = await db.query(
        _table,
        where: r"type = 'file' AND deleted_at IS NULL AND LOWER(name) LIKE ? ESCAPE '\'",
        whereArgs: ['%$escaped%'],
        orderBy: 'updated_at DESC',
        limit: limit,
      );
    } else {
      rows = await db.query(
        _table,
        where: "type = 'file' AND deleted_at IS NULL",
        orderBy: 'updated_at DESC',
        limit: limit,
      );
    }
    return rows.map(DriveItem.fromDbMap).toList();
  }

  Future<List<DriveItem>> listGalleryMedia({int limit = 2000}) async {
    final db = await _database();
    final rows = await db.query(
      _table,
      where: '''
        type = 'file'
        AND deleted_at IS NULL
        AND (
          LOWER(COALESCE(mime_type, '')) LIKE 'image/%'
          OR LOWER(COALESCE(mime_type, '')) LIKE 'video/%'
          OR LOWER(name) LIKE '%.jpg'
          OR LOWER(name) LIKE '%.jpeg'
          OR LOWER(name) LIKE '%.png'
          OR LOWER(name) LIKE '%.gif'
          OR LOWER(name) LIKE '%.webp'
          OR LOWER(name) LIKE '%.bmp'
          OR LOWER(name) LIKE '%.heic'
          OR LOWER(name) LIKE '%.heif'
          OR LOWER(name) LIKE '%.avif'
          OR LOWER(name) LIKE '%.tif'
          OR LOWER(name) LIKE '%.tiff'
          OR LOWER(name) LIKE '%.mp4'
          OR LOWER(name) LIKE '%.mkv'
          OR LOWER(name) LIKE '%.mov'
          OR LOWER(name) LIKE '%.webm'
          OR LOWER(name) LIKE '%.avi'
          OR LOWER(name) LIKE '%.m4v'
          OR LOWER(name) LIKE '%.3gp'
          OR LOWER(name) LIKE '%.mpeg'
          OR LOWER(name) LIKE '%.mpg'
          OR LOWER(name) LIKE '%.wmv'
          OR LOWER(name) LIKE '%.flv'
        )
      ''',
      orderBy: 'created_at DESC, LOWER(name) ASC',
      limit: limit,
    );
    return rows.map(DriveItem.fromDbMap).toList();
  }

  Future<List<DriveItem>> listContinueWatching({int limit = 10}) async {
    final db = await _database();
    final rows = await db.query(
      _table,
      where:
          "type = 'file' AND deleted_at IS NULL AND playback_position_ms > 0",
      orderBy: 'last_watched_at_ms DESC',
      limit: limit,
    );
    return rows.map(DriveItem.fromDbMap).toList();
  }

  Future<List<DriveItem>> listPinnedOffline({String? query}) async {
    final db = await _database();
    final trimmed = query?.trim() ?? '';
    final List<Map<String, Object?>> rows;
    if (trimmed.isNotEmpty) {
      final escaped = _escapeLike(trimmed);
      rows = await db.query(
        _table,
        where: r"pinned_offline = 1 AND type = 'file' AND deleted_at IS NULL AND LOWER(name) LIKE ? ESCAPE '\'",
        whereArgs: ['%$escaped%'],
        orderBy: 'LOWER(name) ASC',
      );
    } else {
      rows = await db.query(
        _table,
        where: "pinned_offline = 1 AND type = 'file' AND deleted_at IS NULL",
        orderBy: 'LOWER(name) ASC',
      );
    }
    return rows.map(DriveItem.fromDbMap).toList();
  }

  Future<void> setStarred(String id, bool starred) async {
    final db = await _database();
    await db.update(
      _table,
      {'starred': starred ? 1 : 0},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> setPinnedOffline(String id, bool pinned) async {
    final db = await _database();
    await db.update(
      _table,
      {'pinned_offline': pinned ? 1 : 0},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> clearAllOfflinePins() async {
    final db = await _database();
    await db.update(_table, {'pinned_offline': 0}, where: 'pinned_offline = 1');
  }

  Future<DriveItem?> findActiveBySha256(
    String sha256, {
    bool? encrypted,
    int? size,
    String? excludeId,
  }) async {
    if (sha256.isEmpty) return null;
    final db = await _database();
    final whereParts = <String>[
      "type = 'file'",
      'deleted_at IS NULL',
      'sha256 = ?',
    ];
    final args = <Object?>[sha256];
    if (encrypted != null) {
      whereParts.add('encrypted = ?');
      args.add(encrypted ? 1 : 0);
    }
    if (size != null) {
      whereParts.add('size = ?');
      args.add(size);
    }
    if (excludeId != null) {
      whereParts.add('id != ?');
      args.add(excludeId);
    }
    final rows = await db.query(
      _table,
      where: whereParts.join(' AND '),
      whereArgs: args,
      orderBy: 'created_at ASC',
      limit: 5,
    );
    for (final row in rows) {
      final item = DriveItem.fromDbMap(row);
      if (item.chunks.isNotEmpty) return item;
    }
    return null;
  }

  /// Lightweight SQL count for Starred items (avoids decoding JSON blobs).
  Future<int> starredCount() async {
    final db = await _database();
    final res = await db.rawQuery(
      'SELECT COUNT(*) AS cnt FROM $_table WHERE starred = 1 AND deleted_at IS NULL',
    );
    if (res.isEmpty) return 0;
    return (res.first['cnt'] as num?)?.toInt() ?? 0;
  }

  /// Lightweight SQL count for offline-pinned files.
  Future<int> offlineCount() async {
    final db = await _database();
    final res = await db.rawQuery(
      "SELECT COUNT(*) AS cnt FROM $_table WHERE pinned_offline = 1 AND type = 'file' AND deleted_at IS NULL",
    );
    if (res.isEmpty) return 0;
    return (res.first['cnt'] as num?)?.toInt() ?? 0;
  }

  /// SQL-filtered, sorted, and capped query for category filter chips so
  /// drives with 10k–50k+ files never load and decode the whole table in Dart.
  Future<List<DriveItem>> listActiveFilesFiltered({
    required DriveFilter filter,
    required DriveSortField sortField,
    required bool sortAscending,
    int limit = 500,
  }) async {
    final db = await _database();
    final whereParts = <String>["type = 'file'", 'deleted_at IS NULL'];
    final args = <Object?>[];

    switch (filter) {
      case DriveFilter.all:
        break;
      case DriveFilter.encrypted:
        whereParts.add('encrypted = 1');
      case DriveFilter.offline:
        whereParts.add('pinned_offline = 1');
      case DriveFilter.images:
        final clauses = <String>["LOWER(mime_type) LIKE 'image/%'"];
        for (final ext in const [
          'jpg',
          'jpeg',
          'png',
          'gif',
          'webp',
          'svg',
          'heic',
        ]) {
          clauses.add('LOWER(name) LIKE ?');
          args.add('%.$ext');
        }
        whereParts.add('(${clauses.join(' OR ')})');
      case DriveFilter.videos:
        final clauses = <String>["LOWER(mime_type) LIKE 'video/%'"];
        for (final ext in const ['mp4', 'mkv', 'mov', 'avi', 'webm']) {
          clauses.add('LOWER(name) LIKE ?');
          args.add('%.$ext');
        }
        whereParts.add('(${clauses.join(' OR ')})');
      case DriveFilter.audio:
        final clauses = <String>["LOWER(mime_type) LIKE 'audio/%'"];
        for (final ext in const ['mp3', 'wav', 'flac', 'aac', 'ogg', 'm4a']) {
          clauses.add('LOWER(name) LIKE ?');
          args.add('%.$ext');
        }
        whereParts.add('(${clauses.join(' OR ')})');
      case DriveFilter.archives:
        final clauses = <String>[
          "LOWER(mime_type) LIKE '%zip%'",
          "LOWER(mime_type) LIKE '%tar%'",
          "LOWER(mime_type) LIKE '%gzip%'",
          "LOWER(mime_type) LIKE '%bzip%'",
          "LOWER(mime_type) LIKE '%7z%'",
          "LOWER(mime_type) LIKE '%rar%'",
          "LOWER(mime_type) LIKE '%compressed%'",
        ];
        for (final ext in const ['zip', 'tar', 'gz', '7z', 'rar']) {
          clauses.add('LOWER(name) LIKE ?');
          args.add('%.$ext');
        }
        whereParts.add('(${clauses.join(' OR ')})');
      case DriveFilter.documents:
        final clauses = <String>[
          "LOWER(mime_type) = 'application/pdf'",
          "LOWER(mime_type) LIKE 'text/%'",
          "LOWER(mime_type) LIKE '%word%'",
          "LOWER(mime_type) LIKE '%document%'",
          "LOWER(mime_type) LIKE '%spreadsheet%'",
          "LOWER(mime_type) LIKE '%excel%'",
          "LOWER(mime_type) LIKE '%presentation%'",
          "LOWER(mime_type) LIKE '%powerpoint%'",
          "LOWER(mime_type) LIKE '%json%'",
          "LOWER(mime_type) LIKE '%xml%'",
          "LOWER(mime_type) LIKE '%csv%'",
        ];
        for (final ext in const [
          'pdf',
          'doc',
          'docx',
          'xls',
          'xlsx',
          'ppt',
          'pptx',
          'txt',
          'md',
        ]) {
          clauses.add('LOWER(name) LIKE ?');
          args.add('%.$ext');
        }
        whereParts.add('(${clauses.join(' OR ')})');
    }

    final dir = sortAscending ? 'ASC' : 'DESC';
    final orderBy = switch (sortField) {
      DriveSortField.name => 'LOWER(name) $dir',
      DriveSortField.updatedAt => 'updated_at $dir, LOWER(name) ASC',
      DriveSortField.size => 'size $dir, LOWER(name) ASC',
      DriveSortField.type =>
        'LOWER(COALESCE(mime_type, \'\')) $dir, LOWER(name) ASC',
    };

    final rows = await db.query(
      _table,
      where: whereParts.join(' AND '),
      whereArgs: args,
      orderBy: orderBy,
      limit: limit,
    );
    return rows.map(DriveItem.fromDbMap).toList();
  }

  /// Returns all Telegram chunk message IDs still referenced by items OR their
  /// saved revisions outside [excludeItemIds], reading only the JSON columns
  /// so large drives stay fast and memory-light.
  Future<Set<int>> collectReferencedMessageIds({
    Set<String> excludeItemIds = const {},
  }) async {
    final db = await _database();
    final rows = await db.query(
      _table,
      columns: const ['id', 'chunks_json', 'revisions_json'],
      where: "type = 'file'",
    );
    final referenced = <int>{};
    void collectChunkList(Object? decoded) {
      if (decoded is! List) return;
      for (final entry in decoded) {
        if (entry is Map) {
          final msgId = (entry['messageId'] as num?)?.toInt();
          if (msgId != null && msgId != 0) referenced.add(msgId);
        }
      }
    }

    for (final row in rows) {
      final id = row['id'] as String?;
      if (id != null && excludeItemIds.contains(id)) continue;

      final chunksRaw = row['chunks_json'] as String?;
      if (chunksRaw != null && chunksRaw.length > 2) {
        try {
          collectChunkList(jsonDecode(chunksRaw));
        } catch (_) {}
      }

      final revsRaw = row['revisions_json'] as String?;
      if (revsRaw != null && revsRaw.length > 2) {
        try {
          final decodedRevs = jsonDecode(revsRaw);
          if (decodedRevs is List) {
            for (final rev in decodedRevs) {
              if (rev is Map) {
                collectChunkList(rev['chunks']);
              }
            }
          }
        } catch (_) {}
      }
    }
    return referenced;
  }

  Future<List<IndexTombstone>> listTombstones() async {
    final db = await _database();
    final rows = await db.query(_tombstonesTable, orderBy: 'deleted_at ASC');
    return rows.map(IndexTombstone.fromDbMap).toList();
  }

  Future<void> recordTombstones(
    Iterable<String> ids, {
    DateTime? deletedAt,
  }) async {
    if (ids.isEmpty) return;
    final db = await _database();
    final ms = (deletedAt ?? DateTime.now()).toUtc().millisecondsSinceEpoch;
    final batch = db.batch();
    for (final id in ids) {
      batch.insert(_tombstonesTable, {
        'id': id,
        'deleted_at': ms,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<void> replaceTombstones(List<IndexTombstone> tombstones) async {
    final db = await _database();
    await db.transaction((txn) async {
      await txn.delete(_tombstonesTable);
      final batch = txn.batch();
      for (final t in tombstones) {
        batch.insert(
          _tombstonesTable,
          t.toDbMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  Future<void> clearTombstones(Iterable<String> ids) async {
    if (ids.isEmpty) return;
    final db = await _database();
    final batch = db.batch();
    for (final id in ids) {
      batch.delete(_tombstonesTable, where: 'id = ?', whereArgs: [id]);
    }
    await batch.commit(noResult: true);
  }

  Future<void> replaceSyncConflicts(List<SyncConflict> conflicts) async {
    final db = await _database();
    await db.transaction((txn) async {
      await txn.delete(_conflictsTable);
      final batch = txn.batch();
      for (final conflict in conflicts) {
        batch.insert(
          _conflictsTable,
          conflict.toDbMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  Future<List<SyncConflict>> listSyncConflicts() async {
    final db = await _database();
    final rows = await db.query(_conflictsTable, orderBy: 'detected_at DESC');
    return rows.map(SyncConflict.fromDbMap).toList();
  }

  Future<void> removeSyncConflict(String itemId) async {
    final db = await _database();
    await db.delete(_conflictsTable, where: 'item_id = ?', whereArgs: [itemId]);
  }

  Future<List<DriveItem>> listExpiredTrashed(DateTime cutoffUtc) async {
    final db = await _database();
    final rows = await db.query(
      _table,
      where: 'deleted_at IS NOT NULL AND deleted_at <= ?',
      whereArgs: [cutoffUtc.toUtc().millisecondsSinceEpoch],
      orderBy: 'deleted_at ASC',
    );
    return rows.map(DriveItem.fromDbMap).toList();
  }

  String _escapeLike(String query) {
    return query
        .trim()
        .toLowerCase()
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
  }

  Future<List<DriveItem>> search(String query) async {
    final db = await _database();
    final escaped = _escapeLike(query);
    final rows = await db.query(
      _table,
      where: r"deleted_at IS NULL AND (LOWER(name) LIKE ? ESCAPE '\' OR LOWER(tags_json) LIKE ? ESCAPE '\')",
      whereArgs: ['%$escaped%', '%$escaped%'],
      orderBy: "CASE WHEN type = 'folder' THEN 0 ELSE 1 END, LOWER(name) ASC",
    );
    return rows.map(DriveItem.fromDbMap).toList();
  }

  Future<Map<String, ({int updatedAt, int modifiedAt, String cachePath})>>
  cachedContentIndexState() async {
    final db = await _database();
    final rows = await db.query(
      _cachedContentTable,
      columns: const ['item_id', 'updated_at', 'modified_at', 'cache_path'],
    );
    return {
      for (final row in rows)
        row['item_id']! as String: (
          updatedAt: (row['updated_at'] as num).toInt(),
          modifiedAt: (row['modified_at'] as num).toInt(),
          cachePath: row['cache_path']! as String,
        ),
    };
  }

  Future<bool> upsertCachedContentIndex({
    required String itemId,
    required int updatedAt,
    required int modifiedAt,
    required String cachePath,
    required String content,
  }) async {
    final db = await _database();
    return db.transaction((txn) async {
      final previous = await txn.query(
        _cachedContentTable,
        columns: const ['content'],
        where: 'item_id = ?',
        whereArgs: [itemId],
        limit: 1,
      );
      final previousBytes = previous.isEmpty
          ? 0
          : (await txn
                .rawQuery(
                  'SELECT LENGTH(CAST(content AS BLOB)) AS bytes FROM $_cachedContentTable WHERE item_id = ?',
                  [itemId],
                )
                .then((rows) => (rows.first['bytes'] as num?)?.toInt() ?? 0));
      final totalBytes = await txn.rawQuery(
        'SELECT COALESCE(SUM(LENGTH(CAST(content AS BLOB))), 0) AS bytes FROM $_cachedContentTable',
      );
      final total = (totalBytes.first['bytes'] as num?)?.toInt() ?? 0;
      final contentBytes = utf8.encode(content).length;
      if (total - previousBytes + contentBytes > maxCachedContentIndexBytes) {
        return false;
      }

      await txn.insert(_cachedContentTable, {
        'item_id': itemId,
        'updated_at': updatedAt,
        'modified_at': modifiedAt,
        'cache_path': cachePath,
        'content': content,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      if (_ftsAvailable) {
        await txn.delete(
          _cachedContentFtsTable,
          where: 'item_id = ?',
          whereArgs: [itemId],
        );
        await txn.insert(_cachedContentFtsTable, {
          'item_id': itemId,
          'content': content,
        });
      }
      return true;
    });
  }

  Future<void> pruneCachedContentIndex(Set<String> retainedItemIds) async {
    final db = await _database();
    final rows = await db.query(
      _cachedContentTable,
      columns: const ['item_id'],
    );
    final staleIds = rows
        .map((row) => row['item_id'] as String)
        .where((id) => !retainedItemIds.contains(id));
    final batch = db.batch();
    for (final id in staleIds) {
      batch.delete(_cachedContentTable, where: 'item_id = ?', whereArgs: [id]);
      if (_ftsAvailable) {
        batch.delete(
          _cachedContentFtsTable,
          where: 'item_id = ?',
          whereArgs: [id],
        );
      }
    }
    await batch.commit(noResult: true);
  }

  /// Builds a safe FTS5 MATCH query supporting quoted phrases and prefix terms.
  @visibleForTesting
  static String buildFtsQuery(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final phraseRe = RegExp(r'"([^"]+)"|(\S+)');
    final parts = <String>[];
    for (final m in phraseRe.allMatches(trimmed)) {
      final phrase = m.group(1);
      final token = m.group(2);
      if (phrase != null) {
        final cleaned = phrase.replaceAll('"', ' ').trim();
        if (cleaned.isNotEmpty) parts.add('"$cleaned"');
      } else if (token != null) {
        final cleaned = token.replaceAll(RegExp(r'["*\(\):^]'), '').trim();
        if (cleaned.isEmpty) continue;
        // Quote non-alphanumeric terms safely; use prefix match on plain words.
        if (RegExp(r'^[\p{L}\p{N}_]+$', unicode: true).hasMatch(cleaned)) {
          parts.add('$cleaned*');
        } else {
          parts.add('"$cleaned"');
        }
      }
    }
    return parts.join(' AND ');
  }

  Future<List<CachedContentHit>> searchCachedContentRanked(
    String query, {
    int limit = 200,
  }) async {
    final db = await _database();
    await _detectFtsAvailability(db);

    if (_ftsAvailable) {
      final ftsQuery = buildFtsQuery(query);
      if (ftsQuery.isEmpty) return const [];
      try {
        final rows = await db.rawQuery(
          '''
          SELECT d.*,
                 snippet($_cachedContentFtsTable, 1, '«', '»', '…', 18) AS _snippet,
                 bm25($_cachedContentFtsTable) AS _rank
          FROM $_cachedContentFtsTable
          INNER JOIN $_cachedContentTable c ON c.item_id = $_cachedContentFtsTable.item_id
          INNER JOIN $_table d ON d.id = c.item_id
          WHERE $_cachedContentFtsTable MATCH ?
            AND d.type = 'file'
            AND d.deleted_at IS NULL
            AND c.updated_at = d.updated_at
          ORDER BY _rank ASC, d.updated_at DESC
          LIMIT ?
          ''',
          [ftsQuery, limit],
        );
        return [
          for (final row in rows)
            CachedContentHit(
              item: DriveItem.fromDbMap(row),
              snippet: row['_snippet'] as String?,
              rank: (row['_rank'] as num?)?.toDouble() ?? 0.0,
            ),
        ];
      } catch (e) {
        debugPrint('FTS5 query failed, falling back to LIKE: $e');
      }
    }

    final terms = query
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((term) => term.isNotEmpty)
        .toList();
    if (terms.isEmpty) return const [];
    final escapedTerms = terms.map(_escapeLike).toList();
    final conditions = List.filled(
      escapedTerms.length,
      r"LOWER(c.content) LIKE ? ESCAPE '\'",
    ).join(' AND ');
    final rows = await db.rawQuery(
      '''
      SELECT d.*, c.content AS _content
      FROM $_table d
      INNER JOIN $_cachedContentTable c ON c.item_id = d.id
      WHERE d.type = 'file'
        AND d.deleted_at IS NULL
        AND c.updated_at = d.updated_at
        AND $conditions
      ORDER BY d.updated_at DESC, LOWER(d.name) ASC
      LIMIT ?
      ''',
      [...escapedTerms.map((term) => '%$term%'), limit],
    );
    return [
      for (final row in rows)
        CachedContentHit(
          item: DriveItem.fromDbMap(row),
          snippet: _buildFallbackSnippet(
            (row['_content'] as String?) ?? '',
            terms.first,
          ),
        ),
    ];
  }

  static String? _buildFallbackSnippet(String content, String firstTerm) {
    if (content.isEmpty || firstTerm.isEmpty) return null;
    final lower = content.toLowerCase();
    final idx = lower.indexOf(firstTerm);
    if (idx < 0) return null;
    final start = (idx - 48).clamp(0, content.length);
    final end = (idx + firstTerm.length + 72).clamp(0, content.length);
    final raw = content.substring(start, end).replaceAll(RegExp(r'\s+'), ' ').trim();
    final prefix = start > 0 ? '…' : '';
    final suffix = end < content.length ? '…' : '';
    final matchStart = raw.toLowerCase().indexOf(firstTerm);
    if (matchStart >= 0) {
      final matchEnd = matchStart + firstTerm.length;
      return '$prefix${raw.substring(0, matchStart)}«${raw.substring(matchStart, matchEnd)}»${raw.substring(matchEnd)}$suffix';
    }
    return '$prefix$raw$suffix';
  }

  Future<List<DriveItem>> searchCachedContent(String query) async {
    final hits = await searchCachedContentRanked(query, limit: 1000);
    return [for (final hit in hits) hit.item];
  }

  /// Returns all indexed cached content entries for active `.md` notes
  /// (used for wikilink backlink discovery without hitting Telegram).
  Future<List<({DriveItem item, String content})>>
  loadCachedMarkdownContents() async {
    final db = await _database();
    final rows = await db.rawQuery('''
      SELECT d.*, c.content AS _content
      FROM $_table d
      INNER JOIN $_cachedContentTable c ON c.item_id = d.id
      WHERE d.type = 'file'
        AND d.deleted_at IS NULL
        AND (
          LOWER(d.name) LIKE '%.md'
          OR LOWER(d.name) LIKE '%.markdown'
          OR LOWER(d.name) LIKE '%.mdown'
          OR LOWER(COALESCE(d.mime_type, '')) = 'text/markdown'
        )
      ORDER BY LOWER(d.name) ASC
    ''');
    return [
      for (final row in rows)
        (
          item: DriveItem.fromDbMap(row),
          content: (row['_content'] as String?) ?? '',
        ),
    ];
  }

  Future<void> upsertPendingUpload(PendingUpload upload) async {
    final db = await _database();
    await _ensurePendingUploadsTable(db);
    await db.insert(
      _pendingUploadsTable,
      upload.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<PendingUpload?> getPendingUpload(String uploadKey) async {
    final db = await _database();
    await _ensurePendingUploadsTable(db);
    final rows = await db.query(
      _pendingUploadsTable,
      where: 'upload_key = ?',
      whereArgs: [uploadKey],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return PendingUpload.fromDbMap(rows.first);
  }

  Future<List<PendingUpload>> listPendingUploads({int? channelId}) async {
    final db = await _database();
    await _ensurePendingUploadsTable(db);
    final rows = channelId == null
        ? await db.query(_pendingUploadsTable, orderBy: 'updated_at DESC')
        : await db.query(
            _pendingUploadsTable,
            where: 'channel_id = ?',
            whereArgs: [channelId],
            orderBy: 'updated_at DESC',
          );
    return rows.map(PendingUpload.fromDbMap).toList();
  }

  Future<void> deletePendingUpload(String uploadKey) async {
    final db = await _database();
    await _ensurePendingUploadsTable(db);
    await db.delete(
      _pendingUploadsTable,
      where: 'upload_key = ?',
      whereArgs: [uploadKey],
    );
  }

  /// Returns all unique tag labels across active (non-trashed) items.
  Future<List<String>> listAllTags() async {
    final db = await _database();
    final rows = await db.query(
      _table,
      columns: const ['tags_json'],
      where: "deleted_at IS NULL AND tags_json != '[]'",
    );
    final byLower = <String, String>{};
    for (final row in rows) {
      final raw = row['tags_json'] as String?;
      if (raw == null || raw.length <= 2) continue;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final t in decoded.whereType<String>()) {
            final clean = t.trim();
            if (clean.isNotEmpty) {
              byLower.putIfAbsent(clean.toLowerCase(), () => clean);
            }
          }
        }
      } catch (_) {}
    }
    final out = byLower.values.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return out;
  }

  /// Lists all active items tagged with [tag] (case-insensitive).
  Future<List<DriveItem>> listByTag(String tag) async {
    final db = await _database();
    final targetLower = tag.trim().toLowerCase();
    final escaped = _escapeLike(targetLower);
    final rows = await db.query(
      _table,
      where: r"deleted_at IS NULL AND LOWER(tags_json) LIKE ? ESCAPE '\'",
      whereArgs: ['%$escaped%'],
      orderBy: "CASE WHEN type = 'folder' THEN 0 ELSE 1 END, LOWER(name) ASC",
    );
    return rows
        .map(DriveItem.fromDbMap)
        .where((i) => i.tags.any((t) => t.toLowerCase() == targetLower))
        .toList();
  }

  Future<List<DriveItem>> listTrashedTopLevel({String? query}) async {
    final db = await _database();
    final trimmed = query?.trim() ?? '';
    final List<Map<String, Object?>> rows;
    if (trimmed.isNotEmpty) {
      final escaped = _escapeLike(trimmed);
      rows = await db.query(
        _table,
        where: r"deleted_at IS NOT NULL AND LOWER(name) LIKE ? ESCAPE '\'",
        whereArgs: ['%$escaped%'],
        orderBy: "CASE WHEN type = 'folder' THEN 0 ELSE 1 END, deleted_at DESC",
      );
    } else {
      rows = await db.rawQuery('''
        SELECT *
        FROM $_table
        WHERE deleted_at IS NOT NULL
          AND (
            parent_id IS NULL
            OR parent_id NOT IN (SELECT id FROM $_table WHERE deleted_at IS NOT NULL)
          )
        ORDER BY CASE WHEN type = 'folder' THEN 0 ELSE 1 END, deleted_at DESC
      ''');
    }
    return rows.map(DriveItem.fromDbMap).toList();
  }

  Future<List<DriveItem>> listAllTrashed() async {
    final db = await _database();
    final rows = await db.query(
      _table,
      where: 'deleted_at IS NOT NULL',
      orderBy: 'deleted_at DESC',
    );
    return rows.map(DriveItem.fromDbMap).toList();
  }

  Future<int> trashCount() async {
    final db = await _database();
    final result = await db.rawQuery('''
      SELECT COUNT(*) AS cnt
      FROM $_table
      WHERE deleted_at IS NOT NULL
        AND (
          parent_id IS NULL
          OR parent_id NOT IN (SELECT id FROM $_table WHERE deleted_at IS NOT NULL)
        )
    ''');
    if (result.isEmpty) return 0;
    return (result.first['cnt'] as num?)?.toInt() ?? 0;
  }

  Future<List<DriveItem>> listAll() async {
    final db = await _database();
    final rows = await db.query(_table, orderBy: 'created_at ASC');
    return rows.map(DriveItem.fromDbMap).toList();
  }

  Future<DriveItem?> getById(String id) async {
    final db = await _database();
    final rows = await db.query(
      _table,
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return DriveItem.fromDbMap(rows.first);
  }

  /// Finds a direct active child inside [parentId] matching [name] (case-insensitive).
  Future<DriveItem?> findChildByName(String? parentId, String name) async {
    final db = await _database();
    final lower = name.trim().toLowerCase();
    final rows = parentId == null
        ? await db.query(
            _table,
            where:
                'parent_id IS NULL AND deleted_at IS NULL AND LOWER(name) = ?',
            whereArgs: [lower],
            limit: 1,
          )
        : await db.query(
            _table,
            where: 'parent_id = ? AND deleted_at IS NULL AND LOWER(name) = ?',
            whereArgs: [parentId, lower],
            limit: 1,
          );
    if (rows.isEmpty) return null;
    return DriveItem.fromDbMap(rows.first);
  }

  /// Generates a unique name inside [parentId], e.g. `photo (1).jpg` or `Docs (1)`.
  Future<String> generateUniqueName(
    String? parentId,
    String desiredName, {
    required bool isFolder,
  }) async {
    final existing = await listChildren(parentId);
    final taken = existing.map((e) => e.name.toLowerCase()).toSet();
    if (!taken.contains(desiredName.toLowerCase())) {
      return desiredName;
    }

    String stem = desiredName;
    String ext = '';
    if (!isFolder) {
      final dot = desiredName.lastIndexOf('.');
      if (dot > 0) {
        stem = desiredName.substring(0, dot);
        ext = desiredName.substring(dot);
      }
    }

    var counter = 1;
    while (true) {
      final candidate = '$stem ($counter)$ext';
      if (!taken.contains(candidate.toLowerCase())) {
        return candidate;
      }
      counter++;
    }
  }

  Future<List<DriveItem>> listFolders() async {
    final db = await _database();
    final rows = await db.query(
      _table,
      where: 'type = ? AND deleted_at IS NULL',
      whereArgs: [DriveItemType.folder.name],
      orderBy: 'LOWER(name) ASC',
    );
    return rows.map(DriveItem.fromDbMap).toList();
  }

  Future<void> markTrashed(Iterable<String> ids, DateTime deletedAt) async {
    if (ids.isEmpty) return;
    final db = await _database();
    final ms = deletedAt.toUtc().millisecondsSinceEpoch;
    final batch = db.batch();
    for (final id in ids) {
      batch.update(
        _table,
        {'deleted_at': ms, 'updated_at': ms},
        where: 'id = ?',
        whereArgs: [id],
      );
    }
    await batch.commit(noResult: true);
  }

  Future<void> restoreFromTrash(
    Iterable<String> ids, {
    String? rootId,
    bool clearRootParent = false,
  }) async {
    if (ids.isEmpty) return;
    final db = await _database();
    final ms = DateTime.now().toUtc().millisecondsSinceEpoch;
    final batch = db.batch();
    for (final id in ids) {
      final values = <String, Object?>{'deleted_at': null, 'updated_at': ms};
      if (clearRootParent && id == rootId) {
        values['parent_id'] = null;
      }
      batch.update(_table, values, where: 'id = ?', whereArgs: [id]);
    }
    await batch.commit(noResult: true);
  }

  Future<void> upsert(DriveItem item) async {
    final db = await _database();
    await db.insert(
      _table,
      item.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> deleteByIds(Iterable<String> ids) async {
    if (ids.isEmpty) return;
    final db = await _database();
    final batch = db.batch();
    for (final id in ids) {
      batch.delete(_table, where: 'id = ?', whereArgs: [id]);
      batch.delete(_cachedContentTable, where: 'item_id = ?', whereArgs: [id]);
      if (_ftsAvailable) {
        batch.delete(
          _cachedContentFtsTable,
          where: 'item_id = ?',
          whereArgs: [id],
        );
      }
      batch.delete(_conflictsTable, where: 'item_id = ?', whereArgs: [id]);
    }
    await batch.commit(noResult: true);
  }

  /// Collects [rootId] plus every nested descendant item ID (for folder delete).
  Future<List<DriveItem>> collectSubtree(String rootId) async {
    final all = await listAll();
    final byParent = <String?, List<DriveItem>>{};
    DriveItem? root;
    for (final item in all) {
      if (item.id == rootId) root = item;
      byParent.putIfAbsent(item.parentId, () => []).add(item);
    }
    if (root == null) return const [];

    final collected = <DriveItem>[];
    final visited = <String>{};
    final stack = <DriveItem>[root];
    while (stack.isNotEmpty) {
      final node = stack.removeLast();
      if (!visited.add(node.id)) continue;
      collected.add(node);
      final children = byParent[node.id];
      if (children != null) {
        stack.addAll(children);
      }
    }
    return collected;
  }

  Future<void> replaceAll(
    List<DriveItem> items, {
    bool preserveOfflinePins = true,
  }) async {
    final db = await _database();
    await db.transaction((txn) async {
      final pinnedIds = <String>{};
      if (preserveOfflinePins) {
        final existingPinned = await txn.query(
          _table,
          columns: const ['id'],
          where: 'pinned_offline = 1',
        );
        for (final row in existingPinned) {
          final id = row['id'] as String?;
          if (id != null && id.isNotEmpty) pinnedIds.add(id);
        }
      }
      await txn.delete(_table);
      final batch = txn.batch();
      for (final item in items) {
        final map = item.toDbMap();
        if (preserveOfflinePins && pinnedIds.contains(item.id)) {
          map['pinned_offline'] = 1;
        }
        batch.insert(_table, map, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
    });
  }

  Future<void> clearAll() async {
    final db = await _database();
    await db.delete(_table);
    await db.delete(_tombstonesTable);
    await db.delete(_conflictsTable);
    await db.delete(_cachedContentTable);
    if (_ftsAvailable) {
      await db.delete(_cachedContentFtsTable);
    }
    await db.delete(_pendingUploadsTable);
  }

  /// Lightweight projection for storage breakdown calculations — skips
  /// `chunks_json` decoding so large drives stay fast.
  Future<List<DriveItem>> listActiveFilesForStats() async {
    final db = await _database();
    final rows = await db.query(
      _table,
      columns: const [
        'id',
        'parent_id',
        'name',
        'type',
        'size',
        'mime_type',
        'sha256',
        'encrypted',
        'starred',
        'pinned_offline',
        'created_at',
        'updated_at',
      ],
      where: "type = 'file' AND deleted_at IS NULL",
      orderBy: 'size DESC',
    );
    return rows.map(DriveItem.fromDbMap).toList();
  }

  Future<List<DriveItem>> listActiveFiles() async {
    final db = await _database();
    final rows = await db.query(
      _table,
      where: "type = 'file' AND deleted_at IS NULL",
      orderBy: 'size DESC',
    );
    return rows.map(DriveItem.fromDbMap).toList();
  }

  Future<int> totalBytesUsed() async {
    final db = await _database();
    final result = await db.rawQuery(
      "SELECT COALESCE(SUM(size), 0) AS total FROM $_table WHERE type = 'file' AND deleted_at IS NULL",
    );
    if (result.isEmpty) return 0;
    return (result.first['total'] as num?)?.toInt() ?? 0;
  }

  Future<void> close() async {
    final existing = _db;
    _db = null;
    _openFuture = null;
    await existing?.close();
  }
}
