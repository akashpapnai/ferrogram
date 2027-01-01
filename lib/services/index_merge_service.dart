import '../models/drive_item.dart';

class IndexMergeResult {
  const IndexMergeResult({
    required this.items,
    required this.tombstones,
    required this.addedFromRemote,
    required this.updatedFromRemote,
    required this.deletedByTombstone,
    required this.localHasNewerChanges,
    this.conflicts = const [],
  });

  final List<DriveItem> items;
  final List<IndexTombstone> tombstones;
  final int addedFromRemote;
  final int updatedFromRemote;
  final int deletedByTombstone;
  final bool localHasNewerChanges;
  final List<SyncConflict> conflicts;

  bool get changedLocal =>
      addedFromRemote > 0 || updatedFromRemote > 0 || deletedByTombstone > 0;
}

/// Pure timestamp-based 2-way merge with deletion tombstones so two devices
/// editing offline converge cleanly instead of overwriting each other.
class IndexMergeService {
  static const Duration tombstoneRetention = Duration(days: 90);

  static DriveItem _mergePlayback(DriveItem item, DriveItem other) {
    final playback = other.lastWatchedAtMs > item.lastWatchedAtMs
        ? other
        : item;
    return item.copyWith(
      playbackPositionMs: playback.playbackPositionMs,
      playbackDurationMs: playback.playbackDurationMs,
      lastWatchedAtMs: playback.lastWatchedAtMs,
    );
  }

  static IndexMergeResult merge({
    required List<DriveItem> localItems,
    required List<DriveItem> remoteItems,
    List<IndexTombstone> localTombstones = const [],
    List<IndexTombstone> remoteTombstones = const [],
    DateTime? nowUtc,
  }) {
    final now = (nowUtc ?? DateTime.now()).toUtc();
    final cutoff = now.subtract(tombstoneRetention);

    final tombstonesById = <String, IndexTombstone>{};
    void recordTombstone(IndexTombstone t) {
      if (t.id.isEmpty || t.deletedAt.isBefore(cutoff)) return;
      final existing = tombstonesById[t.id];
      if (existing == null || t.deletedAt.isAfter(existing.deletedAt)) {
        tombstonesById[t.id] = t;
      }
    }

    for (final t in localTombstones) {
      recordTombstone(t);
    }
    for (final t in remoteTombstones) {
      recordTombstone(t);
    }

    final localMap = {for (final item in localItems) item.id: item};
    final remoteMap = {for (final item in remoteItems) item.id: item};
    final allIds = <String>{...localMap.keys, ...remoteMap.keys};

    final merged = <DriveItem>[];
    var addedFromRemote = 0;
    var updatedFromRemote = 0;
    var deletedByTombstone = 0;
    var localHasNewerChanges = false;
    final conflicts = <SyncConflict>[];

    List<FileRevision> mergeRevisions(
      List<FileRevision> a,
      List<FileRevision> b,
    ) {
      if (a.isEmpty) return b;
      if (b.isEmpty) return a;
      final byId = <String, FileRevision>{};
      for (final rev in a) {
        if (rev.id.isNotEmpty) byId[rev.id] = rev;
      }
      for (final rev in b) {
        if (rev.id.isNotEmpty) byId.putIfAbsent(rev.id, () => rev);
      }
      final combined = byId.values.toList()
        ..sort((x, y) => y.savedAt.compareTo(x.savedAt));
      return combined.length > DriveItem.maxRevisions
          ? combined.sublist(0, DriveItem.maxRevisions)
          : combined;
    }

    for (final id in allIds) {
      final local = localMap[id];
      final remote = remoteMap[id];
      final tombstone = tombstonesById[id];

      if (local != null && remote == null) {
        if (tombstone != null &&
            !local.updatedAt.isAfter(tombstone.deletedAt)) {
          deletedByTombstone++;
          continue;
        }
        merged.add(local);
        localHasNewerChanges = true;
      } else if (local == null && remote != null) {
        if (tombstone != null &&
            !remote.updatedAt.isAfter(tombstone.deletedAt)) {
          if (localTombstones.any((t) => t.id == id)) {
            localHasNewerChanges = true;
          }
          continue;
        }
        merged.add(remote.copyWith(pinnedOffline: false));
        addedFromRemote++;
      } else if (local != null && remote != null) {
        final latestUpdated = local.updatedAt.isAfter(remote.updatedAt)
            ? local.updatedAt
            : remote.updatedAt;
        if (tombstone != null && !latestUpdated.isAfter(tombstone.deletedAt)) {
          deletedByTombstone++;
          continue;
        }

        final combinedRevs = mergeRevisions(local.revisions, remote.revisions);
        final hasDivergentContent =
            local.isFile &&
            remote.isFile &&
            local.sha256 != null &&
            remote.sha256 != null &&
            local.sha256 != remote.sha256 &&
            !local.revisions.any(
              (revision) => revision.sha256 == remote.sha256,
            ) &&
            !remote.revisions.any(
              (revision) => revision.sha256 == local.sha256,
            );
        if (hasDivergentContent) {
          conflicts.add(
            SyncConflict(
              localItem: local.copyWith(revisions: combinedRevs),
              remoteItem: remote.copyWith(revisions: combinedRevs),
              detectedAt: now,
            ),
          );
          merged.add(local.copyWith(revisions: combinedRevs));
          continue;
        }

        final localPlaybackIsNewer =
            local.lastWatchedAtMs > remote.lastWatchedAtMs ||
            (local.lastWatchedAtMs == remote.lastWatchedAtMs &&
                (local.playbackPositionMs != remote.playbackPositionMs ||
                    local.playbackDurationMs != remote.playbackDurationMs));
        if (remote.updatedAt.isAfter(local.updatedAt)) {
          merged.add(
            _mergePlayback(
              remote.copyWith(
                pinnedOffline: local.pinnedOffline,
                revisions: combinedRevs,
              ),
              local,
            ),
          );
          updatedFromRemote++;
          if (localPlaybackIsNewer) localHasNewerChanges = true;
        } else if (local.updatedAt.isAfter(remote.updatedAt)) {
          merged.add(
            _mergePlayback(local.copyWith(revisions: combinedRevs), remote),
          );
          localHasNewerChanges = true;
        } else {
          final mergedItem = _mergePlayback(
            local.copyWith(revisions: combinedRevs),
            remote,
          );
          merged.add(mergedItem);
          if (mergedItem.revisions.length > remote.revisions.length) {
            localHasNewerChanges = true;
          }
          if (mergedItem.revisions.length > local.revisions.length) {
            updatedFromRemote++;
          }
          if (localPlaybackIsNewer) localHasNewerChanges = true;
        }
      }
    }

    // Track if local has newer tombstones missing from remote.
    final remoteTombstoneIds = {
      for (final t in remoteTombstones) t.id: t.deletedAt,
    };
    for (final t in tombstonesById.values) {
      final remoteTs = remoteTombstoneIds[t.id];
      if (remoteTs == null || t.deletedAt.isAfter(remoteTs)) {
        localHasNewerChanges = true;
        break;
      }
    }

    merged.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    final tombstones = tombstonesById.values.toList()
      ..sort((a, b) => a.deletedAt.compareTo(b.deletedAt));

    return IndexMergeResult(
      items: merged,
      tombstones: tombstones,
      addedFromRemote: addedFromRemote,
      updatedFromRemote: updatedFromRemote,
      deletedByTombstone: deletedByTombstone,
      localHasNewerChanges: localHasNewerChanges,
      conflicts: conflicts,
    );
  }
}
