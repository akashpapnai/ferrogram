import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../models/drive_item.dart';

/// Cross-platform SQLite metadata index for FerroGram.
/// Uses `sqflite_common_ffi` on Windows/Linux/macOS and native `sqflite` on Android/iOS.
class DatabaseService {
  static const int _schemaVersion = 2;
  static const String _dbFileName = 'ferrogram_index.db';
  static const String _table = 'drive_items';

  Database? _db;
  Future<Database>? _openFuture;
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
            chunks_json TEXT NOT NULL DEFAULT '[]',
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            deleted_at INTEGER
          )
        ''');
        await db.execute(
          'CREATE INDEX idx_drive_items_parent ON $_table(parent_id)',
        );
        await db.execute(
          'CREATE INDEX idx_drive_items_name ON $_table(name)',
        );
        await db.execute(
          'CREATE INDEX idx_drive_items_deleted_at ON $_table(deleted_at)',
        );
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute(
            'ALTER TABLE $_table ADD COLUMN deleted_at INTEGER',
          );
          await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_drive_items_deleted_at ON $_table(deleted_at)',
          );
        }
      },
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
              chunks_json TEXT NOT NULL DEFAULT '[]',
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL,
              deleted_at INTEGER
            )
          ''');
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
            orderBy: "CASE WHEN type = 'folder' THEN 0 ELSE 1 END, LOWER(name) ASC",
          )
        : await db.query(
            _table,
            where: 'parent_id = ? AND deleted_at IS NULL',
            whereArgs: [parentId],
            orderBy: "CASE WHEN type = 'folder' THEN 0 ELSE 1 END, LOWER(name) ASC",
          );
    return rows.map(DriveItem.fromDbMap).toList();
  }

  Future<List<DriveItem>> search(String query) async {
    final db = await _database();
    final escaped = query
        .trim()
        .toLowerCase()
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
    final rows = await db.query(
      _table,
      where: r"deleted_at IS NULL AND LOWER(name) LIKE ? ESCAPE '\'",
      whereArgs: ['%$escaped%'],
      orderBy: "CASE WHEN type = 'folder' THEN 0 ELSE 1 END, LOWER(name) ASC",
    );
    return rows.map(DriveItem.fromDbMap).toList();
  }

  Future<List<DriveItem>> listTrashedTopLevel({String? query}) async {
    final all = await listAll();
    final trashedIds = all.where((e) => e.isTrashed).map((e) => e.id).toSet();
    final normalizedQuery = query?.trim().toLowerCase() ?? '';

    final topLevel = all.where((item) {
      if (!item.isTrashed) return false;
      if (normalizedQuery.isNotEmpty) {
        return item.name.toLowerCase().contains(normalizedQuery);
      }
      return item.parentId == null || !trashedIds.contains(item.parentId);
    }).toList();

    topLevel.sort((a, b) {
      if (a.isFolder != b.isFolder) return a.isFolder ? -1 : 1;
      return b.deletedAt!.compareTo(a.deletedAt!);
    });
    return topLevel;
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
    final rows = await db.query(
      _table,
      orderBy: 'created_at ASC',
    );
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
            where: 'parent_id IS NULL AND deleted_at IS NULL AND LOWER(name) = ?',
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
      batch.update(
        _table,
        values,
        where: 'id = ?',
        whereArgs: [id],
      );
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

  Future<void> replaceAll(List<DriveItem> items) async {
    final db = await _database();
    await db.transaction((txn) async {
      await txn.delete(_table);
      final batch = txn.batch();
      for (final item in items) {
        batch.insert(
          _table,
          item.toDbMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  Future<void> clearAll() async {
    final db = await _database();
    await db.delete(_table);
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
